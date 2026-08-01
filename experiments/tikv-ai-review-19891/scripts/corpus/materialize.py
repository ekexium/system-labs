#!/usr/bin/env python3
"""Materialize one fixed corpus with only allowed Git objects and natural refs."""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time
from typing import Any

SHA_RE = re.compile(r"^[0-9a-f]{40}$")
REF_COMPONENT_RE = re.compile(r"^[A-Za-z0-9._/-]+$")
REAL_RELEASE_TAG_REPOSITORIES = {"tikv/tikv", "pingcap/tidb", "tikv/pd"}


def run(
    args: list[str],
    *,
    cwd: pathlib.Path | None = None,
    allowed_codes: tuple[int, ...] = (0,),
    attempts: int = 1,
) -> subprocess.CompletedProcess[str]:
    environment = os.environ.copy()
    environment.update(
        {
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_CONFIG_NOSYSTEM": "1",
            "LC_ALL": "C.UTF-8",
        }
    )
    process: subprocess.CompletedProcess[str] | None = None
    for attempt in range(1, attempts + 1):
        process = subprocess.run(
            args,
            cwd=cwd,
            env=environment,
            text=True,
            capture_output=True,
            check=False,
        )
        if process.returncode in allowed_codes:
            return process
        if attempt < attempts:
            time.sleep(min(attempt * 2, 15))
    assert process is not None
    raise RuntimeError(
        f"command failed ({process.returncode}): {' '.join(args)}\n"
        f"stdout:\n{process.stdout}\nstderr:\n{process.stderr}"
    )


def validate_record(record: dict[str, Any]) -> None:
    expected = {
        "name",
        "github",
        "clone_url",
        "default_branch",
        "default_branch_tip_at_cutoff",
        "endpoints",
        "pinned_dependency_commits",
        "allowed_roots",
        "initial_checkout",
    }
    if set(record) != expected:
        raise ValueError(f"unexpected repository record keys for {record.get('github')}: {sorted(record)}")
    if record["clone_url"] != f"https://github.com/{record['github']}.git":
        raise ValueError(f"non-GitHub clone URL for {record['github']}")
    if not REF_COMPONENT_RE.fullmatch(record["default_branch"]):
        raise ValueError(f"unsafe default branch for {record['github']}")
    for value in (
        record["default_branch_tip_at_cutoff"],
        record["initial_checkout"],
        *record["allowed_roots"],
        *record["pinned_dependency_commits"],
        *record["endpoints"].values(),
    ):
        if not isinstance(value, str) or SHA_RE.fullmatch(value) is None:
            raise ValueError(f"invalid commit in {record['github']}: {value!r}")
    if record["initial_checkout"] not in record["allowed_roots"]:
        raise ValueError(f"initial checkout is not allowed for {record['github']}")


def fetch_root(repository: pathlib.Path, sha: str, index: int) -> None:
    run(
        [
            "git",
            "fetch",
            "--no-tags",
            "--force",
            "origin",
            f"+{sha}:refs/corpus-fetch/{index}",
        ],
        cwd=repository,
        attempts=8,
    )
    resolved = run(["git", "rev-parse", f"refs/corpus-fetch/{index}^{{commit}}"], cwd=repository)
    if resolved.stdout.strip() != sha:
        raise RuntimeError(f"fetched root mismatch: expected {sha}, got {resolved.stdout.strip()}")


