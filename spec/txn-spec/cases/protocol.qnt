// Explicit finite domains: no cutoff or unbounded proof is claimed.

// https://github.com/tikv/tikv/pull/9884
// The server persisted ordinary locks, but the initial fallback replies were
// lost. A duplicate async request must still return min_commit_ts=0.
// mutations.json restores the historical nonzero reply and must fail recoverable.
module historicalFallback {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)), MODE = Map(1 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 1, MAX_TS = 4).* from "../models/txn"
  run tikv9884LostFallbackRepliesTest = init.then(prewrite(1, 1)).then(prewrite(1, 2))
    .expect(not(allReplies(1)) and not(fallbackKnown(1)))
    .then(retryPrewrite(1, 1)).then(receivePrewrite(1, 1))
    .then(retryPrewrite(1, 2)).then(receivePrewrite(1, 2))
    .expect(allReplies(1) and fallbackKnown(1) and safety)
    .then(fallback(1))
    .then(requestCommit(1, 2)).then(commit(1, 1, 2)).then(queryCommitted(1))
    .then(resolve(1, 2, 2)).then(commit(1, 2, 2)).expect(safety)
  run noDecisionBeforeReplyTest = init.then(prewrite(1, 1)).then(prewrite(1, 2))
    .expect(not(allReplies(1)) and not(fallbackKnown(1))).then(decideAsync(1).fail())
}

module twoPC {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "2pc"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  run completeCommitTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(requestCommit(1, 2)).then(commit(1, 1, 2)).then(queryCommitted(1))
    .then(resolve(1, 2, 2)).then(commit(1, 2, 2))
    .expect(s.writes == Set((1, 1, 2), (1, 2, 2)) and safety)
  run timeoutWinsTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(requestCommit(1, 2)).then(abortPrimary(1)).then(rollback(1, 2))
    .expect(safety).then(commit(1, 1, 2).fail())
  run missingPrimaryFenceTest = init.then(abortPrimary(1))
    .expect(safety).then(prewrite(1, 1).fail())
  run delayedSecondaryTest = init.then(abortPrimary(1)).then(rollback(1, 2))
    .expect(safety).then(prewrite(1, 2).fail())
  run staleRepliesTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(abortPrimary(1)).then(requestCommit(1, 2))
    .expect(safety).then(commit(1, 1, 2).fail())
  run unknownCommitResultTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(requestCommit(1, 2)).then(commit(1, 1, 2))
    .expect(safety).then(requestCommit(1, 4).fail())
  run pushedMinTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(requestCommit(1, 2)).then(openSnapshot).then(pushMin(1))
    .then(announceRead(2)).then(read(2)).expect(safety)
    .then(commit(1, 1, 2).fail())
  run retryAfterPushTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(requestCommit(1, 2)).then(openSnapshot).then(pushMin(1))
    .then(rejectExpired(1, 2))
    .then(requestCommit(1, 4)).then(commit(1, 1, 4)).then(queryCommitted(1))
    .then(resolve(1, 2, 4)).then(commit(1, 2, 4))
    .then(announceRead(1)).then(read(1)).expect(safety and s.reads.contains((1, 0)))
  run readAfterRecoveryTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(requestCommit(1, 2)).then(commit(1, 1, 2)).then(openSnapshot)
    .then(queryCommitted(1)).then(resolve(1, 2, 2)).then(commit(1, 2, 2))
    .then(announceRead(1)).then(announceRead(2)).then(read(1)).then(read(2))
    .expect(safety and s.reads == Set((1, 1), (2, 1)))
}

