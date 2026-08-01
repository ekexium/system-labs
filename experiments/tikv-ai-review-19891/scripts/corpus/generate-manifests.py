#!/usr/bin/env python3
"""Generate the two fixed, control-only corpus manifests from GitHub metadata."""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import subprocess
import sys
import time
import urllib.parse
from collections.abc import Iterable
from typing import Any

CUTOFFS = {
    "commit-review": "2025-02-10T03:36:49Z",
    "range-review": "2026-04-14T09:22:47Z",
}

TIKV_ENDPOINTS = {
    "commit-review": "5a4166e29d2fae21cefe645d2bd7dcf1226c9d41",
    "commit-parent": "7bc7720aab076898a1049002a0f5216b18e6a58a",
    "v8.5.2": "a150e4569fda1c64763fda297f4e09775759de4a",
    "v8.5.6": "74a92daaed2c91b11c6253593e471cd725a7b3d4",
}

CORE_REPOSITORIES = {"tikv/tikv", "pingcap/tidb", "tikv/pd", "tikv/client-go"}
LOCK_SOURCE_RE = re.compile(r'^source = "(git\+[^" ]+)"$', re.MULTILINE)
CLIENT_GO_RE = re.compile(r"^\s*github\.com/tikv/client-go/v2\s+v\S+?-([0-9a-f]{12,40})\s*$", re.MULTILINE)


class GitHub:
    def __init__(self) -> None:
        self._json_cache: dict[str, Any] = {}
        self._raw_cache: dict[str, bytes] = {}

    @staticmethod
    def _run(args: list[str]) -> bytes:
        last_error = ""
        for attempt in range(8):
            process = subprocess.run(args, capture_output=True, check=False)
            if process.returncode == 0:
                return process.stdout
            last_error = process.stderr.decode("utf-8", errors="replace").strip()
            time.sleep(min(2**attempt, 15))
        raise RuntimeError(f"command failed after retries: {' '.join(args)}\n{last_error}")

    def json(self, endpoint: str) -> Any:
        if endpoint not in self._json_cache:
            output = self._run(["gh", "api", endpoint])
            self._json_cache[endpoint] = json.loads(output)
        return self._json_cache[endpoint]

    def raw(self, endpoint: str) -> bytes:
        if endpoint not in self._raw_cache:
            self._raw_cache[endpoint] = self._run(
                ["gh", "api", "-H", "Accept: application/vnd.github.raw", endpoint]
            )
        return self._raw_cache[endpoint]

    def tag_commit(self, repository: str, tag: str) -> str:
        reference = self.json(f"repos/{repository}/git/ref/tags/{tag}")
        obj = reference["object"]
        if obj["type"] == "tag":
            obj = self.json(obj["url"].removeprefix("https://api.github.com/"))["object"]
        return str(obj["sha"])

    def full_commit(self, repository: str, revision: str) -> str:
        return str(self.json(f"repos/{repository}/commits/{revision}")["sha"])

    def repository(self, repository: str) -> dict[str, str]:
        value = self.json(f"repos/{repository}")
        return {
            "default_branch": str(value["default_branch"]),
            "clone_url": str(value["clone_url"]),
        }

    def default_tip_at(self, repository: str, cutoff: str) -> str:
        branch = self.repository(repository)["default_branch"]
        query = urllib.parse.urlencode({"sha": branch, "until": cutoff, "per_page": "1"})
        commits = self.json(f"repos/{repository}/commits?{query}")
        if not commits:
            raise RuntimeError(f"no {repository} commit before {cutoff}")
        return str(commits[0]["sha"])

    def is_ancestor(self, repository: str, ancestor: str, descendant: str) -> bool:
        if ancestor == descendant:
            return True
        comparison = self.json(f"repos/{repository}/compare/{ancestor}...{descendant}")
        return comparison.get("merge_base_commit", {}).get("sha") == ancestor


def canonical_repository(url: str) -> str:
    parsed = urllib.parse.urlsplit(url)
    return parsed.path.strip("/").removesuffix(".git")


