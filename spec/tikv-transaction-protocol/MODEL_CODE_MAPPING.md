# Model-to-Code Mapping

This document maps every correctness-relevant Quint protocol action to the
pinned client-go, TiKV, and kvproto sources in
[sources.lock.toml](./sources.lock.toml). Symbols and pinned commit URLs are
authoritative; line numbers are intentionally omitted because symbols survive
source movement better.

Status: complete for the first-release protocol surface. Model-control actions
with no production counterpart are identified explicitly below.

## Mapping Rules

- Map behavior to the narrowest production symbol that defines its semantics.
- Record both client and server symbols when behavior is a cross-boundary contract.
- Record deliberate abstractions and omitted branches next to the mapping.
- Update this document whenever `sources.lock.toml` changes.
- Do not infer semantic coverage merely from the presence of a proto field.

## Client Transaction Coordinator

Pinned source root: `https://github.com/tikv/client-go/tree/3d4b3eae46523d676a070e7728c31e7050a603df`

Source anchors:

- `txnkv/transaction/txn.go` — transaction options, lifecycle, pessimistic lock entry points, and rollback.
- `txnkv/transaction/2pc.go` — committer state, batching, mode eligibility, TTL management, and top-level execution.
- `txnkv/transaction/prewrite.go` — prewrite request construction, retry, lock handling, and fallback.
- `txnkv/transaction/commit.go` — primary/secondary commit and undetermined-result handling.
- `txnkv/transaction/cleanup.go` — failed-prewrite cleanup.
- `txnkv/transaction/pessimistic.go` — pessimistic lock and rollback behavior.
- `txnkv/transaction/pipelined_flush.go` — pipelined transaction behavior.

## Client Reads and Recovery

Source anchors:

- `txnkv/txnsnapshot/snapshot.go` — Snapshot Isolation point and batch read semantics.
- `txnkv/txnsnapshot/scan.go` — scan semantics shared by the parameterized read model.
- `txnkv/txnlock/lock_resolver.go` — status checks, ordinary resolution, async-commit recovery, and read-side lock handling.

## TiKV MVCC and Transaction Commands

Pinned source root: `https://github.com/tikv/tikv/tree/446ad02ccb3096eb9b6f7ed2d85c73db3b0ab803`

Source anchors:

- `src/storage/txn/actions/prewrite.rs` — optimistic and pessimistic prewrite semantics.
- `src/storage/txn/actions/commit.rs` — lock-to-write transition and commit idempotency.
- `src/storage/txn/actions/check_txn_status.rs` — primary status, TTL expiration, rollback, and min-commit-ts push.
- `src/storage/txn/actions/cleanup.rs` — rollback-record and cleanup behavior.
- `src/storage/txn/actions/acquire_pessimistic_lock.rs` — pessimistic lock conflict behavior.
- `src/storage/txn/commands/check_secondary_locks.rs` — async-commit recovery.
- `src/storage/txn/commands/resolve_lock.rs` and related lite/read-phase commands — transaction-wide lock resolution.
- `src/storage/txn/commands/txn_heart_beat.rs` — lock TTL extension.
- `components/txn_types/src/lock.rs` — lock fields and read-conflict rules.
- `components/txn_types/src/write.rs` — committed and rollback write records.

## Wire Contract

Pinned source root: `https://github.com/pingcap/kvproto/tree/b41e86365ce0e0fba482005c0dfa5e2ca967d74c`

- `proto/kvrpcpb.proto` — transactional request, response, mutation, lock, status, action, and error fields.
- `proto/tikvpb.proto` — TiKV transaction RPC service surface.

## Model Actions

### Clock and transport

Action: `core.advancePhysicalTime`
Client symbols: `oracle.ComposeTS`, `oracle.ExtractPhysical`, and
`Oracle.GetTimestamp`
TiKV symbols: `txn_types::TimeStamp::physical`
Wire messages: none
Abstraction: bounded physical and logical components replace the production bit
encoding; timestamp issuance does not itself advance physical time.
Checks: `foundationTests.timestampOrderingTest`,
`foundationTests.timestampIssuanceKeepsPhysicalTimeTest`, and
`foundationTests.ttlUsesPhysicalComponentTest`.

