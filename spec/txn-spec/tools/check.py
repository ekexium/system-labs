#!/usr/bin/env python3
"""The full gate. --models produces MODEL_PASS, never an implementation PASS."""
import argparse
import contextlib
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import shlex
import signal
import socket
import subprocess
import sys
import time

from tools import bootstrap

from tools.project import ROOT, fingerprints, model_files
OUT = ROOT / "artifacts"
# Preserve the full three-key fault product; allow more time rather than narrow its domain.
INSTANCE_TIMEOUTS = {"checkCandidateSecondary": 900}
QUINT = ROOT / "node_modules/.bin/quint"
INSTANCES = {
    "cases/protocol.qnt": ["twoPC", "asyncCommit", "asyncFallback", "onePC", "oneFallback", "splitOnePC",
                  "pessimistic", "pessAsync", "pessOnePC", "conflict2PC", "mixedAsync", "mixedOne",
                  "asyncPair", "asyncOne", "onePair", "pessConflict", "historicalFallback",
                  "asyncThreeKeys", "asyncThreeKeysSnapshot", "asyncThreeKeysFallback"],
    "models/contracts.qnt": ["readBarrier", "pessimisticEpoch", "primarySwitch", "pipeline"],
    "cases/replay.qnt": ["replay2PC", "replayAsync", "replayOne", "replayFallback", "replayOneFallback", "replayAsyncThreeKeys"],
    "cases/queries.qnt": ["sameCommitTs", "pendingSecondary"],
    "cases/faults.qnt": ["faultTransport", "faultStorage", "faultRecovery", "faultOnePC", "faultOneFallback"],
    "cases/snapshots.qnt": ["snapshot2PC", "snapshotAsync", "snapshotOnePC", "snapshotConflict", "snapshotTimestampEquality"],
    "models/prewrite_contract.qnt": ["prewriteCandidate", "prewriteCandidateRepair"],
    "cases/prewrite_operations.qnt": ["prewriteOwnershipInvariant"],
    "cases/prewrite_recovery.qnt": ["prewriteFaultCandidate", "prewriteDeliveryCandidate"],
    "cases/constraints.qnt": ["constraintCurrent"],
    "cases/client_results.qnt": ["clientResultCommitted", "clientResultRecoverable", "clientResultAborted",
                                  "clientResultConflictingWrite", "clientResultConflictingDecision"],
    "cases/check_not_exists.qnt": ["checkCandidate", "checkCandidateSecondary", "checkCandidateValid",
                                    "checkCurrentValid", "checkOnePC", "checkOnePCValid", "checkSplitOnePC"],
    "cases/batch_resolution.qnt": ["batchCurrent", "batchRetainQueries"],
}


def inputs():
    return fingerprints(ROOT)


def execute(name, cmd, cwd=OUT, timeout=300, env=None):
    print("Checking " + name + " ...", flush=True)
    started = time.monotonic()
    path = OUT / (name.replace("/", "-") + ".log")
    environment = (bootstrap.checker_env(env) if Path(cmd[0]).resolve() == QUINT.resolve()
                   else contextlib.nullcontext(bootstrap.process_env(env)))
    with environment as child_env, path.open("w") as out:
        out.write("$ " + shlex.join(map(str, cmd)) + "\n\n"); out.flush()
        with subprocess.Popen(cmd, cwd=cwd, stdout=out, stderr=subprocess.STDOUT,
                              start_new_session=True, env=child_env) as p:
            try:
                code = p.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                os.killpg(p.pid, signal.SIGKILL); p.wait()
                raise RuntimeError(name + ": timeout is not a pass")
    text = path.read_text()
    return code, text, {"name": name, "exit_code": code,
                        "seconds": round(time.monotonic() - started, 2), "log": str(path.relative_to(ROOT))}


