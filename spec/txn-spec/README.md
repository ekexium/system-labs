# TiKV transaction model checking

Explore transaction protocols with finite, readable models, find counterexamples, and validate design changes. The target is **snapshot isolation, transaction atomicity, MVCC, and the default client-go timestamp-order guarantees**. Write skew is allowed; strict serializability is not claimed.

## Where to start

Read [the model and its properties](docs/model.md), then [the core protocol](models/txn.qnt). For a concrete execution, start with a `run ...Test` in the [2PC, async commit, and 1PC scenarios](cases/protocol.qnt).

```text
models/      Protocol, fault, snapshot, and local storage-contract rules
cases/       Finite bindings, directed scenarios, queries, and replay instances
config/      TLC settings, rule mutations, and implementation source mappings
tools/       Checking, state exploration, trace generation, and source maintenance
tests/       Python regression tests for verification tools
driver/      Real TiKV/client-go adapters and native tests in one Go package
docs/        Model explanations, evidence boundaries, history, and ablation results
artifacts/   Generated reports and raw evidence, not source specifications
```

| Question | Entry point |
| --- | --- |
| Commit, fallback, recovery, and locks | [models/txn.qnt](models/txn.qnt) |
| Loss, reordering, duplicates, and crash/restart | [models/faults.qnt](models/faults.qnt), [scenarios](cases/faults.qnt) |
| Old/new snapshots, own writes, and CommitOK/unknown | [models/snapshots.qnt](models/snapshots.qnt), [scenarios](cases/snapshots.qnt) |
| In-memory lock handoff, epochs, primary changes, and pipelining | [models/contracts.qnt](models/contracts.qnt) |
| Late prewrite and terminal-state repair | [Local contract](models/prewrite_contract.qnt), [product instances](cases/prewrite_recovery.qnt), [operation checks](cases/prewrite_operations.qnt) |
| DoConstraintCheck, incorrect rejection, and conditional progress | [Response and liveness explanation](docs/progress.md), [model](models/constraints.qnt) |
| Batch cleanup of a determined transaction and caller progress | [Batch recovery explanation](docs/batch-resolution.md), [model](models/batch_resolution.qnt) |
| Client results, Unknown and storage agreement | [Result contract](docs/client-results.md), [observer checks](cases/client_results.qnt) |
| Check-only operations, failure results, and async recovery | [Scope and evidence](docs/check-not-exists.md), [finite cases](cases/check_not_exists.qnt) |
| Which complexity can be removed | [Ablation analysis](docs/ablation.md) |

## Running the checks

Linux amd64, Node.js 20+, Java 17+, and Python 3.12+. The checker uses Quint 0.32.0, Apalache 0.56.1, and TLC. Regular TLC instances use one worker and a 2 GiB heap each.

```sh
npm ci
npm run check -- --jobs=2        # Includes real TiKV/client-go execution
npm run check:models -- --jobs=2 # Model and tool checks only
npm run explore -- pendingSecondary
npm run explore -- snapshotAsync --file cases/snapshots.qnt --target='not(safety)'
```

The [generated report](artifacts/report.md) records input hashes, bounds, state counts, timing, counterexamples, and raw logs. `WITNESS` means reachable in the model. `UNREACHABLE_IN_INSTANCE` means that the specified finite instance was exhausted. Errors and timeouts do not establish a property.

The candidate terminal-state repair is implemented in the spec; native TiKV is unchanged. A complete full-gate run can return **IMPLEMENTATION_VIOLATION / exit 2** for the recorded native counterexample, with the candidate model result reported separately. Do not relabel it as an implementation PASS. See [verification and runtime settings](docs/verification.md) and [historical issues](docs/history.md).

Pinned source mappings are in [config/sources.json](config/sources.json). Persistent local evidence and investigation state are maintained under [/data/projects/model-checking](/data/projects/model-checking/TRACKING.md), with separate snapshots for previous inputs and failures.

Project evaluation follows the frozen [rubric](/data/projects/model-checking/evaluation/RUBRIC.md). Update the [score history](/data/projects/model-checking/evaluation/SCORES.md) after each research round. Scores measure evidence maturity, not implementation correctness percentages.
