// Known-answer Round01: isolate the expired determined-cache helper rule, not
// every change in the historical client library. All comparisons keep one old
// async txn, three keys, one waiting caller, the same RPC faults and properties.
module batchCurrent {
  import batchResolution(RULE="current", ALLOW_MERGE=true, TERMINAL_KEY=2,
    HANDLER="normal").* from "../models/batch_resolution"
  run legalAsyncPrefixTest = preparedFromOrdinaryActions
    .expect(flow.oldAck == 2 and flow.issued and flow.expired and flow.cacheC == 0
      and secondaries.union(Set(primary)).forall(k => oldPrepared(k)) and safety)
  run partialRpcFailureKeepsCacheTest = partialCleanup.expect(partialWitness)
  run cachedMetadataClearsMergedBatchTest = partialCleanup.expect(partialWitness)
    .then(mergeRegions).then(stabilize).then(callerAttempt).then(getStatus)
    .expect(flow.queryKeys == Set() and flow.cleanupPlan == Set(1, 2, 3))
    .then(sendBatch(batch(Set(primary), 1))).then(dispatchWith(false)).then(receiveBatch)
    .expect(flow.storedSecondaries == Set() and flow.cachedSecondaries == secondaries)
    .then(sendBatch(batch(secondaries, 1))).then(dispatchWith(false)).then(receiveBatch)
    .then(finishCleanup).then(callerAttempt).expect(callerAcquired and callerLockSound and safety)
  run queryRegionErrorKeepsOriginalKeysTest = preparedFromOrdinaryActions
    .then(callerAttempt).then(getStatus).then(sendBatch(batch(Set(2), 0)))
    .then(mergeRegions).then(dispatchWith(false)).expect(flow.replyKind == "region_error")
    .then(receiveBatch).expect(flow.todo == Set(batch(Set(2), 1), batch(Set(3), 0))
      and flow.queryKeys == secondaries and flow.cleanupPlan == Set() and safety)
  run cleanupRegionErrorKeepsOriginalKeysTest = partialCleanup.then(callerAttempt).then(getStatus)
    .then(sendBatch(batch(Set(3), 0))).then(mergeRegions).then(dispatchWith(false))
    .expect(flow.replyKind == "region_error").then(receiveBatch)
    .expect(flow.todo == Set(batch(Set(1), 0), batch(Set(2), 0), batch(Set(3), 1))
      and flow.cleanupPlan == Set(1, 2, 3) and oldPrepared(target) and safety)
}

module batchRecheck {
  import batchResolution(RULE="recheck", ALLOW_MERGE=true, TERMINAL_KEY=2,
    HANDLER="normal").* from "../models/batch_resolution"
  run terminalBatchReplyDoesNotCleanLocksTest = partialCleanup.expect(partialWitness)
    .then(mergeRegions).then(stabilize).then(callerAttempt).then(getStatus)
    .then(sendBatch(batch(secondaries, 1))).then(dispatchWith(false))
    .expect(flow.request.keys == secondaries and flow.replyKind == "committed" and flow.replyC == 2
      and flow.replyLocks == Set() and oldPrepared(target) and safety)
    .then(receiveBatch).then(finishQuery)
    .expect(flow.queryKeys == secondaries and flow.returnedLocks == Set() and flow.cleanupPlan == Set(primary))
    .then(sendBatch(batch(Set(primary), 1))).then(dispatchWith(false)).then(receiveBatch)
    .then(finishCleanup).then(callerAttempt)
    .expect(flow.phase == "status" and flow.cacheC == 2 and oldPrepared(target) and not(callerAcquired) and safety)
  run repeatedRealWorkStillLeavesTargetTest = partialCleanup.then(mergeRegions).then(stabilize)
    .then(callerAttempt).then(getStatus).then(sendBatch(batch(secondaries, 1)))
    .then(dispatchWith(false)).then(receiveBatch).then(finishQuery)
    .then(sendBatch(batch(Set(primary), 1))).then(dispatchWith(false)).then(receiveBatch)
    .then(finishCleanup).then(callerAttempt)
    .then(getStatus).then(sendBatch(batch(secondaries, 1)))
    .then(dispatchWith(false)).then(receiveBatch).then(finishQuery)
    .then(sendBatch(batch(Set(primary), 1))).then(dispatchWith(false)).then(receiveBatch)
    .then(finishCleanup).then(callerAttempt)
    .expect(flow.phase == "status" and flow.storedSecondaries == Set() and flow.cachedSecondaries == secondaries
      and oldPrepared(target) and flow.cacheC == 2 and safety)
}

