// Candidate per-key storage semantics. Protocol/fault profiles establish the
// reachable schedules; explicit dirty fixtures below check repair postconditions
// and do not claim safety held before the repair command.
module prewriteOperationCases {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1, 2), PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> Set(1, 2)), MODE = Map(1 -> "async"), PESS = Set(),
    SAME_REGION = true, READ_TS = 3, LIMIT = 4, MAX_TS = 5).* from "../models/txn"

  action preparedBoth = init.then(prewrite(1, 1)).then(receivePrewrite(1, 1))
    .then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(decideAsync(1))
  action committedBoth = preparedBoth.then(commit(1, 1, 2)).then(commit(1, 2, 2))
  action applyCurrent(k, retry, cached, policy, requestMin) =
    s' = prewriteOperationWithPolicy(1, k, true, requestMin, retry, cached, policy, false).nextState
  // This fixture is the output of committedBoth with a higher volatile read
  // bound. It does not synthesize a second transaction coordinator.
  action committedFixture = s' = { ...initialState,
    writes: Set((1, 1, 2), (1, 2, 2)), decisions: Set((1, 2)),
    maxRead: Map(1 -> 3, 2 -> 3) }
  action dirtyCommitFixture = s' = { ...initialState,
    writes: Set((1, 1, 2), (1, 2, 2)), decisions: Set((1, 2)),
    locks: Map(1 -> empty, 2 -> { owner: 1, phase: "prewrite", min: 4, fu: 0, async: true, secondaries: Set() }) }
  action dirtyRollbackFixture = s' = { ...initialState, rollback: Set((1, 2)),
    locks: Map(1 -> empty, 2 -> { owner: 1, phase: "prewrite", min: 4, fu: 0, async: true, secondaries: Set() }) }

  run freshRequestPersistsTest = init
    .expect(prewriteOperation(1, 1, true, 3).reply == ev("asyncAck", 1, 1, 3))
    .then(prewriteRequestWithMin(1, 1, true, 3))
    .expect(prepared(1, 1) and s.locks.get(1).min == 3 and safety)
  run committedAsyncUsesDurableTimestampTest = committedBoth
    .expect(prewriteOperation(1, 2, true, 5).reply == ev("asyncAck", 1, 2, 2))
    .then(prewriteRequestWithMin(1, 2, true, 5))
    .expect(s.locks.get(2) == empty and s.writes == Set((1, 1, 2), (1, 2, 2)) and safety)
  run committedOrdinaryReplyIsZeroTest = committedBoth
    .expect(prewriteOperation(1, 2, false, 5).reply == ev("syncAck", 1, 2, 0))
    .then(prewriteRequestWithMin(1, 2, false, 5))
    .expect(has("syncAck", 1, 2, 0) and s.locks.get(2) == empty and safety)
  run partialCommitKeepsPrimaryPreparedTest = preparedBoth.then(commit(1, 2, 2))
    .expect(prewriteOperation(1, 2, true, 5).reply == ev("asyncAck", 1, 2, 2))
    .then(prewriteRequestWithMin(1, 2, true, 5))
    .expect(prepared(1, 1) and s.locks.get(1).min == 2 and committed(1, 2) and safety)
    .then(commit(1, 1, 2)).expect(s.writes.size() == 2 and safety)
  run rollbackDeliveryIsRejectedTest = init.then(abortPrimary(1)).then(rollback(1, 2))
    .expect(prewriteOperation(1, 2, true, 5).reply == ev("rejected", 1, 2, 0))
    .then(prewriteRequestWithMin(1, 2, true, 5))
    .expect(s.rollback == Set((1, 1), (1, 2)) and not(prepared(1, 2)) and not(replied(1, 2)) and safety)
  run ownAsyncRetryKeepsPersistedMinimumTest = init.then(prewriteRequest(1, 2, true))
    .expect(prewriteOperation(1, 2, true, 5).reply == ev("asyncAck", 1, 2, 2))
    .then(prewriteRequestWithMin(1, 2, true, 5))
    .expect(s.locks.get(2).min == 2 and s.locks.get(2).async and safety)
  run ownOrdinaryLockForcesFallbackReplyTest = init.then(prewriteRequest(1, 2, false))
    .expect(prewriteOperation(1, 2, true, 5).reply == ev("syncAck", 1, 2, 0))
    .then(prewriteRequestWithMin(1, 2, true, 5))
    .expect(s.locks.get(2).min == 2 and not(s.locks.get(2).async) and safety)
  run ordinaryRetryDoesNotRewriteAsyncLockTest = init.then(prewriteRequest(1, 2, true))
    .expect(prewriteOperation(1, 2, false, 5).reply == ev("syncAck", 1, 2, 0))
    .then(prewriteRequestWithMin(1, 2, false, 5))
    .expect(s.locks.get(2).min == 2 and s.locks.get(2).async and safety)

  run currentColdInitialSkipResurrectsTest = committedFixture.expect(safety)
    .then(applyCurrent(2, false, false, "skip", 0))
    .expect(s.locks.get(2).owner == 1 and s.locks.get(2).min == 4 and not(locksRespectDecisions))
  run currentRetryDoesNotRepairBadLockTest = dirtyCommitFixture.expect(not(locksRespectDecisions))
    .expect(prewriteOperationWithPolicy(1, 2, true, 5, true, true, "constraint", false).reply == ev("asyncAck", 1, 2, 4))
    .then(applyCurrent(2, true, true, "constraint", 5))
    .expect(s.locks.get(2).min == 4 and not(locksRespectDecisions))
  run currentCheckedAndNarrowBoundControlsTest = committedFixture.expect(safety)
    .expect(prewriteOperationWithPolicy(1, 2, true, 0, true, false, "skip", false).reply == ev("asyncAck", 1, 2, 2))
    .expect(prewriteOperationWithPolicy(1, 2, true, 0, false, true, "skip", false).reply == ev("asyncAck", 1, 2, 2))
    .expect(prewriteOperationWithPolicy(1, 2, true, 0, false, false, "constraint", false).reply == ev("asyncAck", 1, 2, 2))
    .expect(prewriteOperationWithPolicy(1, 2, true, 5, false, false, "skip", false).reply == ev("asyncAck", 1, 2, 2))
  run candidateDoesNotDependOnCacheOrRetryTest = committedFixture
    .expect(tuples(Set(false, true), Set(false, true), Set("skip", "constraint")).forall(hints =>
      prewriteOperationWithPolicy(1, 2, true, 5, hints._1, hints._2, hints._3, true) ==
        prewriteOperation(1, 2, true, 5)))
  run repairExistingCommittedLockTest = dirtyCommitFixture.expect(not(locksRespectDecisions))
    .expect(prewriteOperation(1, 2, true, 5).reply == ev("asyncAck", 1, 2, 2))
    .then(prewriteRequestWithMin(1, 2, true, 5))
    .expect(s.locks.get(2) == empty and s.writes == Set((1, 1, 2), (1, 2, 2)) and safety)
  run repairExistingRollbackLockTest = dirtyRollbackFixture.expect(not(locksRespectDecisions))
    .expect(prewriteOperation(1, 2, true, 5).reply == ev("rejected", 1, 2, 0))
    .then(prewriteRequestWithMin(1, 2, true, 5))
    .expect(s.locks.get(2) == empty and s.rollback == Set((1, 2)) and s.writes == Set() and safety)
}