def temporal_verdict(code, text, expect_failure=False):
    """A genuine infinite counterexample, not an invariant error or timeout."""
    if expect_failure:
        return code != 0 and all(marker in text for marker in (
            "[violation]", "Error: Temporal properties were violated.", "counter-example")) and bool(
                re.search(r"Back to state \d+|State \d+: Stuttering", text))
    return code == 0 and all(marker in text for marker in (
        "Checking temporal properties for the complete state space",
        "Finished checking temporal properties", "Model checking completed. No error has been found."))


def verify(name, file, module, invariant="safety", mutant=False, implementation_rule=False,
           temporal=None, temporal_failure=False, role="model"):
    if temporal_failure and not temporal:
        raise ValueError("A temporal counterexample needs a temporal property")
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0)); port = sock.getsockname()[1]
    argv = [str(QUINT), "verify", str(file), "--main=" + module,
        "--backend=tlc", "--apalache-version=0.56.1", f"--server-endpoint=localhost:{port}",
        "--tlc-config=" + str(ROOT / "config/tlc.json"), "--verbosity=3"]
    if invariant:
        argv.append("--invariant=" + invariant)
    if temporal:
        argv.append("--temporal=" + temporal)
    code, text, result = execute(name, argv, timeout=INSTANCE_TIMEOUTS.get(module, 300))
    if temporal:
        ok = temporal_verdict(code, text, temporal_failure)
        kind = "temporal_counterexample" if temporal_failure else "temporal_control_pass" if role == "control" else "temporal_pass"
        expected = "temporal counterexample" if temporal_failure else "completed temporal check"
    elif mutant or implementation_rule:
        ok = code != 0 and "[violation]" in text and bool(re.search(r"Error: Invariant \S+ is violated\.", text))
        kind = "implementation_rule_counterexample" if implementation_rule else "contract_counterexample" if role == "contract" else "mutation_detected"
        expected = "invariant counterexample"
    else:
        ok = code == 0 and "Model checking completed. No error has been found." in text
        kind = "control_pass" if role == "control" else "exhaustive_pass"
        expected = "exhausted state space"
    stats = re.findall(r"([\d,]+) states generated, ([\d,]+) distinct states found, ([\d,]+) states left on queue", text)
    if not ok or not stats:
        raise RuntimeError(name + ": expected " + expected + "; see " + result["log"])
    generated, distinct, remaining = (int(v.replace(",", "")) for v in stats[-1])
    if not (mutant or implementation_rule or temporal_failure) and remaining:
        raise RuntimeError(name + ": unfinished state space")
    result.update(result=kind, module=module, invariant=invariant, role=role,
                  generated=generated, distinct=distinct, remaining=remaining)
    if temporal:
        result.update(temporal=temporal, infinite_execution_check=True)
    if mutant or implementation_rule or temporal_failure:
        result["counterexample_actions"] = re.findall(r"State \d+: <([^>]+)>", text)
    print(f"  {name}: {kind} ({distinct:,} states)", flush=True)
    return result


def report(data):
    (OUT / "report.json").write_text(json.dumps(data, indent=2) + "\n")
    lines = ["# Verification report", "", "Status: **" + data["status"] + "**", "",
             "Run: " + data["started_at"], "", "| Check | Result | Distinct states | Seconds | Evidence |",
             "| --- | --- | ---: | ---: | --- |"]
    for r in data["checks"]:
        link = Path(r["log"]).name
        lines.append(f"| {r['name']} | {r['result']} | {r.get('distinct', '—')} | {r['seconds']} | [{link}]({link}) |")
    lines += ["", "TLC exhausts each explicitly finite instance. No unbounded cutoff, general transaction liveness,",
              "SQL-level verification, or machine-checked refinement/composition is claimed.",
              "Named temporal checks cover single-prewrite completion and one caller acquiring an async-locked key under explicit stability/fairness assumptions.",
              "The full gate additionally executes pinned TiKV and client-go; see [replay.json](replay.json)",
              "and [runtime.json](runtime.json). Directed and sampled executions are not exhaustive implementation checking.", ""]
    if data.get("candidate_model_status"):
        lines += ["Candidate model: **" + data["candidate_model_status"] + "**. This does not apply the candidate to the native binary.", ""]
    if "error" in data:
        lines += ["Error: " + data["error"], ""]
    if "trace_coverage" in data:
        lines += ["Trace coverage:", "", "```json", json.dumps(data["trace_coverage"], indent=2), "```", ""]
    for field in ("implementation_findings", "implementation_inconclusive"):
        if data.get(field):
            lines += [field + " (not an implementation PASS):", "", "```json",
                      json.dumps(data[field], indent=2), "```", ""]
    lines += ["Input SHA-256:", "", "```json", json.dumps(data["inputs"], indent=2), "```", ""]
    (OUT / "report.md").write_text("\n".join(lines))


