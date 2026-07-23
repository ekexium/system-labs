#!/usr/bin/env python3
"""Run the pinned Apalache checks for the bounded Quint profiles."""

from __future__ import annotations

import argparse
import hashlib
import shutil
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
import tomllib
import urllib.request
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Iterator

ROOT = Path(__file__).resolve().parents[1]
QUINT = ROOT / "node_modules" / ".bin" / "quint"
TRACE_DIR = ROOT / "build" / "traces"
LOCK_PATH = ROOT / "sources.lock.toml"


@dataclass(frozen=True)
class Profile:
    name: str
    steps: int
    init: str = "init"
    step: str = "step"
    module_name: str | None = None
    file_path: str | None = None

    @property
    def path(self) -> Path:
        if self.file_path is not None:
            return ROOT / self.file_path
        return ROOT / "quint" / "profiles" / f"check{self.name}.qnt"

    @property
    def module(self) -> str:
        return self.module_name if self.module_name is not None else f"check{self.name}"


DEEP_PROFILES = (
    Profile(
        "Generated", 3, "init", "step",
        "checkGeneratedFormal", "quint/profiles/formalGenerated.qnt"
    ),
    Profile(
        "Prewrite", 1, "init", "step",
        "checkPrewriteFormal", "quint/profiles/formalPrewrite.qnt"
    ),
    Profile(
        "Commit", 1, "init", "step",
        "checkCommitFormal", "quint/profiles/formalCommit.qnt"
    ),
    Profile(
        "Read", 1, "init", "step",
        "checkReadFormal", "quint/profiles/formalRead.qnt"
    ),
    Profile(
        "Pessimistic", 2, "init", "step",
        "checkPessimisticFormal", "quint/profiles/formalPessimistic.qnt"
    ),
    Profile(
        "Faults", 1, "init", "step",
        "checkFaultsFormal", "quint/profiles/formalFaults.qnt"
    ),
    Profile(
        "Status", 1, "init", "step",
        "checkStatusFormal", "quint/profiles/formalStatus.qnt"
    ),
    Profile(
        "Recovery", 1, "init", "step",
        "checkRecoveryFormal", "quint/profiles/formalRecovery.qnt"
    ),
    Profile(
        "Pipelined", 2, "init", "step",
        "checkPipelinedFormal", "quint/profiles/formalPipelined.qnt"
    ),
    Profile(
        "Lifetime", 1, "init", "step",
        "checkLifetimeFormal", "quint/profiles/formalLifetime.qnt"
    ),
)
SMOKE_PROFILES = (
    Profile(
        "Generated", 1, "init", "step",
        "checkGeneratedFormal", "quint/profiles/formalGenerated.qnt"
    ),
)


def apalache_release() -> tuple[str, str, str]:
    with LOCK_PATH.open("rb") as lock_file:
        manifest = tomllib.load(lock_file)
    release = manifest["tools"]["apalache"]
    return (
        str(release["version"]),
        str(release["archive"]),
        str(release["sha256"]),
    )


def apalache_binary(
    version: str,
    archive_name: str,
    expected_sha256: str,
) -> Path:
    distribution = (
        Path.home()
        / ".quint"
        / f"apalache-dist-{version}"
    )
    binary = distribution / "apalache" / "bin" / "apalache-mc"
    digest_marker = distribution / ".archive-sha256"
    if (
        binary.is_file()
        and digest_marker.is_file()
        and digest_marker.read_text().strip() == expected_sha256
    ):
        return binary

    distribution.mkdir(parents=True, exist_ok=True)
    archive_url = (
        "https://github.com/apalache-mc/apalache/releases/download/"
        f"v{version}/{archive_name}"
    )
    print(f"downloading Apalache {version}", flush=True)
    with tempfile.NamedTemporaryFile(suffix=".tgz") as archive_file:
        with urllib.request.urlopen(archive_url, timeout=60) as response:
            shutil.copyfileobj(response, archive_file)
        archive_file.flush()
        archive_file.seek(0)
        archive_digest = hashlib.file_digest(
            archive_file,
            "sha256",
        ).hexdigest()
        if archive_digest != expected_sha256:
            raise RuntimeError(
                f"Apalache archive sha256 is {archive_digest}, "
                f"expected {expected_sha256}"
            )
        with tarfile.open(archive_file.name, mode="r:gz") as archive:
            archive.extractall(distribution, filter="data")
    if not binary.is_file():
        raise OSError(f"Apalache archive did not contain {binary}")
    digest_marker.write_text(f"{expected_sha256}\n")
    return binary