module asyncCommit {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  run secondaryFirstTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(decideAsync(1)).then(commit(1, 2, 2)).then(checkSecondary(1, 2))
    .then(recoverAsync(1)).then(commit(1, 1, 2)).expect(safety and committed(1, 1))
  run lostClientTest = init.then(prewrite(1, 1)).then(prewrite(1, 2))
    .then(checkSecondary(1, 2)).then(recoverAsync(1)).then(commit(1, 1, 2))
    .then(commit(1, 2, 2)).expect(safety and s.writes.size() == 2)
  run missingSecondaryTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(checkSecondary(1, 2))
    .then(recoverAsync(1)).expect(safety).then(prewrite(1, 2).fail())
  run unequalMinTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(openSnapshot)
    .then(announceRead(2)).then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(decideAsync(1))
    .then(commit(1, 1, 4)).then(commit(1, 2, 4)).then(read(2))
    .expect(safety and s.reads.contains((2, 0)))
  run protectAsyncPrimaryTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(decideAsync(1)).expect(safety).then(abortPrimary(1).fail())
}

module asyncFallback {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 2, MAX_TS = 4).* from "../models/txn"
  run mixedFlagsCommitTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(openSnapshot)
    .then(announceRead(2)).then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(fallback(1))
    .then(requestCommit(1, 4)).then(commit(1, 1, 4)).then(queryCommitted(1))
    .then(resolve(1, 2, 4)).then(commit(1, 2, 4)).expect(safety)
  run delayedAsyncRequestAfterFallbackTest = init.then(openSnapshot).then(announceRead(2))
    .then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(fallback(1)).then(prewrite(1, 1)).then(receivePrewrite(1, 1))
    .expect(s.locks.get(1).async and not(s.locks.get(2).async) and safety)
    .then(requestCommit(1, 4)).then(commit(1, 1, 4)).then(queryCommitted(1))
    .then(resolve(1, 2, 4)).then(commit(1, 2, 4)).expect(safety)
  run resolverFallbackTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(openSnapshot)
    .then(announceRead(2)).then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(checkSecondary(1, 2))
    .then(abortPrimary(1)).then(rollback(1, 2)).expect(safety)
  run forcedSyncMinTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(openSnapshot)
    .then(announceRead(2)).then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(checkSecondary(1, 2))
    .then(pushMin(1)).then(announceRead(1)).then(read(1))
    .expect(safety and s.locks.get(1).async and s.locks.get(1).min == 4)
}

module onePC {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "one"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  run atomicBatchTest = init.then(onePC(1)).expect(safety and s.writes.size() == 2)
  run onePCReadBarrierTest = init.then(openSnapshot).then(announceRead(1))
    .then(onePC(1)).then(read(1)).expect(safety and s.reads.contains((1, 0)))
}

module oneFallback {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "one"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 1, MAX_TS = 4).* from "../models/txn"
  run serverFallbackTest = init.then(onePC(1)).then(receivePrewrite(1, 1)).then(receivePrewrite(1, 2)).expect(s.mode.get(1) == "2pc")
    .then(requestCommit(1, 2)).then(commit(1, 1, 2)).then(queryCommitted(1))
    .then(resolve(1, 2, 2)).then(commit(1, 2, 2)).expect(safety)
}

module splitOnePC {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "one"), PESS = Set(),
    SAME_REGION = false, READ_TS = 3, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  run regionSplitFallbackTest = init.then(splitFallback(1)).then(prewrite(1, 1)).then(receivePrewrite(1, 1))
    .then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(decideAsync(1)).then(commit(1, 1, 2))
    .then(commit(1, 2, 2)).expect(safety)
}

module pessimistic {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "2pc"), PESS = Set(1),
    SAME_REGION = true, READ_TS = 3, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  run lockConversionTest = init.then(acquire(1, 1, 1)).then(acquire(1, 2, 1))
    .then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(requestCommit(1, 2))
    .then(commit(1, 1, 2)).then(queryCommitted(1)).then(resolve(1, 2, 2))
    .then(commit(1, 2, 2)).expect(safety)
}

module pessAsync {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "async"), PESS = Set(1),
    SAME_REGION = true, READ_TS = 3, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  run pessimisticAsyncTest = init.then(acquire(1, 1, 1)).then(acquire(1, 2, 2))
    .then(prewrite(1, 1)).then(receivePrewrite(1, 1)).then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(decideAsync(1))
    .then(commit(1, 2, 3)).then(commit(1, 1, 3)).expect(safety)
}

