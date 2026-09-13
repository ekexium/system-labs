# Historical issues and exploration cases

Historical regressions change source-backed behavior rules and check both versions against the same properties; this does not mean historical Rust/Go binaries were executed. See `artifacts/report.md` for complete results.

## Included in the full check

| Source / issue | Executable location | Expected result |
| --- | --- | --- |
| [TiKV #9884](https://github.com/tikv/tikv/pull/9884): a retry returns nonzero min_commit_ts after fallback | `cases/protocol.qnt::historicalFallback`; `config/mutations.json::tikv_9884_retry_reply` | The fixed model passes; restoring the old reply rule violates `recoverable`; `driver/boundaries.go` separately checks that duplicate async requests to real TiKV still return zero |
| [TiKV #14311](https://github.com/tikv/tikv/issues/14311): lost lock, conflict, new epoch, and old prewrite | `models/contracts.qnt::pessimisticEpoch.tikv14311LostConflictReplyTest`; `config/mutations.json::expected_for_update` | An old expected_for_update_ts must not convert a new lock; restoring the old rule violates local safety |
| Different transactions share commit_ts | `cases/queries.qnt::sameCommitTs` | A legal witness for disjoint write sets and async commit; safety is also checked in the same instance |
| PK committed, SK still locked with no write for that transaction | `cases/queries.qnt::pendingSecondary` | A legal intermediate state in ordinary 2PC; find a witness and check safety in the same instance |

### Why the original model missed #9884

The original model treated sent replies as client knowledge. Once the server had sent min_commit_ts=0, the model assumed that the client knew to fall back, even if the reply was lost.

Now `wire` stores messages available for delivery, while `received` stores prewrite replies actually received by the client. Server prewrite/retry and `receivePrewrite` are separate actions; a resolver's fallback observation also does not become coordinator knowledge.

One counterexample under the old rule: the primary writes an ordinary lock → a retry incorrectly produces an async ACK → the client receives it → the primary is rolled back → the secondary writes an ordinary lock → a retry incorrectly produces an async ACK → the client receives it → the client incorrectly decides to async commit. With the fix, duplicate requests return zero according to the durable lock's async flag, preventing the incorrect decision.

This is a reply-semantics regression derived from the [#9884 patch](https://github.com/tikv/tikv/pull/9884/files); batch command internals and the full client thread schedule have not been reproduced step by step. The implementation check on the current release validates the fixed behavior. The counterexample is in `artifacts/mutant-tikv_9884_retry_reply.log`; the #14311 counterexample is in `artifacts/mutant-expected_for_update.log`.

## Current-rule counterexample related to #11187 (2026-09-11)

`prewrite_contract.qnt::prewriteCurrent` now explicitly represents committed keys, the volatile transaction status cache, crash/restart, max_ts synchronization, initial/retry requests, and per-key checking policy. The current rule can produce a counterexample in which a key already has commit_ts=2, but an initial SKIP prewrite after cache loss creates a new lockMin=3 lock. `prewriteCandidate` explicitly adds a local durable commit-record check. The repair was subsequently integrated into the shared `txn.prewriteOperation` and fault delivery, with paired composition checks using identical domains and properties. It remains a spec candidate; TiKV has not been changed.

Real RPC experiments observed the corresponding behavior on v8.5.8 and the pinned current TiKV commit `3c8e5f454ff54d2e4765be3e079ec9481b0eb690`: the committed record remained, a late initial SKIP request recreated a lock with a higher min_commit_ts, and a retry at the old commit_ts was rejected with CommitTsExpired. Cache hit, retry=true, and DO_CONSTRAINT_CHECK are controls that do not recreate the lock. Standard SI application histories and durability after CommitOK passed separately. This result is an idempotence/lock-recovery contract counterexample, not a direct demonstration that read values violate SI.

Why earlier experiments missed it: besides cache hits, an overly narrow MaxCommitTS can trigger CommitTsTooLarge and then the protective branch that queries the committed record. The experiment now uses client-go's 2-second safety window and records actual timestamps and effective retry flags before each request; an expired window cannot count as absence of the issue. The source basis is the cache/error handling in commands/prewrite.rs and request policy/upper-bound checks in actions/prewrite.rs.

Entry point: `driver/late_test.go`; result: `artifacts/late-after-restart.json`. The full gate returns IMPLEMENTATION_VIOLATION (exit 2) when it observes the actual counterexample. Native tests manually control RPC order; they do not reproduce the full client-go network schedule or the entire historical incident.

## Added verifier negative controls and timestamp boundaries

- Three keys / two secondaries: the current instance distinguishes complete aggregation from considering only one secondary; readable scenarios cover missing+locked, committed+locked, different lower bounds, and synchronous fallback.
- Incorrect replay replies: replacing a real locked-secondary reply with empty Locks/zero CommitTs was accepted by the old driver; the new driver must reject it during reply validation.
- Fresh TSO before default async/1PC commit: the old snapshot model allowed a later commit to retroactively change a snapshot that already existed before Commit invocation but had not yet been published. This is now modeled through getCommitTimestamp/request floor and constrained by the independent commitAfterSnapshots property. Ignoring the request floor produces a counterexample.
- commit_ts == a later transaction's start_ts: equality is allowed by the real MVCC > conflict check, with a distinguishing scenario in which the later transaction reads/updates that version.
- faults.qnt checks message delivery, crash/restart, durable outcomes, old incarnations, and max_ts recovery. These finite profiles and the snapshot layer are checked separately; no composition proof is claimed.

## Explicitly uncovered or only partially covered

| Source / issue | Required behavior still missing |
| --- | --- |
| [TiKV #11187](https://github.com/tikv/tikv/issues/11187) | The local post-commit contract and directed native RPC checks are included; the full transaction flow/client network schedule with general mixed per-key policies is not modeled |
| [TiKV #16620](https://github.com/tikv/tikv/issues/16620) | Protected/overlapping rollback, write CF slot contention, commit_ts == another transaction's start_ts, and transaction start order |
| [TiDB #59494](https://github.com/pingcap/tidb/issues/59494) | [Cache/merge lock-cleanup progress for committed transactions](batch-resolution.md) is integrated and validated on the pinned current native implementation; complete historical versions, rollback, and general Region/multiple-caller combinations remain uncovered |
| [TiKV #18091](https://github.com/tikv/tikv/issues/18091) | Old locks become visible again after SST/tombstone deletion |
| [TiKV #19891](https://github.com/tikv/tikv/issues/19891#issuecomment-5129839846) | Concurrent ingestion sequence-number publication and storage snapshot regression; the current storage consistency assumption excludes the root cause |
| Changes to rollback protected values during PiTR | Rollback representation, reclamation, and write-event history |
| resolved-ts / CDC / native-BR | The connection between transaction decisions, per-key apply, and the prefix known to consumers |
| Actor restart; eventual lock cleanup over infinite executions | Bounded RPC and crash-recovery for one optimistic transaction/logical store are implemented; multiple stores, combinations of in-memory pessimistic locks and full snapshots, and eventual cleanup under infinite fair executions remain unproved |

These entries are not counted as passing regressions. For a new issue, first state the target condition, version, and necessary distinctions, then add an executable scenario. Do not merely add a test name that cannot trigger, or declare a real fault unreachable based on current guards.

## Using queries

```sh
python3 -m tools.explore sameCommitTs
python3 -m tools.explore pendingSecondary
python3 -m tools.explore pendingSecondary --target='committed(1, 1) and prepared(1, 2)'
```

For your own question, define an instance in a Quint file and run `python3 -m tools.explore MODULE --file FILE --target='BOOLEAN_EXPRESSION'`. No core changes or manual negation are needed.

The output is `WITNESS`, `UNREACHABLE_IN_INSTANCE`, or `ERROR`. Reports preserve SHA-256 hashes of the file and its imports, statistics, raw output, and step-by-step state differences. Failure to find a state in a finite instance does not make it impossible in the implementation; finding a witness does not establish that it was the incident's actual execution path.

## Exploring a spec repair that prioritizes terminal records

For each delivered request, `prewriteOperation` looks up the exact durable terminal state for (t,k), then supplies state and reply to the transport as one shared result. A committed request returns the original C, or 0 for ordinary prewrite; a rolled-back request is rejected. An invalid lock belonging to the same transaction can be atomically removed, while other transactions' locks remain. Nonterminal initial prewrite retains the original conflict/fence rules.

Added operation-level cases check newer versions/foreign locks, modes/lower bounds, partial async commit, and repair from a contaminated initial state. `prewriteOwnershipInvariant` exhausts finite combinations of terminal types, request modes, and lower bounds. Incorrect repairs—deleting another transaction's lock, recomputing reply timestamps, retaining an invalid lock, or returning success after rollback—have independent mutation controls.

`prewriteFaultCurrent/Candidate` and `prewriteDeliveryCurrent/Candidate` use identical input domains and safety properties and retain actual old requests through commit, storage restart, and reads. The timeout for the broader `prewritePartialCandidate` is stored separately; a PASS from a local/narrower profile cannot substitute for its result.
