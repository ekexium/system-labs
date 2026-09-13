#!/usr/bin/env python3
"""Generate model traces, retain short witnesses for required replay coverage."""
import hashlib
import json
from pathlib import Path
import re
import subprocess

from tools.project import ROOT
CONFIGS = {"replay2PC": 4, "replayAsync": 4, "replayOne": 4,
           "replayFallback": 1, "replayOneFallback": 1, "replayAsyncThreeKeys": 4}


def decode(x):
    if isinstance(x, list):
        return [decode(v) for v in x]
    if not isinstance(x, dict):
        return x
    if "#bigint" in x:
        return int(x["#bigint"])
    for tag in ("#set", "#tup"):
        if tag in x:
            return decode(x[tag])
    if "#map" in x:
        return {str(decode(k)): decode(v) for k, v in x["#map"]}
    return {k: decode(v) for k, v in x.items()}


def normalize(path, module, limit, schedule=None):
    raw = json.loads(path.read_text())
    states = raw["states"]
    assert raw["#meta"]["status"] == ("passed" if schedule is not None else "ok")
    if schedule is not None:
        assert len(states) == len(schedule) + 1, "Directed trace lost an action boundary"
    key = next(v for v in raw["vars"] if v.endswith("::s"))
    initial = decode(states[0][key])
    initial_modes = initial["mode"]
    keys = sorted(int(k) for k in initial["locks"])
    body = re.search(r"(?ms)^module " + module + r" \{(.*?)^}", (ROOT / "cases/replay.qnt").read_text())
    primary = re.search(r"PRIMARY\s*=\s*Map\(1\s*->\s*(\d+)\)", body[1])
    assert primary, "Replay requires one declared primary for transaction 1"
    result = {"name": module + "/" + path.stem, "limit": limit, "keys": keys, "primary": int(primary[1]),
              "source_sha256": hashlib.sha256((ROOT / "models/txn.qnt").read_bytes()).hexdigest(),
              "itf_sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
              "itf_file": "artifacts/itf/" + path.name, "removed_stutters": 0, "steps": [],
              "origin": "directed" if schedule is not None else "sampled", "schedule": schedule}
    features = set()
    previous = None
    retried = set()
    for i, state in enumerate(states):
        s = decode(state[key])
        if schedule is None:
            action = state["mbt::actionTaken"].split("::")[-1]
            picks = decode(state["mbt::nondetPicks"])
        else:
            call = "init()" if i == 0 else schedule[i - 1]
            match = re.fullmatch(r"(\w+)\(([\d, ]*)\)", call)
            assert match, call
            action = match[1]
            params = [int(v.strip()) for v in match[2].split(",") if v.strip()]
            names = ("t", "n") if action in ("requestCommit", "rejectExpired") else ("t", "k", "n")
            picks = {name: {"tag": "Some", "value": value} for name, value in zip(names, params)}
        step = {"action": action, "state": {k: s[k] for k in ("locks", "writes", "rollback", "wire", "received", "mode")}}
        # Resolver reports are observer knowledge, not a projection of current
        # storage: retain the independently timed values from the ITF state.
        step["state"]["reports"] = sorted(s["reports"].values(), key=lambda r: (r["t"], r["k"]))
        step["state"]["observedPrimary"] = sorted(s["observedPrimary"].values(), key=lambda r: r["t"])
        for k in ("t", "k", "n"):
            pick = picks.get(k, {})
            step[k] = pick["value"] if pick.get("tag") == "Some" else 0
        step["request_async"] = action in ("prewrite", "retryPrewrite") and initial_modes.get(str(step["t"])) == "async"
        if i:
            features.add(module + ":" + action)
        if len(s["writes"]) == len(keys):
            features.add(module + ":complete")
        if len(s["rollback"]) == len(keys):
            features.add(module + ":abort-complete")
        if len(s["writes"]) == 1 and s["writes"][0][1] == 2:
            features.add(module + ":secondary-first")
        if action == "recoverAsync":
            kinds = {r["kind"] for r in s["reports"].values()} - {"none"}
            for kind in kinds:
                features.add(module + ":recover-" + kind)
            features.add(module + ":recover-combination-" + "-".join(sorted(kinds)))
        # Keep one duplicate per action/key/state to exercise idempotency. The
        # rest are literal model stutters; the original ITF remains available.
        token = (action, step["t"], step["k"])
        if s == previous:
            if token in retried:
                result["removed_stutters"] += 1
                continue
            retried.add(token)
        else:
            retried.clear()
        result["steps"].append(step)
        previous = s
    return result, features