module pessOnePC {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "one"), PESS = Set(1),
    SAME_REGION = true, READ_TS = 3, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  run pessimisticOnePCTest = init.then(acquire(1, 1, 1)).then(acquire(1, 2, 2))
    .then(onePC(1)).expect(safety and s.writes == Set((1, 1, 3), (1, 2, 3)))
}

module conflict2PC {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 2), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1, 2 -> 2),
    MUTATIONS = Map(1 -> Set(1, 2), 2 -> Set(1, 2)),
    MODE = Map(1 -> "2pc", 2 -> "2pc"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
}

module mixedAsync {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 2), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1, 2 -> 2),
    MUTATIONS = Map(1 -> Set(1, 2), 2 -> Set(1, 2)),
    MODE = Map(1 -> "2pc", 2 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  run cleanupOtherOwnerTest = init.then(abortPrimary(1)).then(prewrite(2, 1)).then(receivePrewrite(2, 1))
    .then(prewrite(2, 2)).then(receivePrewrite(2, 2)).then(decideAsync(2)).then(commit(2, 2, 3))
    .then(rollback(1, 1)).expect(safety and own(2, 1))
}

module mixedOne {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 2), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1, 2 -> 2),
    MUTATIONS = Map(1 -> Set(1, 2), 2 -> Set(1, 2)),
    MODE = Map(1 -> "2pc", 2 -> "one"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
}

module asyncPair {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 2), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1, 2 -> 2),
    MUTATIONS = Map(1 -> Set(1, 2), 2 -> Set(1, 2)),
    MODE = Map(1 -> "async", 2 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
}

module asyncOne {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 2), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1, 2 -> 2),
    MUTATIONS = Map(1 -> Set(1, 2), 2 -> Set(1, 2)),
    MODE = Map(1 -> "async", 2 -> "one"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
}

module onePair {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 2), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1, 2 -> 2),
    MUTATIONS = Map(1 -> Set(1, 2), 2 -> Set(1, 2)),
    MODE = Map(1 -> "one", 2 -> "one"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
}

module pessConflict {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 2), KEYS = Set(1, 2),
    PRIMARY = Map(1 -> 1, 2 -> 2), MUTATIONS = Map(1 -> Set(1, 2), 2 -> Set(1, 2)),
    MODE = Map(1 -> "2pc", 2 -> "async"), PESS = Set(2),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
}

// Two secondaries are the smallest domain that checks report aggregation.
// Sources: client-go lock_resolver.go addKeys/checkSecondaries and TiKV
// check_secondary_locks.rs check_status_from_lock/check_determined_txn_status.
module asyncThreeKeys {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2, 3), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2, 3)), MODE = Map(1 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 0, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  run missingThenLockedTest = init.then(prewrite(1, 1)).then(prewrite(1, 3))
    .then(checkSecondary(1, 2)).then(checkSecondary(1, 3)).then(recoverAsync(1))
    .expect(s.decisions == Set() and s.rollback.contains((1, 1)) and safety)
    .then(rollback(1, 3)).expect(safety).then(prewrite(1, 2).fail())
  run lockedThenMissingTest = init.then(prewrite(1, 1)).then(prewrite(1, 2))
    .then(checkSecondary(1, 2)).then(checkSecondary(1, 3)).then(recoverAsync(1))
    .then(rollback(1, 2)).expect(s.decisions == Set() and safety)
  run committedAndLockedTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1))
    .then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(prewrite(1, 3)).then(receivePrewrite(1, 3))
    .then(decideAsync(1)).then(commit(1, 2, 2))
    .then(checkSecondary(1, 3)).then(checkSecondary(1, 2)).then(recoverAsync(1))
    .then(commit(1, 1, 2)).then(commit(1, 3, 2))
    .expect(s.writes == Set((1, 1, 2), (1, 2, 2), (1, 3, 2)) and safety)
  run incompleteReportsTest = init.then(prewrite(1, 1)).then(prewrite(1, 2)).then(prewrite(1, 3))
    .then(checkSecondary(1, 3)).expect(safety).then(recoverAsync(1).fail())
}

