# Coverage Ledger

Status: implementation evidence complete for the first-release scope. Checked
entries are backed by the evidence matrix below; the release workflow reruns
the pinned gate rather than treating this ledger as proof by itself.

A feature is covered only when it has:

1. shared protocol-core transitions;
2. model-to-code mappings;
3. a reachability witness;
4. a deterministic scenario test;
5. at least one bounded Check Profile that explores it;
6. coverage for correctness-relevant fallback and error paths.

## Snapshot Reads

- [x] Parameterized SI point, batch, forward-scan, and reverse-scan semantics.
- [x] Lock conflict, bypass, committed-lock, and resolved-lock handling.
- [x] Committed-version visibility at a fixed read timestamp.

## Optimistic Transactions

- [x] Put, Delete, Lock, Insert, and CheckNotExists mutations.
- [x] Primary selection and primary/secondary prewrite.
- [x] Write-conflict detection.
- [x] Assertions and deferred constraint checks.
- [x] Prewrite cleanup and rollback protection.

## Pessimistic Transactions

- [x] Pessimistic lock acquisition and rollback.
- [x] `forUpdateTS` and prewrite pessimistic checks.
- [x] Wait, timeout, wake-up, and deadlock outcomes.
- [x] Returned-value, existence, and lock-only-if-exists behavior.
- [x] Aggressive and fair locking when reachable in the pinned classic baseline.
- [x] Shared locks when reachable in the pinned classic baseline.

## Commit Modes

- [x] Normal 2PC with primary-first commit and background secondary commit.
- [x] Primary commit undetermined results.
- [x] Commit-ts-expired retry.
- [x] 1PC eligibility, success, uncertainty, and fallback.
- [x] Async-commit eligibility, min/max commit timestamp, success, fallback, and background commit.
- [x] Async-commit recovery through primary and secondary status checks.

## Lifetime and Recovery

- [x] Scaled TTL classes and the special `TTL = 0` protocol.
- [x] Heartbeat and maximum transaction lifetime.
- [x] `CheckTxnStatus` outcomes and min-commit-ts push.
- [x] Ordinary, lite, pessimistic, and async lock resolution.
- [x] Idempotent prewrite, commit, rollback, cleanup, and resolution.
- [x] Pipelined and large-transaction behavior reachable in the pinned classic baseline.

## Transport and Partial Progress

- [x] Fixed single-region and cross-region layouts.
- [x] Independent per-region batches and partial progress.
- [x] Unordered and lossy requests and responses.
- [x] Automatic bounded request duplication.
- [x] Duplicate responses accepted at most once per RPC attempt.
- [x] Explicit client retries with new attempt identifiers.
- [x] Coordinator crash and recovery by another reader or resolver.

## Initial Properties

- [x] A transaction cannot be both committed and rolled back.
- [x] All committed writes of one transaction use one commit timestamp.
- [x] Reads never return uncommitted values.
- [x] A Snapshot Read returns the newest committed version with `commitTS <= readTS`.
- [x] Secondary resolution follows the transaction decision determined through the primary/recovery protocol.

## Evidence Matrix

The `simulate_profiles.py` registry treats every listed witness as mandatory:
the command fails when any witness count is zero. `verify_profiles.py` runs the
separate symbolic modules named in the last column with the pinned Apalache
archive.