Action: `core.networkDeliverRequest`, `core.networkDeliverResponse`,
`core.networkLose`, `core.networkDuplicate`, and `core.clientCrash`
Client symbols: client-go region request send/retry paths
TiKV symbols: none
Wire messages: every modeled transaction RPC
Abstraction: unordered request and response envelopes replace gRPC/TCP. Loss is
explicit. Automatic bounded duplication is deliberately stronger than
production transport and is marked on each copied envelope.
Checks: `smoke` Check Profile; command-specific witnesses are listed with their
coordinator actions below.

### Snapshot reads

Action: `mvcc.executeSnapshotRead`
Client symbols: `txnsnapshot.KVSnapshot.Get`, batch-get paths in
`txnkv/txnsnapshot/snapshot.go`, and scanner paths in
`txnkv/txnsnapshot/scan.go`
TiKV symbols: `storage::mvcc::reader::SnapshotReader::get`,
`storage::mvcc::reader::MvccReader::get`, and
`txn_types::Lock::check_ts_conflict`
Wire messages: `GetRequest`, `BatchGetRequest`, and scan request lock metadata
Abstraction: point, batch, forward-scan, and reverse-scan requests share one
per-key committed-version selector. Ordering and pagination are omitted; lock
conflict and resolved-lock bypass remain explicit.
Checks: `mvccTests.committedVersionVisibilityTest`,
`mvccTests.snapshotReadLockHandlingTest`, and
`mvccTests.parameterizedReadShapesTest`.

### Prewrite and commit

Action: `mvcc.executePrewrite`
Client symbols: prewrite request construction and handling in
`txnkv/transaction/prewrite.go`
TiKV symbols: `storage::txn::actions::prewrite::prewrite` and
`prewrite_with_generation`
Wire messages: `PrewriteRequest`, `Mutation`, `Assertion`, and
`PrewriteRequestPessimisticAction`
Abstraction: one request batch is an atomic EngineV0 transition. Mutation,
assertion, constraint, rollback-protection, pessimistic-check, 1PC, async,
generation, min-commit-ts, and max-commit-ts outcomes are retained. CF layout,
old-value caching, and performance metadata are omitted.
Checks: `mvccTests.optimisticPrewriteCommitTest`,
`mvccTests.idempotentPrewriteAndCommitTest`,
`mvccTests.writeConflictAndRollbackProtectionTest`,
`mvccTests.assertionAndConstraintTest`,
`mvccTests.deleteLockAndCheckNotExistsMutationTest`,
`mvccTests.regionBatchRejectsWithoutPartialEffectTest`,
`mvccTests.onePhaseCommitTest`, and
`mvccTests.asyncPrewriteAndFallbackTest`.

Action: `mvcc.executeCommit`
Client symbols: primary and secondary commit paths in
`txnkv/transaction/commit.go`
TiKV symbols: `storage::txn::actions::commit::commit` and
`handle_lock_not_found`
Wire messages: `CommitRequest`
Abstraction: lock-to-write conversion, shared-lock member removal,
commit-ts-expired, missing-lock, stale pessimistic-lock removal, and duplicate
commit behavior are retained. Released-lock wake-up metadata is reduced to a
set of keys.
Checks: `mvccTests.optimisticPrewriteCommitTest`,
`mvccTests.idempotentPrewriteAndCommitTest`, and
`mvccTests.commitTsExpiredTest`.

Action: `mvcc.executeCleanup`
Client symbols: failed-prewrite cleanup in `txnkv/transaction/cleanup.go`
TiKV symbols: `storage::txn::actions::cleanup::cleanup` and
`storage::txn::actions::check_txn_status::{rollback_lock, rollback_shared_lock}`
Wire messages: `CleanupRequest` and rollback responses
Abstraction: TTL-gated and unconditional cleanup, durable rollback protection,
idempotency, shared-lock member removal, and already-committed rejection are
retained. Rollback-record collapsing and GC fences are excluded with GC.
Checks: `mvccTests.writeConflictAndRollbackProtectionTest` and
`mvccTests.ttlExpirationAndResolutionTest`.

### Pessimistic commands

