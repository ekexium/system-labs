# Verification and evidence

[mutations.json](../config/mutations.json) removes specific protections and must produce a counterexample to the designated invariant. Known contract counterexamples in the current rule are reported separately; tool errors are distinguished from actual violations. A new property should have a negative control that falsifies it, rather than merely adding a name that is always true.

[traces.py](../tools/traces.py) generates ITF from the same model, retaining deterministic and sampled paths, then selecting traces with different protocol behaviors. The driver uses real TSO timestamps, compares each step's state with MVCC/ScanLock, and checks the identity, mode, participant set, and timestamps of actual primary/secondary replies individually. Negative controls with incorrect replies must be rejected.

Server replay still obtains coordination decisions from the model and cannot by itself establish correctness of all of client-go. Separately, `../driver/si_test.go` executes application histories using unmodified client-go: three commit modes, three keys (across Regions for 2PC/async), reading one's own writes, no dirty reads, old/new snapshots, an old snapshot whose reads have not been published, write conflicts, and durable-outcome checks by a new process after SIGKILL.

`../driver/late_test.go` compares cache hit / cache loss, initial / retry, and SKIP / CONSTRAINT using actual request bounds. It manually controls RPC order to check the storage protocol contract; it does not prove behavior under complete client network scheduling. Observed counterexamples must not be reported as implementation PASS. See [HISTORY.md](history.md) and the report for the relevant run for current concrete results.

## Interpreting results

| Result | Meaning |
| --- | --- |
| PASS / exit 0 | The full gate completed, with no violation observed in the implementation experiments it ran |
| MODEL_PASS / exit 0 | Only models and tools ran; no native implementation was executed |
| IMPLEMENTATION_VIOLATION / exit 2 | The gate completed and recorded a property/contract counterexample in the actual implementation |
| INCONCLUSIVE / exit 1 | The experimental window was invalid, so the intended conclusion cannot be drawn |
| FAIL / exit 1 | A check failed or did not finish; syntax errors/timeouts are not counterexamples |

PASS_IN_CHECKED_INSTANCES for the candidate spec is reported separately and cannot replace the native implementation result. The recorded initial SKIP/cache-loss issue still exists in unmodified TiKV.

Every registered safety instance still runs separately; the exact count is in the report for each run. Two groups of instances currently have identical bindings, but deduplicating them would save only about 11 seconds while requiring extra equivalence-checking logic. After the ablation round, we retained direct checks. Queries, scenarios, and replay also continue to run separately.

## Inputs and runtime environment

`tools/project.py` centrally discovers models, cases, config, tools, tests, driver, docs, and root configuration files. Hashes of all source files are compared before and after a run. New models enter the fingerprint; artifacts and Python caches are excluded from inputs. A model mutation copies the complete models/cases directories, then changes one reviewed anchor.

Each checker invocation has separate Java/Node temporary directories to prevent parallel JVMs from truncating one another's standard-module files during extraction. A tool regression checks this by concurrently extracting the actual JAR. The runner handles the loopback proxy and GOROOT in subprocesses. Temporary PD/TiKV instances use only loopback addresses and newly created data directories.

Native tests default to SHA-256-verified TiKV v8.5.8. A custom binary requires a full commit ID. runtime.json records its actual path, SHA-256, version, and build identity:

```sh
npm run check -- --jobs=2 \
  --tikv-binary /path/to/tikv-server \
  --tikv-commit FULL_40_CHARACTER_COMMIT
```

## Maintaining source mappings

```sh
npm run sources -- scan --repo tikv --head master
npm run sources -- scan --repo client-go --head master
```

`config/sources.json` contains pinned source commits, file hashes, symbols, and model obligations. scan distinguishes mapped from unmapped production changes; record-baseline requires a disposition for each item and invalidates old reports. Routine edits are made in the worktree, followed by the ordinary gate. The propose workflow that launched an external agent, copied the project, and started another gate has been removed. Source scanning is not a proof of Rust/Go correctness.

## Conditional progress

Temporal checks and negative controls for a single ordinary prewrite request are described in [progress.md](progress.md). `temporal_pass` and `temporal_counterexample` are explicitly distinct from finite-path runs, safety results, and tool errors. Passing the weak-storage or eventual-any-reply controls does not count as a complete candidate-model pass. This is not a liveness proof for entire TiKV transactions.

Conditional progress for batch async recovery is described separately in [batch-resolution.md](batch-resolution.md). The same storage safety properties can remain true throughout an infinite lock-cleanup loop, so the checks also require the caller to eventually acquire the lock and retain fairness and faulty-handler controls.

## Client result observer

The shared outcome summary is checked against the independent allowed-outcome intersection oracle in cases/client_results.qnt. The oracle deliberately supplies both valid and invalid observations: its own safety means that the summary and predicates classify them correctly, not that all supplied observations are legitimate client behavior. Protocol profiles separately generate outcome observations from coordinator/status evidence. Unknown is neutral, and failureAtomic remains part of clientStorageConsistent. See [scope](client-results.md).