def parse_git_sources(lock: bytes) -> dict[str, set[str]]:
    result: dict[str, set[str]] = {}
    text = lock.decode("utf-8")
    for source in sorted(set(LOCK_SOURCE_RE.findall(text))):
        parsed = urllib.parse.urlsplit(source.removeprefix("git+"))
        repository = canonical_repository(
            urllib.parse.urlunsplit((parsed.scheme, parsed.netloc, parsed.path, "", ""))
        )
        if not parsed.fragment:
            raise RuntimeError(f"Git source has no resolved commit: {source}")
        result.setdefault(repository, set()).add(parsed.fragment)
    return result


def rust_rocksdb_submodules(github: GitHub, revision: str) -> dict[str, set[str]]:
    tree = github.json(f"repos/tikv/rust-rocksdb/git/trees/{revision}?recursive=1")
    gitlinks = {
        entry["path"]: entry["sha"]
        for entry in tree["tree"]
        if entry.get("mode") == "160000"
    }
    expected = {
        "librocksdb_sys/rocksdb": "tikv/rocksdb",
        "librocksdb_sys/libtitan_sys/titan": "tikv/titan",
    }
    if set(gitlinks) != set(expected):
        raise RuntimeError(f"unexpected rust-rocksdb gitlinks at {revision}: {sorted(gitlinks)}")
    return {repository: {str(gitlinks[path])} for path, repository in expected.items()}


def merge_pins(target: dict[str, set[str]], additions: dict[str, set[str]]) -> None:
    for repository, revisions in additions.items():
        target.setdefault(repository, set()).update(revisions)


def client_go_pin(github: GitHub, tidb_revision: str) -> str:
    go_mod = github.raw(f"repos/pingcap/tidb/contents/go.mod?ref={tidb_revision}").decode("utf-8")
    match = CLIENT_GO_RE.search(go_mod)
    if match is None:
        raise RuntimeError(f"TiDB {tidb_revision} does not pin client-go with a pseudo-version")
    return github.full_commit("tikv/client-go", match.group(1))