Action: `mvcc.executePessimisticLock`
Client symbols: pessimistic lock request and response handling in
`txnkv/transaction/pessimistic.go`
TiKV symbols:
`storage::txn::actions::acquire_pessimistic_lock::acquire_pessimistic_lock`
Wire messages: `PessimisticLockRequest` and `PessimisticLockResponse`
Abstraction: exclusive/shared compatibility, `forUpdateTS`, returned value,
existence, lock-only-if-exists, lock-with-conflict, constraint, duplicate, and
wait outcomes are retained. Wake-up scheduling is modeled by coordinator
actions.
Checks: `mvccTests.pessimisticLockReturnAndRollbackTest`,
`mvccTests.sharedAndExclusivePessimisticLockTest`, and
`mvccTests.lockOnlyIfExistsAndDeferredConstraintTest`.

Action: `mvcc.executePessimisticRollback`
Client symbols: pessimistic rollback paths in
`txnkv/transaction/pessimistic.go`
TiKV symbols:
`storage::txn::commands::pessimistic_rollback::PessimisticRollback::process_write`
Wire messages: `PessimisticRollbackRequest`
Abstraction: matching pessimistic locks are removed without creating MVCC
rollback records; stale rollback requests are idempotent.
Checks: `mvccTests.pessimisticLockReturnAndRollbackTest`.

### Status, recovery, and lifetime

Action: `mvcc.executeCheckTxnStatus`
Client symbols: `LockResolver.getTxnStatus` and status-cache handling in
`txnkv/txnlock/lock_resolver.go`
TiKV symbols: `storage::txn::actions::check_txn_status::*` and
`storage::txn::commands::check_txn_status`
Wire messages: `CheckTxnStatusRequest`, `CheckTxnStatusResponse`, and `Action`
Abstraction: committed, rolled-back, live-lock, TTL-expired, missing-lock
rollback, pessimistic rollback, and min-commit-ts push outcomes are retained.
Checks: `mvccTests.heartbeatAndTxnStatusTest` and
`mvccTests.ttlExpirationAndResolutionTest`.

Action: `mvcc.executeCheckSecondaryLocks`
Client symbols: async recovery in `LockResolver.resolveAsyncCommitLock`
TiKV symbols: `storage::txn::commands::check_secondary_locks`
Wire messages: `CheckSecondaryLocksRequest` and
`CheckSecondaryLocksResponse`
Abstraction: secondary lock, commit, and missing/rollback evidence is reduced
to one aggregate status plus commit/min-commit timestamp.
Checks: async-recovery coordinator scenarios.

Action: `mvcc.executeResolveLock`
Client symbols: ordinary, lite, pessimistic, and async resolution paths in
`txnkv/txnlock/lock_resolver.go`
TiKV symbols: `storage::txn::commands::resolve_lock` and related lite/read-phase
commands
Wire messages: `ResolveLockRequest`
Abstraction: each region batch applies one known transaction decision
atomically while different regions make independent progress.
Checks: `mvccTests.ttlExpirationAndResolutionTest` and recovery witnesses.

Action: `mvcc.executeHeartbeat`
Client symbols: TTL manager heartbeat path in `txnkv/transaction/2pc.go`
TiKV symbols: `storage::txn::commands::txn_heart_beat`
Wire messages: `TxnHeartBeatRequest` and `TxnHeartBeatResponse`
Abstraction: heartbeat monotonically extends the primary TTL within the bounded
TTL domain.
Checks: `mvccTests.heartbeatAndTxnStatusTest`.

### Client transaction lifecycle and batching

Action: `core.userBeginTransaction`, `core.userAddMutation`, and
`core.userRequestCommit`
Client symbols: `transaction.NewTiKVTxn`, `KVTxn.Set`, `KVTxn.Delete`,
`KVTxn.Commit`, `newTwoPhaseCommitter`, `twoPhaseCommitter.initKeysAndMutations`,
`twoPhaseCommitter.primary`, and `twoPhaseCommitter.execute`
TiKV symbols: none
Wire messages: none until prewrite
Abstraction: each bounded transaction identifier represents one client
transaction. The model retains start-ts allocation, the first mutation as
Primary, mutation flags, commit-mode request, and terminal client result.
UnionStore, memory accounting, schema checks, binlog hooks, and callback
plumbing are excluded.
Checks: `coordinatorTests.normalTwoRegionCoordinatorTest`,
`coordinatorTests.asyncCommitFallbackTest`, and
`coordinatorTests.pessimisticDeadlockTest`.