| Coverage group | Shared semantics and properties | Deterministic scenarios | Required simulation witnesses | Apalache profiles |
| --- | --- | --- | --- | --- |
| Snapshot reads | `core.clientBeginRead`, `core.clientSendReadRegion`, `mvcc.executeSnapshotRead`, `properties.committedVersionReads` | `committedVersionVisibilityTest`, `snapshotReadLockHandlingTest`, `parameterizedReadShapesTest`, `readShapeKeySelectionTest`, `reverseScanCommittedVersionInvariantTest` | `checkRead`: all four shapes, lock conflict, resolved/committed lock, retry | `Read` |
| Optimistic writes | `coordinator.addMutation`, `mvcc.executePrewrite`, `mvcc.executeCommit`, `mvcc.executeCleanup` | `optimisticPrewriteCommitTest`, `deleteLockAndCheckNotExistsMutationTest`, `assertionAndConstraintTest`, `writeConflictAndRollbackProtectionTest`, `delayedPrewriteRollbackProtectionTest`, `pessimisticActionRetrySemanticsTest` | `checkGenerated`: every mutation and requested mode; `checkCommit`: every mutation reaches a committed decision; `checkSemanticRepairs`: storage-driven prewrite and intent detectors | `Generated`, `Prewrite`, `Commit` |
| Pessimistic transactions | `mvcc.executePessimisticLock`, `mvcc.executePessimisticRollback`, wait/deadlock transitions, `properties.pessimisticLockCompatibility` | `pessimisticLockReturnAndRollbackTest`, `pessimisticPrewriteConstraintTest`, `pessimisticDeadlockTest`, `pessimisticWaitTimeoutTest`, `fairLockWakeTest`, `sharedPessimisticLockLifecycleTest`, `aggressiveLockWithConflictRollbackTest` | `checkPessimistic`: acquire, wait, timeout, fair wake/retry, deadlock, returned value, only-if-exists, aggressive/shared, pessimistic prewrite | `Pessimistic` |
| Commit modes | mode selection and prewrite/commit response transitions; atomic decision and commit-timestamp properties | `normalTwoRegionCoordinatorTest`, `commitTsExpiredTest`, `onePhaseCommitCoordinatorTest`, `onePhaseCommitUncertaintyRecoveryTest`, `asyncCommitFallbackTest`, `asyncCommitBackgroundCommitTest` | `checkCommit`: normal/1PC/async success, uncertainty, fallbacks, commit-ts retry, primary-first and background Secondary completion | `Prewrite`, `Commit` |
| Lifetime and recovery | heartbeat, status, Secondary check, resolution, TTL/lifetime expiry; `properties.primaryRecoveryConsistency` and rollback protection | `heartbeatAndTxnStatusTest`, `ttlExpirationAndResolutionTest`, `pessimisticResolveVariantTest`, `resolvedTransactionIdentityPropertyTest`, `asyncRecoveryAggregatesSecondaryRegionsTest`, `recoveryScansConfiguredKeyspaceTest`, `resolveCompletionUsesResponseProgressTest`, `liteCommittedResolutionDoesNotBypassVisibleLockTest`, `largeTransactionLifetimeExpiryTest` | `checkRecovery`: all status and resolution variants plus retry; `checkLifetime`: successful heartbeat, real TTL extension, lifetime expiry; `checkSemanticRepairs`: configured scan and storage-driven resolution | `Status`, `Recovery`, `Lifetime` |
| Pipelined and large transactions | generation-aware flush, min-commit-ts broadcast, check-only commit, shared lifetime expiry | `pipelinedFlushGenerationTest`, `pipelinedGenerationValidationTest`, `pipelinedFlushCommitTest`, `pipelinedFlushFailureRollbackTest`, `pipelinedCheckOnlyCommitTest`, `largeTransactionLifetimeTest` | `checkPipelined`: successful/partial/cross-region/failed flush, broadcast, check-only and committed paths | `Pipelined`, `Lifetime` |
| Transport and partial progress | NetworkV0 delivery/loss/duplication, attempt acceptance, explicit retries, EngineV0 region batches | `regionBatchRejectsWithoutPartialEffectTest`, `normalTwoRegionCoordinatorTest`, `lostResponseRetryTest`, `duplicateAttemptDeduplicationTest`, `undeterminedPrimaryRecoveryTest` | `checkFaults`: retry, copied message, copied execution and crash; cross-region witnesses in commit/pipelined profiles | `Faults`, `Commit`, `Pipelined` |
| Initial safety properties | `safety.atomicFinalDecision`, `safety.commitTimestampsOrdered`, `properties.uniqueCommittedWrites`, `properties.committedVersionReads`, `properties.primaryRecoveryConsistency` | property-specific scenarios above, including `resolvedTransactionIdentityPropertyTest` and `reverseScanCommittedVersionInvariantTest` | Every applicable simulation profile checks its invariant conjunction | `Generated` plus the command-specific deep profiles |
| Source-audit fidelity guards | immutable accepted-mutation history; storage-driven status/decision guards; unique start timestamps; rollback/write/lock detector properties | `transactionStartTimestampsAreGloballyUniqueTest`, `ghostDecisionCannotShortCircuitPrewriteTest`, `ghostDecisionCannotCommitMissingLockTest`, `ghostDecisionCannotCommitResolveRequestTest`, `recreatedCommittedLockDetectorTest`, `committedWriteIntentDetectorTest`, `committedMutationCompletenessDetectorTest` | `checkSemanticRepairs`: all eight mandatory audit witnesses | Targeted command profiles exercise the shared transitions; detector conjunction is simulation-only |

Every action named above is linked to pinned production symbols or an explicit
model-control abstraction in [MODEL_CODE_MAPPING.md](./MODEL_CODE_MAPPING.md).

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