def directed(module, rawdir):
    """Supply schedules, never expected states or a second protocol algorithm."""
    prepare = ["prewrite(1, 1)", "prewrite(1, 2)"]
    receive = ["receivePrewrite(1, 1)", "receivePrewrite(1, 2)"]
    finish = ["requestCommit(1, 2)", "commit(1, 1, 2)", "queryCommitted(1)", "resolve(1, 2, 2)", "commit(1, 2, 2)"]
    completion = {
        "replay2PC": prepare + receive + finish,
        "replayAsync": prepare + receive + ["decideAsync(1)", "commit(1, 1, 2)", "commit(1, 2, 2)"],
        "replayOne": ["onePC(1)"],
        "replayFallback": prepare + receive + ["fallback(1)"] + finish,
        "replayOneFallback": ["onePC(1)"] + receive + finish,
    }
    if module == "replayAsyncThreeKeys":
        prepare += ["prewrite(1, 3)"]
        receive += ["receivePrewrite(1, 3)"]
        completion[module] = prepare + receive + ["decideAsync(1)"] + [f"commit(1, {k}, 2)" for k in (1, 2, 3)]
    schedules = {"completionTest": completion[module], "abortTest": ["abortPrimary(1)"]}
    if module == "replayAsync":
        schedules.update({
            "lockedRecoveryTest": prepare + ["checkSecondary(1, 2)", "recoverAsync(1)", "commit(1, 1, 2)", "commit(1, 2, 2)"],
            "committedRecoveryTest": prepare + receive + ["decideAsync(1)", "commit(1, 2, 2)", "checkSecondary(1, 2)", "recoverAsync(1)", "commit(1, 1, 2)"],
            "abortedRecoveryTest": ["prewrite(1, 1)", "checkSecondary(1, 2)", "recoverAsync(1)", "rollback(1, 2)"],
        })
    if module == "replayAsyncThreeKeys":
        schedules.update({
            "lockedRecoveryTest": prepare + ["checkSecondary(1, 2)", "checkSecondary(1, 3)", "recoverAsync(1)"] + [f"commit(1, {k}, 2)" for k in (1, 2, 3)],
            "committedAndLockedRecoveryTest": prepare + receive + ["decideAsync(1)", "commit(1, 2, 2)", "checkSecondary(1, 2)", "checkSecondary(1, 3)", "recoverAsync(1)", "commit(1, 1, 2)", "commit(1, 3, 2)"],
            "abortedAndLockedRecoveryTest": ["prewrite(1, 1)", "prewrite(1, 3)", "checkSecondary(1, 2)", "checkSecondary(1, 3)", "recoverAsync(1)", "rollback(1, 2)", "rollback(1, 3)"],
        })
    seed_module = module + "Seeds"
    source = rawdir / (module + "_seeds.qnt")
    # Quint imports are not re-exported. Copy this instance's declarations,
    # including its exact bounds, and keep importing the original txn module.
    body = re.search(r"(?ms)^module " + module + r" \{(.*?)^}", (ROOT / "cases/replay.qnt").read_text())
    assert body, module
    lines = [f'module {seed_module} {{', body[1].replace('from "../models/txn"', 'from "../../models/txn"')]
    for name, actions in schedules.items():
        lines.append("  run " + name + " = init.expect(safety)" + "".join(".then(" + a + ").expect(safety)" for a in actions))
    source.write_text("\n".join(lines + ["}"]) + "\n")
    args = [str(ROOT / "node_modules/.bin/quint"), "test", str(source), "--main=" + seed_module,
            "--backend=typescript", "--max-samples=1", "--seed=1",
            "--out-itf=" + str(rawdir / (module + "_seed_{test}.json"))]
    run = subprocess.run(args, cwd=ROOT, capture_output=True, text=True, timeout=60)
    (ROOT / "artifacts" / (module + "-directed.log")).write_text(run.stdout + run.stderr)
    if run.returncode:
        raise RuntimeError(module + ": directed model trace failed")
    return {module + "_seed_" + name + ".json": actions for name, actions in schedules.items()}