def build_manifest(
    github: GitHub,
    case_id: str,
    repositories: Iterable[str],
    endpoint_pins: dict[str, dict[str, str]],
    dependency_pins: dict[str, set[str]],
    lock_hashes: dict[str, str],
) -> dict[str, Any]:
    cutoff = CUTOFFS[case_id]
    records: list[dict[str, Any]] = []
    repositories = sorted(repositories)

    for index, repository in enumerate(repositories, start=1):
        print(f"{case_id}: {index}/{len(repositories)} {repository}", file=sys.stderr)
        metadata = github.repository(repository)
        default_tip = github.default_tip_at(repository, cutoff)
        endpoints = endpoint_pins.get(repository, {})
        pins = set(dependency_pins.get(repository, set()))
        roots = {default_tip, *endpoints.values(), *pins}

        if case_id == "commit-review":
            initial = (
                TIKV_ENDPOINTS["commit-review"]
                if repository == "tikv/tikv"
                else next(iter(sorted(pins)), default_tip)
            )
        elif "v8.5.6" in endpoints:
            initial = endpoints["v8.5.6"]
        else:
            current_pins = dependency_pins.get(f"{repository}@v8.5.6", set())
            old_pins = dependency_pins.get(f"{repository}@v8.5.2", set())
            initial = next(iter(sorted(current_pins or old_pins)), default_tip)

        visible_roots = {default_tip, initial, *endpoints.values()}
        for pin in pins:
            if not any(github.is_ancestor(repository, pin, root) for root in visible_roots):
                raise RuntimeError(
                    f"{case_id} {repository} pin {pin} is not reachable from a natural visible root"
                )

        records.append(
            {
                "name": repository.split("/")[-1],
                "github": repository,
                "clone_url": metadata["clone_url"],
                "default_branch": metadata["default_branch"],
                "default_branch_tip_at_cutoff": default_tip,
                "endpoints": endpoints,
                "pinned_dependency_commits": sorted(pins - set(endpoints.values())),
                "allowed_roots": sorted(roots),
                "initial_checkout": initial,
            }
        )

    names = [record["name"] for record in records]
    if len(names) != len(set(names)):
        raise RuntimeError("repository basenames collide in /workspace")

    return {
        "schema_version": 1,
        "case_id": case_id,
        "cutoff": cutoff,
        "generation_inputs": {
            "tikv_cargo_lock_sha256": lock_hashes,
            "history_policy": "default branch at cutoff plus endpoint and pinned-dependency ancestors",
        },
        "repositories": records,
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=pathlib.Path, default=pathlib.Path("cases"))
    args = parser.parse_args()
    github = GitHub()

    lock_revisions = {
        "commit-review": TIKV_ENDPOINTS["commit-review"],
        "v8.5.2": TIKV_ENDPOINTS["v8.5.2"],
        "v8.5.6": TIKV_ENDPOINTS["v8.5.6"],
    }
    locks = {
        name: github.raw(f"repos/tikv/tikv/contents/Cargo.lock?ref={revision}")
        for name, revision in lock_revisions.items()
    }
    pins = {name: parse_git_sources(content) for name, content in locks.items()}

    for endpoint in ("commit-review", "v8.5.2", "v8.5.6"):
        rust_rocksdb_revisions = pins[endpoint].get("tikv/rust-rocksdb", set())
        if len(rust_rocksdb_revisions) != 1:
            raise RuntimeError(f"expected one rust-rocksdb pin at {endpoint}")
        merge_pins(pins[endpoint], rust_rocksdb_submodules(github, next(iter(rust_rocksdb_revisions))))

    tidb_endpoints = {
        "v8.5.2": github.tag_commit("pingcap/tidb", "v8.5.2"),
        "v8.5.6": github.tag_commit("pingcap/tidb", "v8.5.6"),
    }
    pd_endpoints = {
        "v8.5.2": github.tag_commit("tikv/pd", "v8.5.2"),
        "v8.5.6": github.tag_commit("tikv/pd", "v8.5.6"),
    }
    client_endpoints = {
        version: client_go_pin(github, revision) for version, revision in tidb_endpoints.items()
    }

    commit_endpoint_pins = {
        "tikv/tikv": {
            "parent": TIKV_ENDPOINTS["commit-parent"],
            "head": TIKV_ENDPOINTS["commit-review"],
        }
    }
    range_endpoint_pins = {
        "tikv/tikv": {"v8.5.2": TIKV_ENDPOINTS["v8.5.2"], "v8.5.6": TIKV_ENDPOINTS["v8.5.6"]},
        "pingcap/tidb": tidb_endpoints,
        "tikv/pd": pd_endpoints,
        "tikv/client-go": client_endpoints,
    }

    commit_dependencies = {repository: set(values) for repository, values in pins["commit-review"].items()}
    range_dependencies: dict[str, set[str]] = {}
    for endpoint in ("v8.5.2", "v8.5.6"):
        for repository, values in pins[endpoint].items():
            range_dependencies.setdefault(repository, set()).update(values)
            range_dependencies[f"{repository}@{endpoint}"] = set(values)

    commit_repositories = set(commit_dependencies) | CORE_REPOSITORIES
    range_repositories = (
        {key for key in range_dependencies if "@" not in key} | CORE_REPOSITORIES
    )

    manifests = {
        "commit-review": build_manifest(
            github,
            "commit-review",
            commit_repositories,
            commit_endpoint_pins,
            commit_dependencies,
            {"commit-review": hashlib.sha256(locks["commit-review"]).hexdigest()},
        ),
        "range-review": build_manifest(
            github,
            "range-review",
            range_repositories,
            range_endpoint_pins,
            range_dependencies,
            {
                "v8.5.2": hashlib.sha256(locks["v8.5.2"]).hexdigest(),
                "v8.5.6": hashlib.sha256(locks["v8.5.6"]).hexdigest(),
            },
        ),
    }

    args.output.mkdir(parents=True, exist_ok=True)
    for case_id, manifest in manifests.items():
        path = args.output / f"{case_id}.corpus.json"
        path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(path)


if __name__ == "__main__":
    main()