def materialize_repository(record: dict[str, Any], workspace: pathlib.Path) -> str:
    validate_record(record)
    name = record["name"]
    repository = workspace / name
    if repository.exists():
        raise RuntimeError(f"workspace path already exists: {repository}")
    repository.mkdir(mode=0o755)

    try:
        run(["git", "init", "--quiet"], cwd=repository)
        run(["git", "remote", "add", "origin", record["clone_url"]], cwd=repository)

        for index, sha in enumerate(record["allowed_roots"]):
            fetch_root(repository, sha, index)

        default_branch = record["default_branch"]
        run(
            [
                "git",
                "update-ref",
                f"refs/heads/{default_branch}",
                record["default_branch_tip_at_cutoff"],
            ],
            cwd=repository,
        )

        if record["github"] in REAL_RELEASE_TAG_REPOSITORIES:
            for endpoint_name, expected_commit in sorted(record["endpoints"].items()):
                if not endpoint_name.startswith("v"):
                    continue
                run(
                    [
                        "git",
                        "fetch",
                        "--no-tags",
                        "--force",
                        "origin",
                        f"+refs/tags/{endpoint_name}:refs/tags/{endpoint_name}",
                    ],
                    cwd=repository,
                    attempts=8,
                )
                actual = run(
                    ["git", "rev-parse", f"refs/tags/{endpoint_name}^{{commit}}"],
                    cwd=repository,
                ).stdout.strip()
                if actual != expected_commit:
                    raise RuntimeError(
                        f"tag {record['github']} {endpoint_name} moved: {actual} != {expected_commit}"
                    )

        run(["git", "checkout", "--quiet", "--detach", record["initial_checkout"]], cwd=repository)
        temporary_refs = run(
            ["git", "for-each-ref", "--format=%(refname)", "refs/corpus-fetch/"],
            cwd=repository,
        ).stdout.splitlines()
        for reference in temporary_refs:
            run(["git", "update-ref", "-d", reference], cwd=repository)

        run(["git", "remote", "remove", "origin"], cwd=repository)
        run(["git", "reflog", "expire", "--expire=now", "--expire-unreachable=now", "--all"], cwd=repository)
        run(["git", "repack", "-Ad"], cwd=repository)
        run(["git", "prune", "--expire=now"], cwd=repository)
        run(["git", "config", "gc.auto", "0"], cwd=repository)

        for sha in record["allowed_roots"]:
            run(["git", "cat-file", "-e", f"{sha}^{{commit}}"], cwd=repository)

        unreachable = run(
            ["git", "fsck", "--full", "--no-reflogs", "--unreachable"],
            cwd=repository,
        )
        if unreachable.stdout.strip() or unreachable.stderr.strip():
            raise RuntimeError(
                f"unreachable or corrupt objects remain in {record['github']}:\n"
                f"{unreachable.stdout}{unreachable.stderr}"
            )

        forbidden_refs = run(
            [
                "git",
                "for-each-ref",
                "--format=%(refname)",
                "refs/remotes/",
                "refs/pull/",
                "refs/notes/",
                "refs/replace/",
                "refs/stash",
                "refs/corpus-fetch/",
            ],
            cwd=repository,
        ).stdout.strip()
        if forbidden_refs:
            raise RuntimeError(f"forbidden refs remain in {record['github']}: {forbidden_refs}")
        if run(["git", "remote"], cwd=repository).stdout.strip():
            raise RuntimeError(f"remote remains in {record['github']}")
        if run(["git", "status", "--porcelain=v1"], cwd=repository).stdout:
            raise RuntimeError(f"dirty materialized repository: {record['github']}")

        return record["github"]
    except BaseException:
        shutil.rmtree(repository, ignore_errors=True)
        raise


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=pathlib.Path, required=True)
    parser.add_argument("--workspace", type=pathlib.Path, required=True)
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    if manifest.get("schema_version") != 1:
        raise ValueError("unsupported corpus manifest schema")
    records = manifest.get("repositories")
    if not isinstance(records, list) or not records:
        raise ValueError("manifest has no repositories")
    if args.jobs < 1 or args.jobs > 16:
        raise ValueError("--jobs must be from 1 through 16")

    if args.workspace.exists():
        if any(args.workspace.iterdir()):
            raise RuntimeError(f"workspace is not empty: {args.workspace}")
    else:
        args.workspace.mkdir(parents=True)
    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as executor:
            futures = {
                executor.submit(materialize_repository, record, args.workspace): record["github"]
                for record in records
            }
            for future in concurrent.futures.as_completed(futures):
                repository = futures[future]
                future.result()
                print(f"materialized {repository}", file=sys.stderr)
    except BaseException:
        shutil.rmtree(args.workspace, ignore_errors=True)
        raise

    actual = sorted(path.name for path in args.workspace.iterdir())
    expected = sorted(record["name"] for record in records)
    if actual != expected:
        raise RuntimeError(f"workspace mismatch: {actual} != {expected}")


if __name__ == "__main__":
    main()