// Independent storage-context fixtures distinguish exact (start_ts,key) lookup
// from latest-version lookup, and own-lock cleanup from deleting a foreign lock.
module prewriteOwnershipCases {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 3), KEYS = Set(1, 2), PRIMARY = Map(1 -> 1, 3 -> 2),
    MUTATIONS = Map(1 -> Set(1, 2), 3 -> Set(2)), MODE = Map(1 -> "async", 3 -> "2pc"), PESS = Set(),
    SAME_REGION = true, READ_TS = 5, LIMIT = 5, MAX_TS = 6).* from "../models/txn"
  pure val foreign = { owner: 3, phase: "prewrite", min: 4, fu: 0, async: false, secondaries: Set() }
  action committedWithForeignLock = s' = { ...initialState,
    writes: Set((1, 1, 2), (1, 2, 2)), decisions: Set((1, 2)),
    locks: Map(1 -> empty, 2 -> foreign) }
  action committedWithNewerVersion = s' = { ...initialState,
    writes: Set((1, 1, 2), (1, 2, 2), (3, 2, 4)), decisions: Set((1, 2), (3, 4)) }
  action rolledBackWithForeignLock = s' = { ...initialState,
    rollback: Set((1, 2)), locks: Map(1 -> empty, 2 -> foreign) }
  action foreignLockOnly = s' = { ...initialState, locks: Map(1 -> empty, 2 -> foreign) }
  action foreignCommitOnly = s' = { ...initialState,
    writes: Set((3, 2, 4)), decisions: Set((3, 4)) }

  run committedLookupPreservesForeignLockTest = committedWithForeignLock.expect(safety)
    .expect(prewriteOperation(1, 2, true, 6).reply == ev("asyncAck", 1, 2, 2))
    .then(prewriteRequestWithMin(1, 2, true, 6))
    .expect(s.locks.get(2) == foreign and s.writes == Set((1, 1, 2), (1, 2, 2)) and safety)
  run lookupFindsOlderExactCommitTest = committedWithNewerVersion.expect(safety)
    .expect(prewriteOperation(1, 2, true, 6).reply == ev("asyncAck", 1, 2, 2))
    .then(prewriteRequestWithMin(1, 2, true, 6))
    .expect(s.writes == Set((1, 1, 2), (1, 2, 2), (3, 2, 4)) and s.locks.get(2) == empty and safety)
  run rollbackLookupPreservesForeignLockTest = rolledBackWithForeignLock.expect(safety)
    .expect(prewriteOperation(1, 2, true, 6).reply == ev("rejected", 1, 2, 0))
    .then(prewriteRequestWithMin(1, 2, true, 6))
    .expect(s.locks.get(2) == foreign and s.rollback == Set((1, 2)) and safety)
  run nonterminalForeignLockIsRejectedTest = foreignLockOnly.expect(safety)
    .expect(prewriteOperation(1, 2, true, 6).reply == ev("rejected", 1, 2, 0))
    .then(prewriteRequestWithMin(1, 2, true, 6))
    .expect(s.locks.get(2) == foreign and s.writes == Set() and safety)
  run comparatorDoesNotBypassOptimisticConflictTest = foreignCommitOnly.expect(safety)
    .expect(prewriteOperationWithPolicy(1, 2, true, 0, false, false, "skip", false).reply == ev("rejected", 1, 2, 0))
    .then(prewriteRequestWithMin(1, 2, true, 0))
    .expect(s.locks.get(2) == empty and s.writes == Set((3, 2, 4)) and safety)
}