Action: `core.clientSendPrewrite` and `core.clientHandlePrewrite`
Client symbols: `twoPhaseCommitter.groupMutations`,
`twoPhaseCommitter.doActionOnGroupMutations`,
`twoPhaseCommitter.prewriteMutations`,
`twoPhaseCommitter.buildPrewriteRequest`, and
`actionPrewrite.handleSingleBatch`
TiKV symbols: `storage::txn::actions::prewrite::*`
Wire messages: `PrewriteRequest` and `PrewriteResponse`
Abstraction: grouping is by a fixed key-to-region map. Region batches may run
and finish in any order; each batch remains atomic at EngineV0. Size-based
batch splitting and region relocation are replaced by explicit independent
region actions.
Checks: `coordinatorTests.normalTwoRegionCoordinatorTest`,
`coordinatorTests.lostResponseRetryTest`, and
`coordinatorTests.duplicateAttemptDeduplicationTest`.

### Client retries, fallbacks, and result uncertainty

Action: `core.clientHandleResponse`, `core.clientAcceptResponseResult`,
`core.clientRetryAttempt`, `core.clientRetryOperation`,
`core.clientAbandonAttempt`, and `core.clientIgnoreAcceptedResponse`
Client symbols: `prewrite1BatchReqHandler.sendReqAndCheck`,
`prewrite1BatchReqHandler.handleRegionErr`,
`prewrite1BatchReqHandler.resolveLocks`,
`prewrite1BatchReqHandler.handleSingleBatchSucceed`,
`prewrite1BatchReqHandler.drop`, and
`actionCommit.handleSingleBatch`
TiKV symbols: command-specific handlers listed above
Wire messages: all modeled transaction responses
Abstraction: transport retries receive fresh bounded attempt identifiers while
preserving the exact logical request. Semantic retries after lock resolution or
waiter wake-up preserve snapshot-read, pessimistic-lock, and prewrite request
parameters while incorporating newly resolved-lock state where applicable.
Only the first response accepted for an attempt can advance client state;
duplicate responses remain visible and are discarded by an explicit action.
Backoff durations and region-cache relocation are omitted. Lost primary-commit
and async/1PC-prewrite results mark the client outcome undetermined rather than
changing the transaction decision.
Checks: `coordinatorTests.lostResponseRetryTest`,
`coordinatorTests.duplicateAttemptDeduplicationTest`,
`coordinatorTests.asyncCommitSecondaryRecoveryTest`,
`coordinatorTests.fairLockWakeTest`,
`coordinatorTests.prewriteLockResolutionRetryTest`, and
`coordinatorTests.undeterminedPrimaryRecoveryTest`.

Action: `coordinator.selectedCommitMode`,
`coordinator.handlePrewriteResponse`, `core.clientHandleHeartbeat`, and
`core.clientSendHeartbeat`
Client symbols: `twoPhaseCommitter.checkAsyncCommit`,
`twoPhaseCommitter.checkOnePC`, `twoPhaseCommitter.checkOnePCFallBack`,
`twoPhaseCommitter.calculateMaxCommitTS`,
`prewrite1BatchReqHandler.handleSingleBatchSucceed`,
`ttlManager.run`, `keepAlive`, and `sendTxnHeartBeat`
TiKV symbols: prewrite and transaction-heartbeat commands listed above
Wire messages: `PrewriteRequest`, `PrewriteResponse`,
`TxnHeartBeatRequest`, and `TxnHeartBeatResponse`
Abstraction: 1PC and async eligibility, cross-region 1PC fallback,
max-commit-ts fallback, min-commit-ts, and monotonic TTL extension are retained.
Key-count and byte-size production thresholds become bounded feature flags and
the `large` marker.
Checks: `coordinatorTests.asyncCommitFallbackTest`,
`mvccTests.asyncPrewriteAndFallbackTest`,
`mvccTests.onePhaseCommitTest`, and
`mvccTests.heartbeatAndTxnStatusTest`.

### Client primary/secondary commit and cleanup