def generate():
    out = ROOT / "artifacts/traces"
    out.mkdir(parents=True, exist_ok=True)
    # Invalidate previous traces; incomplete generation must not replay stale inputs.
    for path in [*out.glob("*.json"), *out.glob("*.md")]:
        path.unlink()
    rawdir = ROOT / "artifacts/itf"
    rawdir.mkdir(exist_ok=True)
    required = set()
    selected = []
    directed_count = 0
    for module, limit in CONFIGS.items():
        for old in rawdir.glob(module + "_*.json"):
            old.unlink()
        schedules = directed(module, rawdir)
        directed_count += len(schedules)
        args = [str(ROOT / "node_modules/.bin/quint"), "run", str(ROOT / "cases/replay.qnt"),
                "--main=" + module, "--backend=typescript", "--mbt", "--seed=20260905",
                "--max-samples=1000", "--n-traces=1000", "--max-steps=40", "--invariant=safety",
                "--verbosity=0", "--out-itf=" + str(rawdir / (module + "_{seq}.json"))]
        p = subprocess.run(args, cwd=ROOT, capture_output=True, text=True, timeout=120)
        (ROOT / "artifacts" / (module + "-generation.log")).write_text(p.stdout + p.stderr)
        if p.returncode:
            raise RuntimeError(module + ": generation failed")
        pool = [normalize(p, module, limit, schedules.get(p.name)) for p in sorted(rawdir.glob(module + "_*.json"))]
        all_features = set().union(*(f for _, f in pool))
        must = {module + ":complete", module + ":abortPrimary"}
        if module == "replayAsync":
            must |= {module + ":recoverAsync", module + ":checkSecondary", module + ":secondary-first",
                     module + ":recover-locked", module + ":recover-committed", module + ":recover-aborted"}
        if module == "replayAsyncThreeKeys":
            must |= {module + ":recover-combination-locked", module + ":recover-combination-committed-locked",
                     module + ":recover-combination-aborted-locked"}
        if not must <= all_features:
            raise RuntimeError("Generation missed required witnesses: " + str(must - all_features))
        required |= must
        uncovered = set(all_features)
        while uncovered:
            tr, features = max(pool, key=lambda tf: (len(tf[1] & uncovered), -len(tf[0]["steps"])))
            selected.append(tr)
            uncovered -= features
            pool.remove((tr, features))
        keep = {Path(t["itf_file"]).name for t in selected}
        for path in rawdir.glob(module + "_*.json"):
            if path.name not in keep:
                path.unlink()
    for i, trace in enumerate(selected):
        (out / f"{i:03d}.json").write_text(json.dumps(trace, sort_keys=True, separators=(",", ":")) + "\n")
        lines = ["# " + trace["name"], "", "Generated by Quint (" + trace["origin"] + "); repeated stutters removed: " + str(trace["removed_stutters"]), "",
                 "| Step | Action | Locks (key: owner/min) | Committed (txn, key, ts) | Rollback | Received replies | Resolver observations |",
                 "| ---: | --- | --- | --- | --- | --- | --- |"]
        for n, st in enumerate(trace["steps"]):
            locks = "; ".join(f"{k}: {v['owner']}/{v['min']}" for k, v in st["state"]["locks"].items())
            replies = [(r['kind'], r['t'], r['k'], r['ts']) for r in st['state']['received']]
            reports = [(r['kind'], r['t'], r['k'], r['ts']) for r in st['state']['observedPrimary'] + st['state']['reports'] if r['kind'] != 'none']
            lines.append(f"| {n} | {st['action']} [t={st['t']}, k={st['k']}, n={st['n']}] | {locks} | {st['state']['writes']} | {st['state']['rollback']} | {replies} | {reports} |")
        (out / f"{i:03d}.md").write_text("\n".join(lines) + "\n")
    manifest = {"traces": len(selected), "steps": sum(len(t["steps"]) - 1 for t in selected),
                "required_witnesses": sorted(required), "seed": 20260905,
                "samples_per_instance": 1000, "max_steps": 40,
                "directed_schedules": directed_count}
    (ROOT / "artifacts/trace-coverage.json").write_text(json.dumps(manifest, indent=2) + "\n")
    return manifest


if __name__ == "__main__":
    print(json.dumps(generate(), indent=2))