// A snapshot can raise one secondary's bound without raising the other.
module asyncThreeKeysSnapshot {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2, 3), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2, 3)), MODE = Map(1 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 4, MAX_TS = 4).* from "../models/txn"
  run allLockedUnequalBoundsTest = init.then(prewrite(1, 1)).then(prewrite(1, 3))
    .then(openSnapshot).then(announceRead(2)).then(prewrite(1, 2))
    .expect(s.locks.get(2).min == 4 and s.locks.get(3).min == 2)
    .then(checkSecondary(1, 2)).then(checkSecondary(1, 3)).then(recoverAsync(1))
    .then(commit(1, 1, 4)).then(commit(1, 2, 4)).then(commit(1, 3, 4)).then(read(2))
    .expect(s.decisions == Set((1, 4)) and s.reads == Set((2, 0)) and safety)
  run committedReportWithLowerBoundTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1))
    .then(prewrite(1, 3)).then(receivePrewrite(1, 3))
    .then(openSnapshot).then(announceRead(2)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(decideAsync(1)).then(commit(1, 2, 4))
    .then(checkSecondary(1, 2)).then(checkSecondary(1, 3)).then(recoverAsync(1))
    .then(commit(1, 1, 4)).then(commit(1, 3, 4))
    .expect(s.writes == Set((1, 1, 4), (1, 2, 4), (1, 3, 4)) and safety)
  run missingAndHighBoundTest = init.then(prewrite(1, 1))
    .then(openSnapshot).then(announceRead(3)).then(prewrite(1, 3))
    .then(checkSecondary(1, 3)).then(checkSecondary(1, 2)).then(recoverAsync(1))
    .then(rollback(1, 3)).then(read(3))
    .expect(s.decisions == Set() and s.reads == Set((3, 0)) and safety)
}

module asyncThreeKeysFallback {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2, 3), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2, 3)), MODE = Map(1 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 2, MAX_TS = 4).* from "../models/txn"
  run syncAndAsyncReportsTest = init.then(prewrite(1, 1)).then(prewrite(1, 3))
    .then(openSnapshot).then(announceRead(2)).then(prewrite(1, 2))
    .then(checkSecondary(1, 3)).then(checkSecondary(1, 2))
    .expect(s.reports.get((1, 2)).kind == "sync" and s.reports.get((1, 3)).kind == "locked")
    .then(abortPrimary(1)).then(rollback(1, 2)).then(rollback(1, 3))
    .expect(s.rollback == Set((1, 1), (1, 2), (1, 3)) and safety)
  run syncAndMissingReportsTest = init.then(prewrite(1, 1))
    .then(openSnapshot).then(announceRead(2)).then(prewrite(1, 2))
    .then(checkSecondary(1, 3)).then(checkSecondary(1, 2))
    .expect(s.reports.get((1, 2)).kind == "sync" and s.reports.get((1, 3)).kind == "aborted")
    .then(abortPrimary(1)).then(rollback(1, 2))
    .expect(s.rollback == Set((1, 1), (1, 2), (1, 3)) and safety)
  run syncReportBlocksAsyncTest = init.then(prewrite(1, 1)).then(prewrite(1, 3))
    .then(openSnapshot).then(announceRead(2)).then(prewrite(1, 2))
    .then(checkSecondary(1, 3)).then(checkSecondary(1, 2))
    .expect(safety).then(recoverAsync(1).fail())
  run mixedFlagsCommitTest = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1))
    .then(prewrite(1, 3)).then(receivePrewrite(1, 3))
    .then(openSnapshot).then(announceRead(2)).then(prewrite(1, 2)).then(receivePrewrite(1, 2))
    .then(fallback(1)).then(requestCommit(1, 4)).then(commit(1, 1, 4)).then(queryCommitted(1))
    .then(resolve(1, 2, 4)).then(resolve(1, 3, 4)).then(commit(1, 2, 4)).then(commit(1, 3, 4))
    .expect(s.writes == Set((1, 1, 4), (1, 2, 4), (1, 3, 4)) and safety)
}