Action: `core.clientSendCommit`, `core.clientHandleCommit`, and
`coordinator.handleCommitResponse`
Client symbols: `actionCommit.handleSingleBatch`,
`twoPhaseCommitter.commitMutations`, `twoPhaseCommitter.commitTxn`,
`twoPhaseCommitter.doActionOnBatches`,
`twoPhaseCommitter.setUndeterminedErr`, and
`twoPhaseCommitter.getUndeterminedErr`
TiKV symbols: `storage::txn::actions::commit::*`
Wire messages: `CommitRequest` and `CommitResponse`
Abstraction: the Primary batch determines the transaction result and user
return; Secondary batches may continue independently. Commit-ts-expired
responses allocate a later timestamp within the retry bound. Unknown Primary
results remain retryable and undetermined. Background goroutine and backoff
implementation details are omitted.
Checks: `coordinatorTests.normalTwoRegionCoordinatorTest` and
`coordinatorTests.undeterminedPrimaryRecoveryTest`.

Action: `core.userRequestRollback`, `core.clientSendCleanup`,
`core.clientHandleCleanup`, and `core.clientFinishPessimisticRollback`
Client symbols: `KVTxn.Rollback`, `KVTxn.rollbackPessimisticLocks`,
`twoPhaseCommitter.cleanup`, `twoPhaseCommitter.cleanupMutations`,
`actionCleanup.handleSingleBatch`,
`twoPhaseCommitter.pessimisticRollbackMutations`, and
`actionPessimisticRollback.handleSingleBatch`
TiKV symbols: cleanup and pessimistic-rollback commands listed above
Wire messages: `BatchRollbackRequest` and `PessimisticRollbackRequest`
Abstraction: cleanup uses region batches and selects ordinary rollback after
prewrite or pessimistic rollback for locks that were never prewritten.
Read-only rollback is an immediate rolled-back decision.
Checks: `mvccTests.writeConflictAndRollbackProtectionTest`,
`mvccTests.pessimisticLockReturnAndRollbackTest`, and coordinator cleanup
transitions exercised by `coordinatorTests.pessimisticDeadlockTest`.

### Client reads, pessimistic waits, and recovery

Action: `core.clientBeginRead`, `core.clientSendReadRegion`,
`core.clientHandleSnapshotRead`, and `coordinator.handleReadResponse`
Client symbols: `KVTxn.Get`, `KVTxn.BatchGet`, `KVTxn.Iter`,
`KVTxn.IterReverse`, `KVSnapshot.Get`, and `LockResolver.ResolveLocksForRead`
TiKV symbols: snapshot-read symbols listed above
Wire messages: `GetRequest`, `BatchGetRequest`, scan requests, and lock errors
Abstraction: one action parameter selects point, batch, forward-scan, or
reverse-scan semantics. `ClientTxn.lastReadValues` retains every returned key
and value; the return-history event marks completion at the query key. Ordering
and pagination are excluded.
Checks: `mvccTests.snapshotReadLockHandlingTest` and
`mvccTests.parameterizedReadShapesTest`.

Action: `core.clientBeginPessimisticLock`,
`core.clientBeginPessimisticLockBatch`,
`core.clientSendPessimisticLockRegion`, `core.clientHandlePessimisticLock`,
`core.detectDeadlock`, `core.expireWait`, and `core.wakeLockWaiter`
Client symbols: `KVTxn.LockKeys`, `KVTxn.lockKeys`,
`calculateEffectiveWaitTime`,
`twoPhaseCommitter.pessimisticLockMutations`,
`actionPessimisticLock.handleSingleBatch`,
`actionPessimisticLock.handlePessimisticLockResponseNormalMode`, and
`actionPessimisticLock.handlePessimisticLockResponseForceLockMode`
TiKV symbols:
`storage::txn::actions::acquire_pessimistic_lock::acquire_pessimistic_lock`
and deadlock/wait-table handling below the transaction command
Wire messages: `PessimisticLockRequest`, lock wait, timeout, wake-up, and
deadlock errors
Abstraction: explicit wait-for records retain holder, waiter, key, deadline,
and fair queue order. The wait manager is reduced to pairwise deadlock
detection and bounded timeout/wake actions; scheduling policy and deadlock-key
hashing are omitted.
Checks: `coordinatorTests.pessimisticDeadlockTest` and
`mvccTests.sharedAndExclusivePessimisticLockTest`.