// A finite operation-level frame law. These storage contexts are fixed inputs;
// repeated requests may vary mode and lower bound, but cannot alter terminal
// records or the foreign lock. This is distinct from whole-protocol reachability.
module prewriteOwnershipInvariant {
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 3), KEYS = Set(1, 2), PRIMARY = Map(1 -> 1, 3 -> 2),
    MUTATIONS = Map(1 -> Set(1, 2), 3 -> Set(2)), MODE = Map(1 -> "async", 3 -> "2pc"), PESS = Set(),
    SAME_REGION = true, READ_TS = 5, LIMIT = 5, MAX_TS = 6) as model from "../models/txn"
  pure val foreign = { owner: 3, phase: "prewrite", min: 4, fu: 0, async: false, secondaries: Set() }
  var wasCommitted: bool
  var lastReply: model::Evidence
  var lastAsync: bool
  action init = {
    nondet committedInput = Set(false, true).oneOf()
    all { model::s' = { ...model::initialState,
      writes: if (committedInput) Set((1, 1, 2), (1, 2, 2)) else Set(),
      decisions: if (committedInput) Set((1, 2)) else Set(),
      rollback: if (committedInput) Set() else Set((1, 2)),
      locks: Map(1 -> model::empty, 2 -> foreign) }, wasCommitted' = committedInput,
      lastReply' = model::ev("none", 1, 2, 0), lastAsync' = false }
  }
  action step = {
    nondet requestedAsync = Set(false, true).oneOf()
    nondet lowerBound = 0.to(6).oneOf()
    all { model::prewriteRequestWithMin(1, 2, requestedAsync, lowerBound), wasCommitted' = wasCommitted,
      lastReply' = model::prewriteOperation(1, 2, requestedAsync, lowerBound).reply,
      lastAsync' = requestedAsync }
  }
  val foreignLockPreserved = model::s.locks.get(2) == foreign
  val terminalRecordsPreserved = if (wasCommitted)
    model::s.writes == Set((1, 1, 2), (1, 2, 2)) and model::s.rollback == Set()
    else model::s.writes == Set() and model::s.rollback == Set((1, 2))
  val outcomeReplyCorrect = lastReply.kind == "none" or
    (if (wasCommitted) lastReply == model::ev(if (lastAsync) "asyncAck" else "syncAck", 1, 2,
       if (lastAsync) 2 else 0) else lastReply == model::ev("rejected", 1, 2, 0))
  val safety = foreignLockPreserved and terminalRecordsPreserved and outcomeReplyCorrect and model::safety
}
