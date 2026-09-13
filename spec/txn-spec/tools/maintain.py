#!/usr/bin/env python3
"""Report source drift and record explicitly reviewed source baselines."""
import argparse
import difflib
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
import tarfile
import urllib.request

from tools.project import ROOT


def production(text):
    # Rust inline unit tests are evidence, not an implementation-rule change.
    return re.split(r"#\[cfg\(test\)\]\s*(?:pub\s+)?mod\s+tests\b", text, maxsplit=1)[0]


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


def inventory(tree, roots):
    result = {}
    for root in roots:
        p = tree / root
        files = p.rglob("*") if p.is_dir() else [p]
        for f in files:
            if not f.is_file() or f.suffix not in (".go", ".rs") or f.name.endswith("_test.go"):
                continue
            text = f.read_text()
            result[str(f.relative_to(tree))] = {"file": digest(text), "production": digest(production(text))}
    return result


def fetch(repo, ref, cache):
    # Resolve a mutable ref once, then download only its immutable commit.
    if not re.fullmatch(r"[0-9a-f]{40}", ref):
        with urllib.request.urlopen(f"https://api.github.com/repos/{repo}/commits/{ref}", timeout=30) as r:
            ref = json.load(r)["sha"]
    dest = cache / (repo.split("/")[-1] + "-" + ref)
    if not dest.exists():
        cache.mkdir(parents=True, exist_ok=True)
        archive = cache / (ref + ".tgz")
        with urllib.request.urlopen(f"https://codeload.github.com/{repo}/tar.gz/{ref}", timeout=90) as r, archive.open("wb") as f:
            shutil.copyfileobj(r, f)
        with tarfile.open(archive) as tar:
            tar.extractall(cache, filter="data")
        archive.unlink()
    return dest, ref


def scan(manifest, repo, tree, head, base_tree=None):
    cfg = manifest["repos"][repo]
    now = inventory(tree, cfg["watch"])
    old = cfg["inventory"]
    changes = []
    for path in sorted(set(now) | set(old)):
        if now.get(path) == old.get(path):
            continue
        anchors = [a for a in manifest["anchors"] if a["repo"] == repo and a["path"] == path]
        tests_only = now.get(path, {}).get("production") == old.get(path, {}).get("production")
        change = {"path": path, "classification": "test_only" if tests_only else "mapped" if anchors else "unmapped",
                  "before": old.get(path), "after": now.get(path), "anchors": anchors}
        if base_tree is not None:
            before = (base_tree / path).read_text() if (base_tree / path).exists() else ""
            after = (tree / path).read_text() if (tree / path).exists() else ""
            diff = list(difflib.unified_diff(before.splitlines(True), after.splitlines(True),
                                           fromfile="base/" + path, tofile="head/" + path))
            change["diff"] = "".join(diff[:400])
            change["diff_truncated"] = len(diff) > 400
        changes.append(change)
    status = "CLEAN"
    if any(c["classification"] == "mapped" for c in changes):
        status = "IMPACTED"
    if any(c["classification"] == "unmapped" for c in changes):
        status = "UNMAPPED_CHANGE"
    return {"status": status, "repo": repo, "base": cfg["commit"], "head": head,
            "tree": str(tree.resolve()), "base_tree": str(base_tree.resolve()) if base_tree else None,
            "model_sha256": digest((ROOT / "models/txn.qnt").read_text()), "changes": changes,
            "review_rule": "An unmapped production change requires mapping/scope review; it is never silently CLEAN."}


def record(packet, dispositions):
    """Advance only an immutable source baseline with a disposition per change."""
    manifest_path = ROOT / "config/sources.json"
    manifest = json.loads(manifest_path.read_text())
    cfg = manifest["repos"][packet["repo"]]
    if cfg["commit"] != packet["base"] or not re.fullmatch(r"[0-9a-f]{40}", packet["head"]):
        raise ValueError("Stale packet or mutable/local head; scan an immutable upstream revision first")
    tree, head = fetch(cfg["github"], packet["head"], Path.home() / ".cache/txn-spec/sources")
    actual = scan(manifest, packet["repo"], tree, head)
    summary = lambda changes: {(c["path"], c["classification"], json.dumps(c["after"], sort_keys=True)) for c in changes}
    if summary(packet["changes"]) != summary(actual["changes"]):
        raise ValueError("Packet omitted or misclassified a source change; scan again")
    required = {c["path"] for c in actual["changes"] if c["classification"] != "test_only"}
    if set(dispositions) != required:
        raise ValueError("Dispositions must cover exactly the changed production files")
    for path, d in dispositions.items():
        if d.get("decision") not in ("no_semantic_effect", "model_updated", "contract_reviewed") or not d.get("reason") or not d.get("evidence"):
            raise ValueError("Missing decision, reason, or evidence for " + path)
    cfg.update(commit=head, inventory=inventory(tree, cfg["watch"]))
    manifest.setdefault("reviews", []).append({"repo": packet["repo"], "base": packet["base"],
        "head": head, "dispositions": dispositions})
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    artifact = ROOT / "artifacts"
    artifact.mkdir(exist_ok=True)
    (artifact / "report.json").write_text(json.dumps({"status": "STALE_SOURCE_BASELINE"}) + "\n")
    (artifact / "report.md").write_text("# Verification report\n\nStatus: **STALE_SOURCE_BASELINE**\n\nRun npm run check after recording the reviewed baseline.\n")
    return {"status": "BASELINE_RECORDED", "head": head, "next": "npm run check"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    s = sub.add_parser("scan")
    s.add_argument("--repo", choices=("tikv", "client-go"), required=True)
    s.add_argument("--tree", type=Path)
    s.add_argument("--base-tree", type=Path)
    s.add_argument("--head", default="master")
    s.add_argument("--out", type=Path, default=ROOT / "artifacts/maintenance")
    r = sub.add_parser("record-baseline", help="record reviewed dispositions, then invalidate old evidence")
    r.add_argument("--packet", type=Path, required=True)
    r.add_argument("--dispositions", type=Path, required=True)
    args = parser.parse_args()
    if args.command == "record-baseline":
        print(json.dumps(record(json.loads(args.packet.read_text()), json.loads(args.dispositions.read_text())), indent=2))
        return 0
    manifest = json.loads((ROOT / "config/sources.json").read_text())
    cfg = manifest["repos"][args.repo]
    cache = Path.home() / ".cache/txn-spec/sources"
    if args.tree:
        tree, head = args.tree, "local-tree:" + digest(json.dumps(inventory(args.tree, cfg["watch"]), sort_keys=True))
    else:
        tree, head = fetch(cfg["github"], args.head, cache)
    base = args.base_tree or fetch(cfg["github"], cfg["commit"], cache)[0]
    result = scan(manifest, args.repo, tree, head, base)
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "impact.json").write_text(json.dumps(result, indent=2) + "\n")
    lines = ["# Source impact", "", f"Status: {result['status']}", "", f"{result['base']} → {result['head']}", ""]
    for c in result["changes"]:
        lines += [f"- {c['classification']}: `{c['path']}`"]
        for a in c["anchors"]:
            lines += ["  Actions: " + ", ".join(a["actions"]) + "; properties: " + ", ".join(a["properties"])]
    (args.out / "impact.md").write_text("\n".join(lines) + "\n")
    print(result["status"] + ": " + str(args.out / "impact.md"))
    return 0 if result["status"] == "CLEAN" else 2


if __name__ == "__main__":
    sys.exit(main())
