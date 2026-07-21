# Coverage Ledger

This ledger defines the semantic meaning of “complete” for the first released model. All entries are initially planned.

A feature is covered only when it has:

1. shared protocol-core transitions;
2. model-to-code mappings;
3. a reachability witness;
4. a deterministic scenario test;
5. at least one bounded Check Profile that explores it;
6. coverage for correctness-relevant fallback and error paths.

## Snapshot Reads

- [ ] Parameterized SI point, batch, forward-scan, and reverse-scan semantics.
- [ ] Lock conflict, bypass, committed-lock, and resolved-lock handling.
- [ ] Committed-version visibility at a fixed read timestamp.

## Optimistic Transactions

- [ ] Put, Delete, Lock, Insert, and CheckNotExists mutations.
- [ ] Primary selection and primary/secondary prewrite.
- [ ] Write-conflict detection.
- [ ] Assertions and deferred constraint checks.
- [ ] Prewrite cleanup and rollback protection.

## Pessimistic Transactions

- [ ] Pessimistic lock acquisition and rollback.
- [ ] `forUpdateTS` and prewrite pessimistic checks.
- [ ] Wait, timeout, wake-up, and deadlock outcomes.
- [ ] Returned-value, existence, and lock-only-if-exists behavior.
- [ ] Aggressive and fair locking when reachable in the pinned classic baseline.
- [ ] Shared locks when reachable in the pinned classic baseline.

## Commit Modes

- [ ] Normal 2PC with primary-first commit and background secondary commit.
- [ ] Primary commit undetermined results.
- [ ] Commit-ts-expired retry.
- [ ] 1PC eligibility, success, uncertainty, and fallback.
- [ ] Async-commit eligibility, min/max commit timestamp, success, fallback, and background commit.
- [ ] Async-commit recovery through primary and secondary status checks.

## Lifetime and Recovery

- [ ] Scaled TTL classes and the special `TTL = 0` protocol.
- [ ] Heartbeat and maximum transaction lifetime.
- [ ] `CheckTxnStatus` outcomes and min-commit-ts push.
- [ ] Ordinary, lite, pessimistic, and async lock resolution.
- [ ] Idempotent prewrite, commit, rollback, cleanup, and resolution.
- [ ] Pipelined and large-transaction behavior reachable in the pinned classic baseline.

## Transport and Partial Progress

- [ ] Fixed single-region and cross-region layouts.
- [ ] Independent per-region batches and partial progress.
- [ ] Unordered and lossy requests and responses.
- [ ] Automatic bounded request duplication.
- [ ] Duplicate responses accepted at most once per RPC attempt.
- [ ] Explicit client retries with new attempt identifiers.
- [ ] Coordinator crash and recovery by another reader or resolver.

## Initial Properties

- [ ] A transaction cannot be both committed and rolled back.
- [ ] All committed writes of one transaction use one commit timestamp.
- [ ] Reads never return uncommitted values.
- [ ] A Snapshot Read returns the newest committed version with `commitTS <= readTS`.
- [ ] Secondary resolution follows the transaction decision determined through the primary/recovery protocol.

## Explicit Exclusions

- Read Committed, stale reads, and follower-read routing.
- RawKV.
- TiDB SQL, schema, and binlog hooks.
- CSE transaction files.
- Raft proposal/commit/apply stages, leader changes, splits, and merges.
- CDC and GC implementation; the model assumes GC preserves versions reachable by active modeled transactions.
- Metrics, tracing, resource control, serialization, and numeric performance tuning.
- Mixed-version rolling upgrades.
- Multiple keyspace timestamp domains.

## Deferred Refinements

- Refined Raftstore lifecycle and topology.
- History-based Snapshot Isolation checking.
- Real-time commit visibility and liveness.
- Multiple keyspace timestamp domains.
- Trace replay or conformance checks against client-go and TiKV binaries.