def simple(name, argv, cwd=OUT, expected=None, env=None):
    code, text, r = execute(name, argv, cwd, env=env)
    if code or (expected and expected not in text):
        raise RuntimeError(name + ": failed or missing evidence; see " + r["log"])
    r["result"] = "pass"
    return r


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--models", action="store_true", help="model/maintenance checks only; result is MODEL_PASS")
    parser.add_argument("--jobs", type=int, default=1, choices=(1, 2), help="independent TLC processes; 2 GiB heap each")
    parser.add_argument("--tikv-binary", type=Path, help="optional locally built TiKV, requires --tikv-commit")
    parser.add_argument("--tikv-commit", help="exact 40-character commit of the optional binary")
    args = parser.parse_args()
    if bool(args.tikv_binary) != bool(args.tikv_commit):
        parser.error("--tikv-binary and --tikv-commit must be supplied together")
    OUT.mkdir(exist_ok=True)
    data = {"status": "RUNNING", "started_at": datetime.now(timezone.utc).isoformat(), "inputs": inputs(), "checks": [],
            "scope": {"isolation": "snapshot isolation", "faults": "RPC loss/reorder/duplicates and bounded crash/restart profiles",
                      "runtime": "custom binary" if args.tikv_binary else "pinned release"}}
    report(data)
    try:
        if not QUINT.exists():
            raise RuntimeError("Run npm ci first")
        version = subprocess.check_output([str(QUINT), "--version"], text=True).strip()
        if version != "0.32.0":
            raise RuntimeError("Expected Quint 0.32.0")
        json.loads((ROOT / "config/tlc.json").read_text())
        bootstrap.apalache()
        data["checks"].append(simple("tool-regressions", [sys.executable, "-m", "unittest", "discover", "-s", "tests", "-v"], ROOT, "OK"))
        scenarios = 0
        for source in INSTANCES:
            data["checks"].append(simple("typecheck-" + source, [str(QUINT), "typecheck", str(ROOT / source)]))
            text = (ROOT / source).read_text()
            for module, body in re.findall(r"(?ms)^module (\w+) \{(.*?)(?=^module |\Z)", text):
                count = len(re.findall(r"\brun \w+Test\b", body))
                if not count:
                    continue
                scenarios += count
                data["checks"].append(simple("scenario-" + module, [str(QUINT), "test", str(ROOT / source),
                    "--main=" + module, "--backend=typescript", "--max-samples=1", "--seed=1"], expected=f"{count} passing"))
        if scenarios < 38:
            raise RuntimeError("A required scenario disappeared; review the coverage change")
        data["scenario_count"] = scenarios
        jobs = [(m, ROOT / f, m, "safety", False) for f, ms in INSTANCES.items() for m in ms]
        mutations = json.loads((ROOT / "config/mutations.json").read_text())
        if len(mutations) < 20:
            raise RuntimeError("A mutation obligation disappeared")
        for m in mutations:
            directory = OUT / "mutants" / m["name"]
            directory.mkdir(parents=True, exist_ok=True)
            for source in model_files(ROOT):
                f = str(source.relative_to(ROOT))
                text = source.read_text()
                if f == m["file"]:
                    if text.count(m["before"]) != 1:
                        raise RuntimeError(m["name"] + ": mutation anchor needs semantic review")
                    text = text.replace(m["before"], m["after"], 1)
                (directory / f).parent.mkdir(parents=True, exist_ok=True)
                (directory / f).write_text(text)
            f = m.get("instance_file", {"models/txn.qnt": "cases/protocol.qnt", "models/faults.qnt": "cases/faults.qnt",
                                       "models/snapshots.qnt": "cases/snapshots.qnt"}.get(m["file"], "models/contracts.qnt"))
            jobs.append(("mutant-" + m["name"], directory / f, m["module"], m["invariant"], True))
        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            for r in pool.map(lambda j: verify(*j), jobs):
                data["checks"].append(r); report(data)
        for name, source, module in [
            ("current-prewrite-contract", "models/prewrite_contract.qnt", "prewriteCurrent"),
            ("current-prewrite-fault-product", "cases/prewrite_recovery.qnt", "prewriteFaultCurrent"),
            ("current-prewrite-delivery-product", "cases/prewrite_recovery.qnt", "prewriteDeliveryCurrent"),
        ]:
            data["checks"].append(verify(name, ROOT / source, module, implementation_rule=True))
            report(data)
        # Known-answer current-rule failures use the same finite scope as the
        # candidate. No-response validity and definite-failure consistency are
        # separate obligations; an arbitrary checker error is never accepted.
        for name, module, prop in (
            ("check-current-validity", "checkCurrent", "checkCommitValid"),
            ("check-current-result", "checkCurrent", "clientStorageConsistent"),
            ("check-current-unknown", "checkCurrentUnknown", "checkCommitValid"),
            ("check-current-secondary", "checkCurrentSecondary", "checkCommitValid"),
        ):
            data["checks"].append(verify(name, ROOT / "cases/check_not_exists.qnt", module, prop,
                                          implementation_rule=True))
            report(data)
        # Controls deliberately pass a weaker property while failing the actual
        # response/progress obligation. They are not positive model instances.
        contract = ROOT / "cases/constraints.qnt"
        for module in ("constraintAllStart", "constraintAllForUpdate", "constraintRejectAll"):
            data["checks"].append(verify("contract-" + module, contract, module,
                "responseCorrect", mutant=True, role="contract"))
        for module in ("constraintRejectAll", "constraintIgnore", "constraintRetryLoop"):
            data["checks"].append(verify("weak-storage-" + module, contract, module,
                "storageSafety", role="control"))
        for name, module, prop, failed, invariant, role in (
            ("progress-current", "constraintCurrent", "correctCompletion", False, "safety", "model"),
            ("progress-ignore", "constraintIgnore", "correctCompletion", True, "safety", "control"),
            ("progress-retry-loop", "constraintRetryLoop", "correctCompletion", True, "safety", "control"),
            ("progress-reject-all", "constraintRejectAll", "correctCompletion", True, "storageSafety", "control"),
            ("response-reject-all", "constraintRejectAll", "eventuallyResponse", False, "storageSafety", "control"),
            ("response-retry-loop", "constraintRetryLoop", "eventuallyResponse", False, "safety", "control"),
            ("progress-without-fairness", "constraintCurrent", "withoutFairness", True, "safety", "control"),
        ):
            data["checks"].append(verify(name, contract, module, invariant,
                temporal=prop, temporal_failure=failed, role=role))
            report(data)
        # Same-domain current/candidate/old branch comparison; a safety pass in
        # the old cleanup loop is a control, not successful transaction progress.
        batch = ROOT / "cases/batch_resolution.qnt"
        for module in ("batchRecheck", "batchRecheckSeparate", "batchIgnoreCleanup"):
            data["checks"].append(verify("batch-safety-" + module, batch, module, role="control"))
        for name, module, prop, failed, role in (
            ("batch-progress-current", "batchCurrent", "cleanupProgress", False, "model"),
            ("batch-progress-recheck", "batchRecheck", "cleanupProgress", True, "control"),
            ("batch-progress-retain-queries", "batchRetainQueries", "cleanupProgress", False, "model"),
            ("batch-progress-separate", "batchRecheckSeparate", "cleanupProgress", False, "control"),
            ("batch-progress-ignore", "batchIgnoreCleanup", "cleanupProgress", True, "control"),
            ("batch-progress-without-fairness", "batchCurrent", "withoutFairness", True, "control"),
        ):
            data["checks"].append(verify(name, batch, module,
                temporal=prop, temporal_failure=failed, role=role))
            report(data)
        for module in ("sameCommitTs", "pendingSecondary"):
            data["checks"].append(simple("query-" + module, [sys.executable, "-m", "tools.explore", module], ROOT, expected="WITNESS"))
        data["checks"].append(simple("query-finite-negative", [sys.executable, "-m", "tools.explore", "pendingSecondary", "--target=false"], ROOT, expected="UNREACHABLE_IN_INSTANCE"))
        if not args.models:
            from tools import traces
            started = time.monotonic()
            data["trace_coverage"] = traces.generate()
            data["checks"].append({"name": "trace-generation", "result": "pass", "seconds": round(time.monotonic() - started, 2), "log": "artifacts/trace-coverage.json"})
            go = bootstrap.go()
            data["checks"].append(simple("driver-unit-tests", [go, "test", "-count=1", "./..."], ROOT / "driver"))
            data["checks"].append(simple("driver-build", [go, "build", "-buildvcs=false", "-mod=readonly", "-o", str(OUT / "driver"), "."], ROOT / "driver"))
            data["checks"].append(simple("native-tests-build", [go, "test", "-c", "-o", str(OUT / "native-tests"), "."], ROOT / "driver"))
            with bootstrap.cluster(args.tikv_binary, args.tikv_commit) as runtime:
                pd = runtime["pd"]
                native_env = {"SI_PD": pd, "SI_OUT": str(OUT)}
                def native(name, test):
                    return simple(name, [str(OUT / "native-tests"), "-test.v", "-test.run=^" + test + "$",
                                         "-test.timeout=120s"], ROOT / "driver", "--- PASS: " + test, env=native_env)
                data["checks"].append(simple("implementation-replay", [str(OUT / "driver"), "--pd", pd,
                    "--traces", str(OUT / "traces"), "--out", str(OUT / "replay.json")], ROOT / "driver"))
                replay = json.loads((OUT / "replay.json").read_text())
                if replay["status"] != "PASS" or replay["trace_steps"] != data["trace_coverage"]["steps"]:
                    raise RuntimeError("Replay missing expected model steps")
                data["checks"].append(simple("restart-prepare", [str(OUT / "driver"), "--pd", pd,
                    "--phase", "restart-prepare", "--out", str(OUT / "restart-prepare.json")], ROOT / "driver"))
                data["checks"].append(native("native-constraint-responses", "TestNativeConstraintResponses"))
                data["checks"].append(native("native-constraint-terminal-responses", "TestNativeConstraintTerminalResponses"))
                data["checks"].append(native("native-batch-resolution", "TestNativeBatchResolutionAfterMerge"))
                batch_observation = json.loads((OUT / "batch-resolution.json").read_text())
                if not (batch_observation.get("status") == "PASS"
                        and batch_observation.get("caller_acquired_K3")
                        and batch_observation.get("competitor_acquired_after_release")
                        and batch_observation.get("cached_retry_query_primary") == 0
                        and batch_observation.get("cached_retry_check_secondaries") == 0):
                    raise RuntimeError("Missing complete cached batch-resolution caller evidence")
                data["checks"].append(native("native-check-not-exists", "TestNativeCheckNotExistsRecovery"))
                check_observation = json.loads((OUT / "check-not-exists.json").read_text())
                if check_observation.get("status") != "IMPLEMENTATION_VIOLATION" or len(check_observation.get("cases", [])) != 6:
                    raise RuntimeError("Missing complete CheckNotExists coordinator/recovery evidence")
                data["implementation_findings"] = [
                    {"property": "definite failure / check-only commit validity", "case": row["case"],
                     "evidence": "artifacts/check-not-exists.json", "result": "VIOLATION"}
                    for row in check_observation["cases"] if row.get("violation")]
                if len(data["implementation_findings"]) != 2:
                    raise RuntimeError("Missing empty/nonempty-secondary native counterexamples")
                data["checks"].append(native("native-si", "TestNativeSI"))
                data["checks"].append(native("native-si-restart-prepare", "TestNativeSIRestartPrepare"))
                runtime["crash_and_restart"]()
                data["checks"].append(simple("restart-recover", [str(OUT / "driver"), "--pd", pd,
                    "--phase", "restart-recover", "--out", str(OUT / "restart-recover.json")], ROOT / "driver"))
                data["checks"].append(native("native-si-restart-recover", "TestNativeSIRestartRecover"))
                data["checks"].append(native("native-late-prewrite-prepare", "TestNativeLateInitialPrepare"))
                runtime["crash_and_restart"]()
                data["checks"].append(native("native-late-prewrite-observe", "TestNativeLateInitialRecover"))
                observations = json.loads((OUT / "late-after-restart.json").read_text())
                if len(observations) != 3:
                    raise RuntimeError("Missing late-prewrite experiment or controls")
                data["implementation_inconclusive"] = [
                    {"case": row["prefix"], "reason": "initial-request window expired or request was retried",
                     "evidence": "artifacts/late-after-restart.json"}
                    for row in observations if not row["retry"] and row["policy"] == "SKIP_PESSIMISTIC_CHECK"
                    and not row.get("lock_conflicts_with_commit")
                    and (not row.get("request_window_open") or row.get("effective_retry"))]
                data["implementation_findings"].extend([
                    {"property": "post-commit request idempotency / compatible lock timestamp", "case": row["prefix"],
                     "evidence": "artifacts/late-after-restart.json", "result": "VIOLATION",
                     "commit_ts": row["commit_ts"], "lock_min_commit_ts": row["min_commit_ts"]}
                    for row in observations if row.get("lock_conflicts_with_commit") and row.get("repeat_commit_expired")])
            for name in ("tikv", "client-go"):
                commit = json.loads((ROOT / "config/sources.json").read_text())["repos"][name]["commit"]
                data["checks"].append(simple("source-baseline-" + name, [sys.executable, "-m", "tools.maintain", "scan",
                    "--repo", name, "--head", commit, "--out", str(OUT / ("source-" + name))], ROOT, "CLEAN"))
        if inputs() != data["inputs"]:
            raise RuntimeError("Source changed while checking; this evidence cannot describe one version")
        data["candidate_model_status"] = "PASS_IN_CHECKED_INSTANCES"
        data["checks_completed"] = True
        data["status"] = ("MODEL_PASS" if args.models else
                          "IMPLEMENTATION_VIOLATION" if data.get("implementation_findings") else
                          "INCONCLUSIVE" if data.get("implementation_inconclusive") else "PASS")
    except Exception as e:
        data.update(status="FAIL", error=str(e)); print(str(e), file=sys.stderr)
    finally:
        report(data)
    print(data["status"] + ": artifacts/report.md", flush=True)
    return 0 if data["status"] in ("PASS", "MODEL_PASS") else 2 if data["status"] == "IMPLEMENTATION_VIOLATION" else 1


if __name__ == "__main__":
    sys.exit(main())