// Alternative design candidate: retain each queried key in the cleanup plan even
// when a terminal reply discards the returned-lock list. Not a deployed rule.
module batchRetainQueries {
  import batchResolution(RULE="retain_queries", ALLOW_MERGE=true, TERMINAL_KEY=2,
    HANDLER="normal").* from "../models/batch_resolution"
  run retainedQuerySetCleansTargetTest = partialCleanup.then(mergeRegions).then(stabilize)
    .then(callerAttempt).then(getStatus).then(sendBatch(batch(secondaries, 1)))
    .then(dispatchWith(false)).expect(flow.replyLocks == Set()).then(receiveBatch).then(finishQuery)
    .expect(flow.cleanupPlan == Set(1, 2, 3) and flow.returnedLocks == Set())
    .then(sendBatch(batch(Set(primary), 1))).then(dispatchWith(false)).then(receiveBatch)
    .then(sendBatch(batch(secondaries, 1))).then(dispatchWith(false)).then(receiveBatch)
    .then(finishCleanup).then(callerAttempt).expect(callerAcquired and safety)
}

// A grouping control, not a fix: with singleton secondary batches, the still-
// locked target is returned by its own RPC and is included in the cleanup plan.
module batchRecheckSeparate {
  import batchResolution(RULE="recheck", ALLOW_MERGE=false, TERMINAL_KEY=2,
    HANDLER="normal").* from "../models/batch_resolution"
  run singletonReplyIncludesLockedTargetTest = partialCleanup.then(stabilize)
    .then(callerAttempt).then(getStatus)
    .then(sendBatch(batch(Set(2), 0))).then(dispatchWith(false)).then(receiveBatch)
    .then(sendBatch(batch(Set(3), 0))).then(dispatchWith(false)).then(receiveBatch).then(finishQuery)
    .expect(flow.cleanupPlan == Set(primary, target) and flow.returnedLocks == Set(target))
    .then(sendBatch(batch(Set(primary), 0))).then(dispatchWith(false)).then(receiveBatch)
    .then(sendBatch(batch(Set(target), 0))).then(dispatchWith(false)).then(receiveBatch)
    .then(finishCleanup).then(callerAttempt).expect(callerAcquired and safety)
}

// Negative temporal control: actual cleanup dispatch returns an error without
// applying storage, even when the environment is stable. Fairness does not remove it.
module batchIgnoreCleanup {
  import batchResolution(RULE="current", ALLOW_MERGE=true, TERMINAL_KEY=2,
    HANDLER="ignore_cleanup").* from "../models/batch_resolution"
  run activeRequestsWithoutCleanupTest = preparedFromOrdinaryActions.then(stabilize)
    .then(callerAttempt).then(getStatus)
    .then(sendBatch(batch(Set(2), 0))).then(dispatchWith(false)).then(receiveBatch)
    .then(sendBatch(batch(Set(3), 0))).then(dispatchWith(false)).then(receiveBatch).then(finishQuery)
    .then(sendBatch(batch(Set(primary), 0))).then(dispatchWith(false)).then(receiveBatch)
    .expect(flow.lastError and flow.cacheC == 2 and not(callerAcquired) and oldPrepared(target) and safety)
}
