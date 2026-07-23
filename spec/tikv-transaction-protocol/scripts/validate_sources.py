#!/usr/bin/env python3
"""Validate the pinned production sources and model-checking toolchain manifest."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
import tomllib
import urllib.error
import urllib.parse
import urllib.request
from datetime import date
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
LOCK_PATH = ROOT / "sources.lock.toml"
PACKAGE_PATH = ROOT / "package.json"
MAPPING_PATH = ROOT / "MODEL_CODE_MAPPING.md"
FULL_SHA = re.compile(r"^[0-9a-f]{40}$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")


class ValidationError(Exception):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValidationError(message)


def get(mapping: dict[str, Any], key: str, context: str) -> Any:
    require(key in mapping, f"{context} is missing {key!r}")
    return mapping[key]


def fetch(url: str) -> bytes:
    request = urllib.request.Request(
        url,
        headers={
            "Accept": "application/json",
            "User-Agent": "tikv-transaction-protocol-model-source-validator",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            require(response.status == 200, f"GET {url} returned HTTP {response.status}")
            return response.read()
    except (urllib.error.URLError, TimeoutError) as error:
        raise ValidationError(f"GET {url} failed: {error}") from error


def fetch_json(url: str) -> dict[str, Any]:
    try:
        value = json.loads(fetch(url))
    except json.JSONDecodeError as error:
        raise ValidationError(f"GET {url} did not return JSON: {error}") from error
    require(isinstance(value, dict), f"GET {url} did not return a JSON object")
    return value


def validate_repository(name: str, repository: dict[str, Any]) -> None:
    context = f"repositories.{name}"
    url = get(repository, "url", context)
    revision = get(repository, "revision", context)
    branch = get(repository, "branch", context)
    commit_date = get(repository, "commit_date", context)

    require(isinstance(url, str) and url.startswith("https://github.com/") and url.endswith(".git"),
            f"{context}.url must be a canonical HTTPS GitHub clone URL")
    require(isinstance(revision, str) and FULL_SHA.fullmatch(revision) is not None,
            f"{context}.revision must be a full lowercase Git SHA")
    require(isinstance(branch, str) and branch != "", f"{context}.branch must be non-empty")
    if isinstance(commit_date, date):
        repository["commit_date"] = commit_date.isoformat()
    elif isinstance(commit_date, str):
        try:
            date.fromisoformat(commit_date)
        except ValueError as error:
            raise ValidationError(f"{context}.commit_date must be an ISO date") from error
    else:
        raise ValidationError(f"{context}.commit_date must be an ISO date")


def github_slug(repository_url: str) -> str:
    return repository_url.removeprefix("https://github.com/").removesuffix(".git")


def validate_online_repository(name: str, repository: dict[str, Any]) -> None:
    slug = github_slug(repository["url"])
    revision = repository["revision"]
    metadata = fetch_json(f"https://api.github.com/repos/{slug}/commits/{revision}")
    require(metadata.get("sha") == revision, f"{name} revision did not resolve exactly")
    commit = metadata.get("commit")
    require(isinstance(commit, dict), f"{name} commit metadata is missing")
    committer = commit.get("committer")
    require(isinstance(committer, dict), f"{name} committer metadata is missing")
    committed_at = committer.get("date")
    require(isinstance(committed_at, str), f"{name} committer date is missing")
    require(committed_at.startswith(repository["commit_date"]),
            f"{name} commit_date does not match the pinned commit")


def validate_dependency_revisions(
    repositories: dict[str, dict[str, Any]],
) -> None:
    client = repositories["client_go"]
    client_slug = github_slug(client["url"])
    go_mod = fetch(
        "https://raw.githubusercontent.com/"
        f"{client_slug}/{client['revision']}/go.mod"
    ).decode()
    dependency_lines = tuple(
        line.strip()
        for line in go_mod.splitlines()
        if line.strip().startswith("github.com/pingcap/kvproto ")
    )
    require(
        len(dependency_lines) == 1,
        "client-go go.mod must contain one kvproto dependency",
    )
    require(
        client["kvproto_revision"][:12] in dependency_lines[0],
        "client-go kvproto revision disagrees with its pinned go.mod",
    )

    tikv = repositories["tikv"]
    tikv_slug = github_slug(tikv["url"])
    cargo_lock = tomllib.loads(fetch(
        "https://raw.githubusercontent.com/"
        f"{tikv_slug}/{tikv['revision']}/Cargo.lock"
    ).decode())
    kvproto_packages = tuple(
        package
        for package in cargo_lock.get("package", ())
        if package.get("name") == "kvproto"
    )
    require(
        len(kvproto_packages) == 1,
        "TiKV Cargo.lock must contain one kvproto package",
    )
    source = kvproto_packages[0].get("source")
    require(
        isinstance(source, str) and tikv["kvproto_revision"] in source,
        "TiKV kvproto revision disagrees with its pinned Cargo.lock",
    )


def validate_model_action_mapping() -> None:
    mapping = MAPPING_PATH.read_text()
    model_references = set(re.findall(
        r"`((?:core|mvcc|coordinator)\.[A-Za-z_][A-Za-z0-9_]*)`",
        mapping,
    ))
    declarations: dict[str, set[str]] = {}
    for module in ("core", "mvcc", "coordinator"):
        source = (ROOT / "quint" / f"{module}.qnt").read_text()
        declarations[module] = set(re.findall(
            r"^\s*(?:action|pure\s+def|def|pure\s+val|val)\s+"
            r"([A-Za-z_][A-Za-z0-9_]*)",
            source,
            flags=re.MULTILINE,
        ))
    stale = sorted(
        reference
        for reference in model_references
        if reference.split(".", 1)[1]
        not in declarations[reference.split(".", 1)[0]]
    )
    require(not stale, f"model/code mapping has stale symbols: {stale}")

    core_actions = set(re.findall(
        r"^\s*action\s+([A-Za-z_][A-Za-z0-9_]*)",
        (ROOT / "quint" / "core.qnt").read_text(),
        flags=re.MULTILINE,
    ))
    mapped_core_actions = {
        reference.split(".", 1)[1]
        for reference in model_references
        if reference.startswith("core.")
    }
    missing = sorted(core_actions - mapped_core_actions)
    require(not missing, f"core actions missing model/code mappings: {missing}")


def validate_manifest(online: bool) -> None:
    with LOCK_PATH.open("rb") as lock_file:
        manifest = tomllib.load(lock_file)

    require(manifest.get("schema_version") == 1, "schema_version must be 1")
    require(manifest.get("baseline") == "classic-master", "baseline must be classic-master")

    repositories = get(manifest, "repositories", "manifest")
    require(isinstance(repositories, dict), "repositories must be a table")
    require(set(repositories) == {"client_go", "tikv", "kvproto"},
            "repositories must contain exactly client_go, tikv, and kvproto")
    for name, repository in repositories.items():
        require(isinstance(repository, dict), f"repositories.{name} must be a table")
        validate_repository(name, repository)

    compatibility = get(manifest, "compatibility", "manifest")
    wire = get(compatibility, "transaction_wire_schema", "compatibility")
    require(wire.get("path") == "proto/kvrpcpb.proto",
            "transaction wire schema must be proto/kvrpcpb.proto")
    require(wire.get("status") == "identical", "transaction wire schema status must be identical")
    require(repositories["client_go"].get("kvproto_revision") == wire.get("client_go_revision"),
            "client-go kvproto revision disagrees with compatibility metadata")
    require(repositories["tikv"].get("kvproto_revision") == wire.get("tikv_revision"),
            "TiKV kvproto revision disagrees with compatibility metadata")
    for key in ("client_go_revision", "tikv_revision"):
        require(isinstance(wire.get(key), str) and FULL_SHA.fullmatch(wire[key]) is not None,
                f"compatibility.transaction_wire_schema.{key} must be a full SHA")

    tools = get(manifest, "tools", "manifest")
    quint = get(tools, "quint", "tools")
    apalache = get(tools, "apalache", "tools")
    package = json.loads(PACKAGE_PATH.read_text())
    require(quint.get("package") == "@informalsystems/quint", "unexpected Quint package")
    require(package.get("devDependencies", {}).get(quint["package"]) == quint.get("version"),
            "package.json Quint version disagrees with sources.lock.toml")
    require(apalache.get("archive") == "apalache.tgz",
            "Apalache archive must be the release's apalache.tgz asset")
    require(isinstance(apalache.get("sha256"), str) and
            SHA256.fullmatch(apalache["sha256"]) is not None,
            "Apalache sha256 must be a full lowercase digest")
    require(re.fullmatch(r"\d+\.\d+\.\d+", str(apalache.get("version"))) is not None,
            "Apalache version must be an exact semantic version")
    validate_model_action_mapping()

    if not online:
        return

    for name, repository in repositories.items():
        validate_online_repository(name, repository)
    validate_dependency_revisions(repositories)

    schema_path = wire["path"]
    kvproto_url = repositories["kvproto"]["url"]
    slug = github_slug(kvproto_url)
    client_schema = fetch(
        f"https://raw.githubusercontent.com/{slug}/{wire['client_go_revision']}/{schema_path}"
    )
    tikv_schema = fetch(
        f"https://raw.githubusercontent.com/{slug}/{wire['tikv_revision']}/{schema_path}"
    )
    require(client_schema == tikv_schema,
            "client-go and TiKV transaction wire schemas differ")

    quint_version = quint["version"]
    quint_package = urllib.parse.quote(quint["package"], safe="")
    npm_metadata = fetch_json(f"https://registry.npmjs.org/{quint_package}/{quint_version}")
    require(npm_metadata.get("version") == quint_version, "pinned Quint package version does not exist")

    apalache_version = apalache["version"]
    release = fetch_json(
        f"https://api.github.com/repos/apalache-mc/apalache/releases/tags/v{apalache_version}"
    )
    require(release.get("tag_name") == f"v{apalache_version}",
            "pinned Apalache release does not exist")
    assets = release.get("assets")
    require(isinstance(assets, list), "Apalache release assets are missing")
    archive_assets = tuple(
        asset
        for asset in assets
        if isinstance(asset, dict) and asset.get("name") == apalache["archive"]
    )
    require(len(archive_assets) == 1, "pinned Apalache archive does not exist")
    require(
        archive_assets[0].get("digest") == f"sha256:{apalache['sha256']}",
        "pinned Apalache archive digest disagrees with the release",
    )

    digest = hashlib.sha256(client_schema).hexdigest()
    print(f"validated wire schema sha256={digest}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--online", action="store_true", help="resolve commits and compare wire schemas")
    arguments = parser.parse_args()
    try:
        validate_manifest(arguments.online)
    except (ValidationError, OSError, tomllib.TOMLDecodeError, json.JSONDecodeError) as error:
        print(f"source validation failed: {error}", file=sys.stderr)
        return 1
    print(f"validated {LOCK_PATH.name}{' online' if arguments.online else ''}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