Action: `core.clientBeginRecovery`, `core.clientSendCheckTxnStatus`,
`core.clientSendCheckSecondaryLocks`, `core.clientSendResolveLock`,
`core.clientHandleCheckTxnStatus`, `core.clientHandleCheckSecondaryLocks`, and
`core.clientHandleResolveLock`
Client symbols: `LockResolver.resolveLocks`,
`LockResolver.getTxnStatus`, `LockResolver.getTxnStatusFromLock`,
`LockResolver.checkSecondaries`, `LockResolver.checkAllSecondaries`,
`LockResolver.resolveAsyncCommitLock`, `LockResolver.resolveAsyncResolveData`,
`LockResolver.resolveRegionLocks`, `LockResolver.resolveLock`, and
`LockResolver.resolvePessimisticLock`
TiKV symbols: status, secondary-check, and resolve-lock commands listed above
Wire messages: `CheckTxnStatusRequest`, `CheckSecondaryLocksRequest`, and
`ResolveLockRequest`
Abstraction: any active modeled client may recover a known transaction.
Primary status determines ordinary outcome; async recovery aggregates
secondary evidence; each resolve request applies the known decision to one
region. Status caching, concurrency pools, and GC-specific batch resolution
are omitted.
Checks: `coordinatorTests.undeterminedPrimaryRecoveryTest`,
`mvccTests.heartbeatAndTxnStatusTest`, and
`mvccTests.ttlExpirationAndResolutionTest`.

### Pipelined, large, and advanced classic modes

Action: `mvcc.executeFlush`
Client symbols: `twoPhaseCommitter.buildPipelinedFlushRequest`,
`actionPipelinedFlush.handleSingleBatch`, and
`twoPhaseCommitter.pipelinedFlushMutations`
TiKV symbols: `storage::txn::commands::flush::Flush::process_write`,
`Flush::flush`, and `storage::txn::actions::prewrite::prewrite_with_generation`
Wire messages: `FlushRequest` and `FlushResponse`
Abstraction: each flush batch installs ordinary prewrite locks tagged with a
positive generation. A later generation replaces the same transaction's lock;
a stale generation is acknowledged without replacing newer state. Region
relocation, request-source metadata, and old-value collection are omitted.
Checks: `mvccTests.pipelinedFlushGenerationTest`,
`coordinatorTests.pipelinedFlushCommitTest`, and
`coordinatorTests.pipelinedFlushFailureRollbackTest`.

Action: `core.userFlushPipelined`, `core.clientSendFlush`,
`core.clientHandleFlush`, `core.clientBroadcastPipelinedMinCommitTS`, and
`core.expireClientLifetime`
Client symbols: `KVTxn.InitPipelinedMemDB`,
`twoPhaseCommitter.pipelinedFlushMutations`,
`twoPhaseCommitter.commitFlushedMutations`,
`twoPhaseCommitter.resolveFlushedLocks`, `broadcastToAllStores`, and
`keepAlive`
TiKV symbols: `storage::txn::commands::flush`,
`storage::txn::commands::commit`, and
`storage::txn::commands::resolve_lock`
Wire messages: `FlushRequest`, `CommitRequest`, `ResolveLockRequest`, and
`TxnStatus`
Abstraction: dirty keys are flushed by generation, the Primary is established
before other first-generation batches, min-commit-ts broadcast monotonically
pushes extant locks, terminal commit commits the Primary before region-wise
resolution, and any terminal flush failure requires rollback. Key ranges,
store broadcasts, and background workers are represented as explicit bounded
actions.
Checks: `coordinatorTests.pipelinedFlushCommitTest`,
`coordinatorTests.pipelinedFlushFailureRollbackTest`, and
`coordinatorTests.largeTransactionLifetimeTest`.

Action: large-transaction branches of `coordinator.beginTransaction`,
`core.clientSendHeartbeat`, and `core.expireClientLifetime`
Client symbols: `txnLockTTL`, `ttlManager.run`, `keepAlive`,
`sendTxnHeartBeat`, and the maximum transaction lifetime checks in the
transaction coordinator
TiKV symbols: `storage::txn::commands::txn_heart_beat` and
`storage::txn::actions::check_txn_status`
Wire messages: `PrewriteRequest.lock_ttl`, `TxnHeartBeatRequest`, and
`CheckTxnStatusRequest`
Abstraction: production byte-size formulas and millisecond constants collapse
to ordinary and large bounded TTL classes. Heartbeats extend but never shorten
TTL; independent physical time triggers the bounded maximum-lifetime rollback.
Checks: `coordinatorTests.largeTransactionLifetimeTest`,
`mvccTests.heartbeatAndTxnStatusTest`, and
`foundationTests.ttlUsesPhysicalComponentTest`.

