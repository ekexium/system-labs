#!/usr/bin/env python3
"""Vendor Rust dependencies and fill the Go module cache for one fixed corpus."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys
import time
from typing import Any


def run(
    command: list[str],
    *,
    cwd: pathlib.Path | None = None,
    environment: dict[str, str] | None = None,
    attempts: int = 1,
    capture_stdout: bool = False,
    capture_stderr: bool = False,
) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    if environment:
        env.update(environment)
    process: subprocess.CompletedProcess[str] | None = None
    for attempt in range(1, attempts + 1):
        process = subprocess.run(
            command,
            cwd=cwd,
            env=env,
            text=True,
            stdout=subprocess.PIPE if capture_stdout else None,
            stderr=subprocess.PIPE if capture_stderr else None,
            check=False,
        )
        if process.returncode == 0:
            return process
        if attempt < attempts:
            time.sleep(min(attempt * 5, 30))
    assert process is not None
    detail = ""
    if process.stderr:
        detail = f"\nstderr tail:\n{process.stderr[-8000:]}"
    raise RuntimeError(f"command failed ({process.returncode}): {' '.join(command)}{detail}")


def unique_commits(record: dict[str, Any]) -> list[str]:
    commits = [record["initial_checkout"], *record["endpoints"].values()]
    return list(dict.fromkeys(commits))


def add_worktree(repository: pathlib.Path, destination: pathlib.Path, commit: str) -> None:
    run(
        ["git", "worktree", "add", "--quiet", "--detach", str(destination), commit],
        cwd=repository,
    )


def remove_worktrees(repository: pathlib.Path) -> None:
    run(["git", "worktree", "prune", "--expire=now"], cwd=repository)
    run(["git", "reflog", "expire", "--expire=now", "--expire-unreachable=now", "--all"], cwd=repository)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=pathlib.Path, required=True)
    parser.add_argument("--workspace", type=pathlib.Path, required=True)
    parser.add_argument("--cargo-vendor", type=pathlib.Path, required=True)
    parser.add_argument("--cargo-config", type=pathlib.Path, required=True)
    parser.add_argument("--rust-std-lock", type=pathlib.Path, required=True)
    parser.add_argument("--cargo-download-home", type=pathlib.Path, required=True)
    parser.add_argument("--go-download-cache", type=pathlib.Path, required=True)
    parser.add_argument("--go-module-cache", type=pathlib.Path, required=True)
    parser.add_argument("--temporary-root", type=pathlib.Path, default=pathlib.Path("/tmp/offline-dependencies"))
    args = parser.parse_args()

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    records: list[dict[str, Any]] = manifest["repositories"]
    rust_sysroot = pathlib.Path(
        run(["rustc", "--print", "sysroot"], capture_stdout=True).stdout.strip()
    )
    rust_std_manifest = rust_sysroot / "lib/rustlib/src/rust/library/sysroot/Cargo.toml"
    rust_std_lock = rust_std_manifest.with_name("Cargo.lock")
    patch = """

