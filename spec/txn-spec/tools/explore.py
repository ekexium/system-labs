#!/usr/bin/env python3
"""Find a state satisfying a Quint expression; retain bounds, source hashes and a trace."""
import argparse
from datetime import datetime, timezone
import difflib
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import tempfile

from tools import bootstrap

from tools.project import ROOT
QUINT = ROOT / "node_modules/.bin/quint"


def sources(path, seen=None):
    seen = {} if seen is None else seen
    path = path.resolve()
    if str(path) in seen:
        return seen
    source = path.read_text()
    seen[str(path)] = hashlib.sha256(source.encode()).hexdigest()
    for imported in re.findall(r'\bfrom\s+"([^"]+)"', source):
        child = path.parent / imported
        if child.suffix != ".qnt":
            child = Path(str(child) + ".qnt")
        sources(child, seen)
    return seen


def result_from_log(code, log):
    stats = re.findall(r"([\d,]+) states generated, ([\d,]+) distinct states found, ([\d,]+) states left on queue", log)
    states = re.findall(r"(?ms)^State (\d+): <([^>]+)>\n(.*?)(?=^State \d+: <|^[\d,]+ states generated,|\Z)", log)
    result = {"status": "ERROR", "exit_code": code, "states": states}
    if stats:
        result["generated"], result["distinct"], result["remaining"] = (int(v.replace(",", "")) for v in stats[-1])
    if code != 0 and stats and states and "[violation]" in log and re.search(r"Error: Invariant \S+ is violated\.", log):
        result["status"] = "WITNESS"
    elif code == 0 and stats and result["remaining"] == 0 and "Model checking completed. No error has been found." in log:
        result["status"] = "UNREACHABLE_IN_INSTANCE"
    return result


def render(result, out):
    status = result["status"]
    lines = ["# " + result["module"], "", "Status: **" + status + "**", "",
             "Target: `" + result["target"].replace("`", "\\`") + "`", "",
             "WITNESS means a possible execution in this model. UNREACHABLE_IN_INSTANCE means only",
             "that this explicit finite instance was exhausted. Neither identifies an incident's root cause",
             "without implementation evidence. Assumptions and omitted behaviors remain applicable.", "",
             "[Raw TLC output](tlc.log)", "", "Source hashes (including imports):", "", "```json",
             json.dumps(result.get("sources", {}), indent=2), "```", ""]
    if "distinct" in result:
        lines += [f"Search: {result['distinct']} distinct states; {result['remaining']} left in the queue.", ""]
    if "error" in result:
        lines += ["Error: " + result["error"], ""]
    previous = []
    for index, action, body in result.get("states", []):
        name = action.split(" line ")[0].removeprefix(result["module"] + "_txn_")
        current = body.strip().splitlines()
        lines += [f"## {int(index) - 1}. {name}", ""]
        if not previous:
            lines += ["```text", *current, "```", ""]
        else:
            diff = list(difflib.unified_diff(previous, current, fromfile="before", tofile="after", n=1))
            lines += ["```diff", *[line.rstrip() for line in diff], "```", ""]
        previous = current
    (out / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    (out / "result.md").write_text("\n".join(lines))


def search(file, module, target, timeout=300):
    if not re.fullmatch(r"[A-Za-z_]\w*", module):
        raise ValueError("module must be a Quint identifier")
    parent = ROOT / "artifacts/queries"
    parent.mkdir(parents=True, exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix=module + "-", dir=parent))
    result = {"status": "RUNNING", "module": module, "target": target,
              "started_at": datetime.now(timezone.utc).isoformat(), "file": str(file.resolve()),
              "backend": "TLC", "report": str(out / "result.md")}
    render(result, out)
    try:
        result["sources"] = sources(file)
        bootstrap.apalache()
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0)); port = sock.getsockname()[1]
        argv = [str(QUINT), "verify", str(file.resolve()), "--main=" + module,
                "--backend=tlc", "--invariant=not(" + target + ")", "--apalache-version=0.56.1",
                f"--server-endpoint=localhost:{port}", "--tlc-config=" + str(ROOT / "config/tlc.json"), "--verbosity=3"]
        with bootstrap.checker_env() as child_env, (out / "tlc.log").open("w") as log:
            with subprocess.Popen(argv, cwd=out, stdout=log, stderr=subprocess.STDOUT,
                                  start_new_session=True, env=child_env) as proc:
                try:
                    code = proc.wait(timeout=timeout)
                except subprocess.TimeoutExpired:
                    os.killpg(proc.pid, signal.SIGKILL); proc.wait()
                    raise RuntimeError("Search timed out; this is not an unreachable result")
        result.update(result_from_log(code, (out / "tlc.log").read_text()))
    except Exception as error:
        result.update(status="ERROR", error=str(error))
    render(result, out)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("module", help="Quint module; examples: sameCommitTs, pendingSecondary")
    parser.add_argument("--file", type=Path, default=ROOT / "cases/queries.qnt")
    parser.add_argument("--target", default="target", help="Quint Boolean expression, evaluated in the module")
    parser.add_argument("--timeout", type=int, default=300)
    args = parser.parse_args()
    result = search(args.file, args.module, args.target, args.timeout)
    print(result["status"])
    print(result["report"])
    return int(result["status"] == "ERROR")


if __name__ == "__main__":
    raise SystemExit(main())