def available_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.bind(("127.0.0.1", 0))
        return int(listener.getsockname()[1])


def wait_for_server(
    process: subprocess.Popen[bytes],
    host: str,
    port: int,
    timeout_seconds: float = 60.0,
) -> None:
    deadline = time.monotonic() + timeout_seconds
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError(
                f"Apalache server exited with status {process.returncode}"
            )
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as connection:
            connection.settimeout(0.25)
            if connection.connect_ex((host, port)) == 0:
                return
        time.sleep(0.25)
    raise TimeoutError(f"Apalache server did not listen on {host}:{port}")


def validate_apalache_binary(binary: Path, expected_version: str) -> None:
    result = subprocess.run(
        (str(binary), "version"),
        cwd=ROOT,
        check=True,
        capture_output=True,
        text=True,
        timeout=30,
    )
    actual_version = result.stdout.strip()
    if actual_version != expected_version:
        raise RuntimeError(
            f"Apalache binary reports {actual_version!r}, "
            f"expected {expected_version!r}"
        )


@contextmanager
def checker_endpoint(
    version: str,
    archive_name: str,
    expected_sha256: str,
) -> Iterator[str]:
    binary = apalache_binary(version, archive_name, expected_sha256)
    host = "127.0.0.1"
    port = available_port()
    endpoint = f"{host}:{port}"
    log_path = ROOT / "build" / "apalache-server.log"
    log_path.parent.mkdir(parents=True, exist_ok=True)
    print(f"starting Apalache {version} on {endpoint}", flush=True)
    with log_path.open("wb") as log_file:
        process = subprocess.Popen(
            (str(binary), "server", f"--port={port}"),
            cwd=ROOT,
            stdout=log_file,
            stderr=subprocess.STDOUT,
        )
        try:
            wait_for_server(process, host, port)
            yield endpoint
        finally:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=10)


def select_profiles(tier: str, selected_name: str | None) -> tuple[Profile, ...]:
    profiles = DEEP_PROFILES if tier == "deep" else SMOKE_PROFILES
    if selected_name is None:
        return profiles
    matches = tuple(
        profile
        for profile in DEEP_PROFILES
        if profile.name.lower() == selected_name.lower()
    )
    if not matches:
        available = ", ".join(profile.name for profile in DEEP_PROFILES)
        raise ValueError(f"unknown profile {selected_name!r}; choose one of: {available}")
    return matches


def verify(profile: Profile, endpoint: str) -> None:
    trace_path = TRACE_DIR / f"{profile.module}-counterexample.itf.json"
    command = [
        str(QUINT),
        "verify",
        str(profile.path.relative_to(ROOT)),
        "--main",
        profile.module,
        "--init",
        profile.init,
        "--step",
        profile.step,
        "--invariant",
        "invariant",
        "--max-steps",
        str(profile.steps),
        "--out-itf",
        str(trace_path),
        "--verbosity",
        "1",
    ]
    command.extend(("--server-endpoint", endpoint))
    print(f"checking {profile.module} to depth {profile.steps}", flush=True)
    subprocess.run(command, cwd=ROOT, check=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--tier",
        choices=("smoke", "deep"),
        default="deep",
        help="select the smoke check or all release checks",
    )
    parser.add_argument(
        "--profile",
        help="run one named deep profile at its release depth",
    )
    arguments = parser.parse_args()

    if not QUINT.is_file():
        print("local Quint executable is missing; run npm install", file=sys.stderr)
        return 1

    try:
        profiles = select_profiles(arguments.tier, arguments.profile)
        version, archive_name, archive_sha256 = apalache_release()
        TRACE_DIR.mkdir(parents=True, exist_ok=True)
        with checker_endpoint(
            version,
            archive_name,
            archive_sha256,
        ) as endpoint:
            for profile in profiles:
                verify(profile, endpoint)
    except (
        KeyError,
        OSError,
        RuntimeError,
        TimeoutError,
        ValueError,
        subprocess.CalledProcessError,
        subprocess.TimeoutExpired,
        tarfile.TarError,
    ) as error:
        print(f"profile verification failed: {error}", file=sys.stderr)
        return 1

    print(f"verified {len(profiles)} bounded profile(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