Action: aggressive, fair, and shared branches of
`core.clientBeginPessimisticLock`, `core.detectDeadlock`,
`core.expireWait`, and `core.wakeLockWaiter`
Client symbols: `KVTxn.StartAggressiveLocking`, `KVTxn.RetryAggressiveLocking`,
`KVTxn.CancelAggressiveLocking`, `KVTxn.DoneAggressiveLocking`,
`KVTxn.lockKeys`, `actionPessimisticLock.handlePessimisticLockResponseForceLockMode`,
and `actionPessimisticRollback.handleSingleBatch`
TiKV symbols:
`storage::txn::actions::acquire_pessimistic_lock::acquire_pessimistic_lock`
and shared-lock/pessimistic-rollback branches
Wire messages: `PessimisticLockRequest`, `PessimisticRollbackRequest`,
`PessimisticLockWakeUpMode`, shared-lock operations, and deadlock errors
Abstraction: aggressive locking may lock across a post-`forUpdateTS` committed
write while raising the effective `forUpdateTS`; fair locking retains FIFO
wake eligibility; shared locks retain multiple compatible holders and
per-holder rollback. Statement retry bookkeeping, lock hashes, and wait-manager
implementation details are omitted.
Checks: `mvccTests.aggressiveLockWithConflictRollbackTest`,
`mvccTests.sharedAndExclusivePessimisticLockTest`,
`coordinatorTests.pessimisticDeadlockTest`,
`coordinatorTests.sharedPessimisticLockLifecycleTest`, and
`coordinatorTests.fairLockWakeTest`.

### Source-audit guards and model-fidelity detectors

Action: deferred-constraint branches of `coordinator.addMutation`,
`core.clientBeginPessimisticLock`, and `mvcc.executePrewrite`
Client symbols: pessimistic-action construction in
`twoPhaseCommitter.buildPrewriteRequest` and pessimistic lock-key selection in
`KVTxn.lockKeys`
TiKV symbols: pessimistic-action and constraint branches in
`storage::txn::actions::prewrite::prewrite`
Wire messages: all three `PrewriteRequest.PessimisticAction` values
Abstraction: `SkipPessimisticCheck`, `DoPessimisticCheck`, and
`DoConstraintCheck` remain distinct. A deferred-constraint mutation does not
acquire a pessimistic lock; prewrite performs its write-conflict and data
constraint checks. Retry flags may suppress only the production-defined
`SkipPessimisticCheck` check, never `DoConstraintCheck`.
Checks: `mvccTests.delayedNonLockingPessimisticPrewriteRejectedAfterCommitTest`,
`mvccTests.pessimisticActionRetrySemanticsTest`, and
`coordinatorTests.delayedPrewriteRollbackProtectionTest`.

Action: storage-evidence branches of `mvcc.executePrewrite`,
`mvcc.executeCommit`, `mvcc.executeCleanup`,
`mvcc.executeCheckTxnStatus`, and `mvcc.executeResolveLock`
Client symbols: `LockResolver.getTxnStatusFromLock`,
`LockResolver.resolveLock`, and failed-prewrite cleanup and commit retry paths
TiKV symbols: `check_txn_status`, `cleanup`, `commit::handle_lock_not_found`,
prewrite rollback checks, and resolve-lock command processing
Wire messages: `PrewriteRequest`, `CommitRequest`, `BatchRollbackRequest`,
`CheckTxnStatusRequest`, and `ResolveLockRequest`
Abstraction: MVCC locks and write records are authoritative for server
outcomes. `ProtocolState.decisions` is an observational model cache and cannot
authorize a prewrite, missing-lock commit, status result, or resolution.
Protected rollback, collapsible rollback, and overlapped-rollback encodings
remain distinct; a stale forced pessimistic lock is removed before its MVCC
status is returned.
Checks: `mvccTests.protectedRollbackOverlapsCommittedWriteTest`,
`mvccTests.unprotectedRollbackCollapseTest`,
`mvccTests.asyncCommitPreservesMismatchingProtectedRollbackTest`,
`mvccTests.checkTxnStatusPrimaryMismatchTest`,
`mvccTests.staleForcedPessimisticLockUsesMvccStatusTest`,
`mvccTests.ghostDecisionCannotShortCircuitPrewriteTest`,
`mvccTests.ghostDecisionCannotCommitMissingLockTest`, and
`mvccTests.ghostDecisionCannotCommitResolveRequestTest`.