[patch.crates-io]
rustc-std-workspace-core = { path = "../rustc-std-workspace-core" }
rustc-std-workspace-alloc = { path = "../rustc-std-workspace-alloc" }
rustc-std-workspace-std = { path = "../rustc-std-workspace-std" }
"""
    manifest_text = rust_std_manifest.read_text(encoding="utf-8")
    if "[patch.crates-io]" not in manifest_text:
        rust_std_manifest.write_text(manifest_text + patch, encoding="utf-8")
    shutil.copyfile(args.rust_std_lock, rust_std_lock)
    temporary_root = args.temporary_root
    if temporary_root.exists():
        shutil.rmtree(temporary_root)
    temporary_root.mkdir(parents=True)

    worktrees: dict[tuple[str, str], pathlib.Path] = {}
    repositories_with_worktrees: set[pathlib.Path] = set()
    try:
        for record in records:
            repository = args.workspace / record["name"]
            for index, commit in enumerate(unique_commits(record)):
                if commit == record["initial_checkout"]:
                    worktrees[(record["name"], commit)] = repository
                    continue
                destination = temporary_root / f"{record['name']}-{index}"
                add_worktree(repository, destination, commit)
                worktrees[(record["name"], commit)] = destination
                repositories_with_worktrees.add(repository)

        tikv = next(record for record in records if record["github"] == "tikv/tikv")
        tikv_roots = [worktrees[(tikv["name"], commit)] for commit in unique_commits(tikv)]
        roots_by_lock: dict[str, pathlib.Path] = {}
        for root in tikv_roots:
            lock_digest = hashlib.sha256((root / "Cargo.lock").read_bytes()).hexdigest()
            roots_by_lock.setdefault(lock_digest, root)

        cargo_online = {
            "CARGO_HOME": str(args.cargo_download_home),
            "CARGO_NET_OFFLINE": "false",
            "CARGO_NET_RETRY": "10",
            "CARGO_NET_GIT_FETCH_WITH_CLI": "true",
            "CARGO_HTTP_TIMEOUT": "600",
            "CARGO_HTTP_MULTIPLEXING": "false",
        }
        vendor_homes = args.cargo_config.parent / "vendor-homes"
        vendor_homes.mkdir(parents=True, exist_ok=True)
        configs: dict[str, str] = {}
        for lock_digest, root in roots_by_lock.items():
            vendor_directory = args.cargo_vendor / lock_digest
            vendor_command = [
                "cargo",
                "vendor",
                "--locked",
                "--manifest-path",
                str(root / "Cargo.toml"),
                "--sync",
                str(rust_std_manifest),
                str(vendor_directory),
            ]
            result = run(
                vendor_command,
                environment=cargo_online,
                attempts=4,
                capture_stdout=True,
                capture_stderr=True,
            )
            assert result.stdout is not None
            configs[lock_digest] = result.stdout

            # cargo vendor splits packages from rust-rocksdb into sibling directories,
            # while libtitan_sys intentionally refers to the native RocksDB submodule
            # as ../rocksdb. Preserve the package under another directory name and
            # restore that original relative path with a symlink.
            rocksdb_package = vendor_directory / "rocksdb"
            native_rocksdb = vendor_directory / "librocksdb_sys" / "rocksdb"
            if rocksdb_package.is_dir() and native_rocksdb.is_dir():
                renamed_package = vendor_directory / "rocksdb-rust-package"
                rocksdb_package.rename(renamed_package)
                rocksdb_package.symlink_to(pathlib.Path("librocksdb_sys/rocksdb"))
                nested_titan = vendor_directory / "librocksdb_sys" / "libtitan_sys"
                if not nested_titan.exists():
                    shutil.copytree(vendor_directory / "libtitan_sys", nested_titan, symlinks=True)

            cargo_home = vendor_homes / lock_digest
            cargo_home.mkdir(parents=True, exist_ok=True)
            (cargo_home / "config.toml").write_text(result.stdout, encoding="utf-8")
            offline_environment = {
                "CARGO_HOME": str(cargo_home),
                "CARGO_NET_OFFLINE": "true",
            }
            run(
                ["cargo", "fetch", "--locked", "--offline", "--manifest-path", str(root / "Cargo.toml")],
                environment=offline_environment,
            )
            run(
                ["cargo", "fetch", "--locked", "--offline", "--manifest-path", str(rust_std_manifest)],
                environment=offline_environment,
            )

        initial_lock_digest = hashlib.sha256((tikv_roots[0] / "Cargo.lock").read_bytes()).hexdigest()
        args.cargo_config.write_text(configs[initial_lock_digest], encoding="utf-8")

        go_online = {
            "GOMODCACHE": str(args.go_download_cache),
            "GOPROXY": "https://proxy.golang.org",
            "GOSUMDB": "sum.golang.org",
            "GOTOOLCHAIN": "local",
        }
        go_modules = 0
        for record in records:
            for commit in unique_commits(record):
                root = worktrees[(record["name"], commit)]
                if not (root / "go.mod").is_file():
                    continue
                run(["go", "mod", "download", "all"], cwd=root, environment=go_online, attempts=4)
                go_modules += 1
        print(
            f"prepared {len(roots_by_lock)} distinct TiKV Cargo lockfile(s) "
            f"and {go_modules} Go module checkout(s)"
        )
    finally:
        shutil.rmtree(temporary_root, ignore_errors=True)
        for repository in repositories_with_worktrees:
            remove_worktrees(repository)
        for record in records:
            repository = args.workspace / record["name"]
            run(["git", "reset", "--hard", "--quiet", "HEAD"], cwd=repository)
            remove_worktrees(repository)
            status = run(
                ["git", "status", "--porcelain=v1"],
                cwd=repository,
                capture_stdout=True,
            ).stdout
            if status:
                raise RuntimeError(f"dependency preparation dirtied {record['github']}: {status}")

    shutil.rmtree(args.go_download_cache / "cache" / "vcs", ignore_errors=True)
    args.go_module_cache.mkdir(parents=True, exist_ok=True)
    for child in args.go_module_cache.iterdir():
        if child.is_dir() and not child.is_symlink():
            shutil.rmtree(child)
        else:
            child.unlink()
    run(["cp", "-a", f"{args.go_download_cache}/.", str(args.go_module_cache)])

    for git_directory in args.cargo_vendor.rglob(".git"):
        raise RuntimeError(f"Git metadata leaked into Cargo vendor directory: {git_directory}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"error: {error}", file=sys.stderr)
        raise SystemExit(1)