Action: `coordinator.recoveryScanKeys`,
`coordinator.resolveLockRequestFor`, and
`coordinator.handleResolveResponse`
Client symbols: `LockResolver.resolveLocks`,
`LockResolver.batchLiteResolveLocks`, `LockResolver.resolveRegionLocks`, and
`LockResolver.resolveAsyncCommitLock`
TiKV symbols: ordinary, lite, pessimistic, and async resolve-lock commands
Wire messages: `CheckSecondaryLocksRequest`, ordinary `ResolveLockRequest`,
and exact-key lite resolve requests
Abstraction: ordinary recovery scans every configured modeled key because an
observer's mutation cache is not authoritative. Async recovery uses the
primary's advertised secondary set. Response handling tracks regions that
actually completed resolution. A lite committed resolution is not cached as a
globally bypassable transaction when its commit timestamp is visible to the
reader and another lock may remain; rolled-back or post-snapshot committed
transactions may be bypassed from durable Primary evidence.
Checks: `coordinatorTests.recoveryScansConfiguredKeyspaceTest`,
`coordinatorTests.resolveCompletionUsesResponseProgressTest`,
`coordinatorTests.liteCommittedResolutionDoesNotBypassVisibleLockTest`, and
the `Recovery` Check Profile.

Property: `safety.atomicFinalDecision`,
`safety.commitTimestampsOrdered`,
`properties.committedWritesMatchIntent`,
`properties.committedDecisionCoversAcceptedMutations`,
`properties.storageWriteKeysUnique`,
`properties.rollbackEncodingConsistent`,
`properties.noRecreatedCommittedLock`, and
`properties.uniqueTransactionStartTimestamps`
Production symbols: no direct counterpart; these are independent detectors
over modeled client history and EngineV0 storage
Abstraction: accepted request history stores immutable mutation operations so
detectors do not consult later mutable client buffers. Storage-record
uniqueness, mutation completeness, rollback encoding, globally unique issued
start timestamps, and absence of recreated committed locks are checked
independently of normal protocol guards.
Checks: `foundationTests.transactionStartTimestampsAreGloballyUniqueTest`,
`mvccTests.recreatedCommittedLockDetectorTest`,
`mvccTests.committedWriteIntentDetectorTest`,
`mvccTests.committedMutationCompletenessDetectorTest`, and every mandatory
witness in the `SemanticRepairs` Check Profile.

### Typed server dispatch wrappers

Action: `core.serverExecuteResult`, `core.serverExecuteMessage`,
`core.serverExecuteSnapshotRead`, `core.serverExecutePrewrite`,
`core.serverExecuteFlush`, `core.serverExecuteCommit`,
`core.serverExecuteCleanup`, `core.serverExecutePessimisticLock`,
`core.serverExecutePessimisticRollback`, `core.serverExecuteCheckTxnStatus`,
`core.serverExecuteCheckSecondaryLocks`, `core.serverExecuteResolveLock`, and
`core.serverExecuteHeartbeat`
Client symbols: none
TiKV symbols: the command implementations mapped in the command-specific
sections above
Wire messages: the matching transactional request and response messages
Abstraction: these actions are typed dispatch and history-recording wrappers.
They add no command semantics beyond the mapped `mvcc.execute*` function and
EngineV0's atomic command boundary.
Checks: all deterministic `mvccTests` command scenarios; `Prewrite`, `Commit`,
`Read`, `Pessimistic`, `Status`, `Recovery`, `Pipelined`, and `Lifetime`
bounded profiles.

### Model control and workload dispatch

Action: `core.init`, `core.installTransactionWorkload`,
`core.executeNextWorkItem`, `core.foundationStep`, `core.protocolStep`, and
`core.step`
Client symbols: none; the delegated user and protocol actions are mapped in
their own sections
TiKV symbols: none
Wire messages: none beyond messages emitted by the delegated action
Abstraction: these are model-checking control actions. `core.init` constructs
the bounded empty system, workload actions choose an enabled user intent, and
the three step actions expose progressively larger nondeterministic transition
sets. They do not add protocol state changes outside the delegated action.
Checks: `foundationTests.initialStateTest`, all `workloadTests`, the `smoke`
simulation, and the `Generated` bounded profile.
