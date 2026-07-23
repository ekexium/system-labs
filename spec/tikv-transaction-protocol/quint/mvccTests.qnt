module mvccTests {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import constructors.* from "./constructors"
  import engine.* from "./engine"
  import mvcc.* from "./mvcc"
  import history.* from "./history"
  import smoke.smokeConfig from "./profiles/smoke"
  import properties.primaryRecoveryConsistency from "./properties"
  import properties.noRecreatedCommittedLock from "./properties"
  import properties.committedWritesMatchIntent from "./properties"
  import properties.committedDecisionCoversAcceptedMutations from "./properties"


  pure def ts(physical: int, logical: int): Timestamp = {
    physical: physical,
    logical: logical
  }

  pure def applyResult(state: ProtocolState, result: ServerResult): ProtocolState =
    state
      .with("lastTS", result.lastTS)
      .with("engine", result.engine)
      .with("decisions", result.decisions)
      .with("waits", result.waits)
      .with("resolutions", result.resolutions)

  pure def mutation(
    operation: MutationOp,
    value: MaybeValue,
    assertion: AssertionKind,
    constraint: ConstraintMode,
    pessimistic: bool
  ): MutationSpec = {
    operation: operation,
    value: value,
    assertion: assertion,
    constraint: constraint,
    pessimisticAction: if (pessimistic)
      DoPessimisticCheck
    else
      SkipPessimisticCheck,
    shared: false
  }

  pure def putMutation(value: int): MutationSpec =
    mutation(PutMutationOp, PresentValue(value), NoAssertion, NoConstraint, false)

  pure def requestFor(
    kind: RpcKind,
    txn: int,
    key: int,
    startTS: Timestamp
  ): RpcRequest =
    emptyRequest(smokeConfig)
      .with("kind", kind)
      .with("txn", txn)
      .with("region", smokeConfig.keyRegions.get(key))
      .with("keys", Set(key))
      .with("primary", key)
      .with("startTS", startTS)
      .with("callerStartTS", startTS)

  pure def prewriteRequest(
    txn: int,
    key: int,
    startTS: Timestamp,
    mutation: MutationSpec
  ): RpcRequest = {
    val base = requestFor(PrewriteRpc, txn, key, startTS)
    base
      .with("mutations", base.mutations.set(key, mutation))
      .with("ttl", 1)
      .with("minCommitTS", timestampSuccessorAt(startTS, startTS.physical))
  }

  pure def committedState(
    state: ProtocolState,
    key: int,
    startTS: Timestamp,
    commitTS: Timestamp,
    value: int
  ): ProtocolState = {
    val write = writeFromMutation(key, startTS, commitTS, putMutation(value))
    state.with("engine", state.engine.with("writes", state.engine.writes.union(Set(write))))
  }

  run committedVersionVisibilityTest = {
    val initial = initialState(smokeConfig)
    val first = committedState(initial, 1, ts(1, 0), ts(2, 0), 10)
    val second = committedState(first, 1, ts(2, 1), ts(3, 0), 20)
    val delete = writeFromMutation(
      1,
      ts(3, 1),
      ts(4, 0),
      mutation(DeleteMutationOp, MissingValue, NoAssertion, NoConstraint, false)
    )
    val deleted = second.with(
      "engine",
      second.engine.with("writes", second.engine.writes.union(Set(delete)))
    )
    all {
      assert(visibleValue(deleted.engine, 1, ts(1, 4)) == MissingValue),
      assert(visibleValue(deleted.engine, 1, ts(2, 4)) == PresentValue(10)),
      assert(visibleValue(deleted.engine, 1, ts(3, 4)) == PresentValue(20)),
      assert(visibleValue(deleted.engine, 1, ts(4, 0)) == MissingValue)
    }
  }

  run optimisticPrewriteCommitTest = {
    val initial = initialState(smokeConfig)
    val prewrite = prewriteRequest(1, 1, ts(1, 0), putMutation(10))
    val prewriteResult = executeRequest(smokeConfig, initial, prewrite)
    val prewritten = applyResult(initial, prewriteResult)
    val commit = requestFor(CommitRpc, 1, 1, ts(1, 0))
      .with("commitTS", ts(2, 0))
    val commitResult = executeRequest(smokeConfig, prewritten, commit)
    val committed = applyResult(prewritten, commitResult)
    all {
      assert(prewriteResult.response.outcome == OutcomeOk),
      assert(hasActiveLock(prewritten.engine, 1, 1)),
      assert(commitResult.response.outcome == OutcomeOk),
      assert(not(hasActiveLock(committed.engine, 1, 1))),
      assert(visibleValue(committed.engine, 1, ts(2, 0)) == PresentValue(10)),
      assert(committed.decisions.get(1) == CommittedDecision(ts(2, 0)))
    }
  }

  run idempotentPrewriteAndCommitTest = {
    val initial = initialState(smokeConfig)
    val prewrite = prewriteRequest(1, 1, ts(1, 0), putMutation(10))
    val firstPrewrite = executeRequest(smokeConfig, initial, prewrite)
    val prewritten = applyResult(initial, firstPrewrite)
    val duplicatePrewrite = executeRequest(smokeConfig, prewritten, prewrite)
    val commit = requestFor(CommitRpc, 1, 1, ts(1, 0))
      .with("commitTS", ts(2, 0))
    val firstCommit = executeRequest(smokeConfig, prewritten, commit)
    val committed = applyResult(prewritten, firstCommit)
    val duplicateCommit = executeRequest(smokeConfig, committed, commit)
    all {
      assert(duplicatePrewrite.response.outcome == OutcomeOk),
      assert(duplicatePrewrite.engine == prewritten.engine),
      assert(firstCommit.response.outcome == OutcomeOk),
      assert(duplicateCommit.response.outcome == OutcomeAlreadyCommitted),
      assert(duplicateCommit.engine == committed.engine)
    }
  }

  run writeConflictAndRollbackProtectionTest = {
    val initial = initialState(smokeConfig)
    val seeded = committedState(initial, 1, ts(1, 0), ts(2, 0), 10)
    val conflict = prewriteRequest(1, 1, ts(1, 4), putMutation(20))
    val conflictResult = executeRequest(smokeConfig, seeded, conflict)
    val equalBoundary = prewriteRequest(1, 1, ts(2, 0), putMutation(20))
    val equalBoundaryResult =
      executeRequest(smokeConfig, seeded, equalBoundary)
    val pessimisticBoundary = equalBoundary
      .with("startTS", ts(1, 0))
      .with("forUpdateTS", ts(3, 0))
      .with("isPessimistic", true)
    val pessimisticBoundaryResult =
      executeRequest(smokeConfig, seeded, pessimisticBoundary)
    val cleanup = requestFor(CleanupRpc, 1, 1, ts(3, 0))
      .with("currentTS", zeroTS)
    val cleanupResult = executeRequest(smokeConfig, seeded, cleanup)
    val cleaned = applyResult(seeded, cleanupResult)
    val duplicateCleanupResult = executeRequest(smokeConfig, cleaned, cleanup)
    val retry = prewriteRequest(1, 1, ts(3, 0), putMutation(20))
    val retryResult = executeRequest(smokeConfig, cleaned, retry)
    all {
      assert(conflictResult.response.outcome == OutcomeWriteConflict),
      assert(equalBoundaryResult.response.outcome == OutcomeOk),
      assert(pessimisticBoundaryResult.response.outcome == OutcomeOk),
      assert(cleanupResult.response.outcome == OutcomeTtlExpired),
      assert(hasRollback(cleaned.engine, 1, ts(3, 0))),
      assert(retryResult.response.outcome == OutcomeAlreadyRolledBack),
      assert(duplicateCleanupResult.response.outcome == OutcomeTtlExpired),
      assert(duplicateCleanupResult.engine == cleaned.engine)
    }
  }

  run assertionAndConstraintTest = {
    val initial = committedState(
      initialState(smokeConfig),
      1,
      ts(1, 0),
      ts(2, 0),
      10
    )
    val asserted = mutation(
      PutMutationOp,
      PresentValue(20),
      AssertNotExists,
      NoConstraint,
      false
    )
    val insert = mutation(
      InsertMutationOp,
      PresentValue(20),
      NoAssertion,
      ImmediateConstraint,
      false
    )
    val assertionResult = executeRequest(
      smokeConfig,
      initial,
      prewriteRequest(1, 1, ts(3, 0), asserted)
    )
    val constraintResult = executeRequest(
      smokeConfig,
      initial,
      prewriteRequest(1, 1, ts(3, 0), insert)
    )
    all {
      assert(assertionResult.response.outcome == OutcomeAssertionFailed),
      assert(constraintResult.response.outcome == OutcomeConstraintFailed),
      assert(assertionResult.engine == initial.engine),
      assert(constraintResult.engine == initial.engine)
    }
  }

  run commitTsExpiredTest = {
    val initial = initialState(smokeConfig)
    val prewrite = prewriteRequest(1, 1, ts(1, 0), putMutation(10))
      .with("minCommitTS", ts(3, 0))
    val prewriteResult = executeRequest(smokeConfig, initial, prewrite)
    val prewritten = applyResult(initial, prewriteResult)
    val commit = requestFor(CommitRpc, 1, 1, ts(1, 0))
      .with("commitTS", ts(2, 0))
    val result = executeRequest(smokeConfig, prewritten, commit)
    all {
      assert(result.response.outcome == OutcomeCommitTsExpired),
      assert(result.engine == prewritten.engine),
      assert(hasActiveLock(result.engine, 1, 1))
    }
  }

  run onePhaseCommitTest = {
    val initial = initialState(smokeConfig)
    val request = prewriteRequest(1, 1, ts(1, 0), putMutation(10))
      .with("tryOnePc", true)
      .with("commitTS", ts(2, 0))
      .with("maxCommitTS", ts(3, 0))
    val result = executeRequest(smokeConfig, initial, request)
    all {
      assert(result.response.outcome == OutcomeOnePcCommitted),
      assert(not(hasActiveLock(result.engine, 1, 1))),
      assert(visibleValue(result.engine, 1, ts(2, 0)) == PresentValue(10)),
      assert(result.decisions.get(1) == CommittedDecision(ts(2, 0)))
    }
  }

  run asyncPrewriteAndFallbackTest = {
    val initial = initialState(smokeConfig)
    val asyncRequest = prewriteRequest(1, 1, ts(1, 0), putMutation(10))
      .with("useAsyncCommit", true)
      .with("minCommitTS", ts(2, 0))
      .with("maxCommitTS", ts(3, 0))
    val accepted = executeRequest(smokeConfig, initial, asyncRequest)
    val prewritten = applyResult(initial, accepted).with("lastTS", ts(3, 0))
    val duplicate = executeRequest(smokeConfig, prewritten, asyncRequest)
    val tooLarge = executeRequest(
      smokeConfig,
      initial,
      asyncRequest
        .with("minCommitTS", ts(4, 0))
        .with("maxCommitTS", ts(3, 0))
    )
    val normalRequest = asyncRequest.with("useAsyncCommit", false)
    val normalLocked = applyResult(
      initial,
      executeRequest(smokeConfig, initial, normalRequest)
    )
    val secondaryCheck = requestFor(
      CheckSecondaryLocksRpc,
      1,
      1,
      ts(1, 0)
    )
    val nonAsyncStatus = executeRequest(
      smokeConfig,
      normalLocked,
      secondaryCheck
    )
    all {
      assert(accepted.response.outcome == OutcomeAsyncPrewritten),
      assert(holderRecord(accepted.engine, 1, 1).useAsyncCommit),
      assert(duplicate.response.outcome == OutcomeAsyncPrewritten),
      assert(duplicate.response.minCommitTS == accepted.response.minCommitTS),
      assert(duplicate.engine == prewritten.engine),
      assert(tooLarge.response.outcome == OutcomeOk),
      assert(tooLarge.response.minCommitTS == zeroTS),
      assert(hasActiveLock(tooLarge.engine, 1, 1)),
      assert(not(holderRecord(tooLarge.engine, 1, 1).useAsyncCommit)),
      assert(holderRecord(tooLarge.engine, 1, 1).minCommitTS == zeroTS),
      assert(nonAsyncStatus.response.outcome == OutcomeNonAsyncCommitLock)
    }
  }

  run pessimisticLockReturnAndRollbackTest = {
    val initial = committedState(
      initialState(smokeConfig),
      1,
      ts(1, 0),
      ts(2, 0),
      10
    )
    val lock = requestFor(PessimisticLockRpc, 1, 1, ts(3, 0))
      .with("forUpdateTS", ts(3, 0))
      .with("returnValues", true)
      .with("checkExistence", true)
      .with("ttl", 2)
    val lockResult = executeRequest(smokeConfig, initial, lock)
    val locked = applyResult(initial, lockResult)
    val rollback = requestFor(PessimisticRollbackRpc, 1, 1, ts(3, 0))
      .with("forUpdateTS", ts(3, 0))
    val rollbackResult = executeRequest(smokeConfig, locked, rollback)
    val rolledBack = applyResult(locked, rollbackResult)
    val duplicateRollback =
      executeRequest(smokeConfig, rolledBack, rollback)
    all {
      assert(lockResult.response.outcome == OutcomeOk),
      assert(lockResult.response.values.get(1) == PresentValue(10)),
      assert(lockResult.response.existing.contains(1)),
      assert(holderRecord(locked.engine, 1, 1).kind == PessimisticLockKind),
      assert(rollbackResult.response.outcome == OutcomePessimisticRolledBack),
      assert(not(hasActiveLock(rollbackResult.engine, 1, 1))),
      assert(not(hasRollback(rollbackResult.engine, 1, ts(3, 0)))),
      assert(duplicateRollback.response.outcome ==
        OutcomePessimisticRolledBack),
      assert(duplicateRollback.engine == rolledBack.engine)
    }
  }

  run sharedAndExclusivePessimisticLockTest = {
    val initial = initialState(smokeConfig)
    val first = requestFor(PessimisticLockRpc, 1, 1, ts(1, 0))
      .with("forUpdateTS", ts(1, 0))
      .with("lockMode", SharedLockMode)
    val firstResult = executeRequest(smokeConfig, initial, first)
    val oneLocked = applyResult(initial, firstResult)
    val second = requestFor(PessimisticLockRpc, 2, 1, ts(1, 1))
      .with("forUpdateTS", ts(1, 1))
      .with("lockMode", SharedLockMode)
    val secondResult = executeRequest(smokeConfig, oneLocked, second)
    val bothLocked = applyResult(oneLocked, secondResult)
    val exclusive = second.with("lockMode", ExclusiveLockMode).with("waitTimeout", 1)
    val exclusiveResult = executeRequest(smokeConfig, bothLocked, exclusive)
    all {
      assert(firstResult.response.outcome == OutcomeOk),
      assert(secondResult.response.outcome == OutcomeOk),
      assert(bothLocked.engine.locks.get(1).holders == Set(1, 2)),
      assert(exclusiveResult.response.outcome == OutcomeWait),
      assert(exclusiveResult.engine.locks.get(1).holders ==
        bothLocked.engine.locks.get(1).holders),
      assert(exclusiveResult.engine.locks.get(1).waitQueue == [2]),
      assert(exclusiveResult.waits.exists(wait =>
        wait.waiter == 2 and wait.key == 1))
    }
  }

  run snapshotReadLockHandlingTest = {
    val initial = initialState(smokeConfig)
    val prewrite = prewriteRequest(1, 1, ts(1, 0), putMutation(10))
    val prewritten = applyResult(initial, executeRequest(smokeConfig, initial, prewrite))
    val read = requestFor(SnapshotReadRpc, 2, 1, ts(1, 1))
      .with("readTS", ts(2, 0))
    val blocked = executeRequest(smokeConfig, prewritten, read)
    val bypassed = executeRequest(
      smokeConfig,
      prewritten,
      read.with("resolvedLocks", Set(1))
    )
    all {
      assert(blocked.response.outcome == OutcomeLocked),
      assert(bypassed.response.outcome == OutcomeOk),
      assert(bypassed.response.values.get(1) == MissingValue)
    }
  }

  run heartbeatAndTxnStatusTest = {
    val initial = initialState(smokeConfig)
    val prewrite = prewriteRequest(1, 1, ts(1, 0), putMutation(10))
    val prewritten = applyResult(initial, executeRequest(smokeConfig, initial, prewrite))
    val heartbeat = requestFor(HeartbeatRpc, 1, 1, ts(1, 0)).with("ttl", 3)
    val heartbeatResult = executeRequest(smokeConfig, prewritten, heartbeat)
    val heartbeating = applyResult(prewritten, heartbeatResult)
    val alive = requestFor(CheckTxnStatusRpc, 1, 1, ts(1, 0))
      .with("currentTS", ts(3, 0))
      .with("callerStartTS", ts(2, 0))
    val aliveResult = executeRequest(smokeConfig, heartbeating, alive)
    val expired = alive.with("currentTS", ts(4, 1)).with("callerStartTS", ts(4, 1))
    val expiredResult = executeRequest(smokeConfig, heartbeating, expired)
    val zeroTtlPrewrite =
      prewriteRequest(2, 2, ts(1, 0), putMutation(20)).with("ttl", 0)
    val zeroTtlState = applyResult(
      initial,
      executeRequest(smokeConfig, initial, zeroTtlPrewrite)
    )
    val zeroTtlStatus = requestFor(CheckTxnStatusRpc, 2, 2, ts(1, 0))
      .with("currentTS", ts(4, 0))
      .with("callerStartTS", ts(4, 0))
    val zeroTtlResult =
      executeRequest(smokeConfig, zeroTtlState, zeroTtlStatus)
    all {
      assert(heartbeatResult.response.ttl == 3),
      assert(aliveResult.response.outcome == OutcomeTtlAlive),
      assert(holderRecord(aliveResult.engine, 1, 1).minCommitTS == ts(3, 0)),
      assert(expiredResult.response.outcome == OutcomeTtlAlive),
      assert(zeroTtlResult.response.outcome == OutcomeTtlExpired),
      assert(hasRollback(zeroTtlResult.engine, 2, ts(1, 0)))
    }
  }

  run ttlExpirationAndResolutionTest = {
    val initial = initialState(smokeConfig)
    val prewrite = prewriteRequest(1, 1, ts(1, 0), putMutation(10)).with("ttl", 1)
    val prewritten = applyResult(initial, executeRequest(smokeConfig, initial, prewrite))
    val status = requestFor(CheckTxnStatusRpc, 1, 1, ts(1, 0))
      .with("currentTS", ts(3, 0))
      .with("callerStartTS", ts(3, 0))
    val statusResult = executeRequest(smokeConfig, prewritten, status)
    val expired = applyResult(prewritten, statusResult)
    val resolve = requestFor(ResolveLockLiteRpc, 1, 1, ts(1, 0))
      .with("callerStartTS", ts(2, 0))
    val resolveResult = executeRequest(smokeConfig, expired, resolve)
    all {
      assert(statusResult.response.outcome == OutcomeTtlExpired),
      assert(expired.decisions.get(1) == RolledBackDecision),
      assert(hasRollback(expired.engine, 1, ts(1, 0))),
      assert(resolveResult.response.outcome == OutcomeOk),
      assert(resolveResult.resolutions.exists(record =>
        record.targetTxn == 1 and record.kind == LiteResolution))
    }
  }

  run deleteLockAndCheckNotExistsMutationTest = {
    val initial = committedState(
      initialState(smokeConfig),
      1,
      ts(1, 0),
      ts(2, 0),
      10
    )
    val deleteMutation = mutation(
      DeleteMutationOp,
      MissingValue,
      NoAssertion,
      NoConstraint,
      false
    )
    val deletePrewrite = prewriteRequest(2, 1, ts(2, 1), deleteMutation)
    val deleteLocked = applyResult(
      initial,
      executeRequest(smokeConfig, initial, deletePrewrite)
    )
    val deleteCommit = requestFor(CommitRpc, 2, 1, ts(2, 1))
      .with("commitTS", ts(3, 0))
    val deleted = applyResult(
      deleteLocked,
      executeRequest(smokeConfig, deleteLocked, deleteCommit)
    )
    val lockMutation = mutation(
      LockMutationOp,
      MissingValue,
      NoAssertion,
      NoConstraint,
      false
    )
    val lockPrewrite = prewriteRequest(1, 2, ts(3, 1), lockMutation)
    val lockPrepared = applyResult(
      deleted,
      executeRequest(smokeConfig, deleted, lockPrewrite)
    )
    val lockCommit = requestFor(CommitRpc, 1, 2, ts(3, 1))
      .with("commitTS", ts(4, 0))
    val lockCommitted = applyResult(
      lockPrepared,
      executeRequest(smokeConfig, lockPrepared, lockCommit)
    )
    val checkMutation = mutation(
      CheckNotExistsMutationOp,
      MissingValue,
      NoAssertion,
      DeferredConstraint,
      false
    )
    val check = prewriteRequest(2, 2, ts(4, 1), checkMutation)
    val checkResult = executeRequest(smokeConfig, lockCommitted, check)
    all {
      assert(visibleValue(deleted.engine, 1, ts(3, 0)) == MissingValue),
      assert(lockCommitted.engine.writes.exists(write =>
        write.key == 2 and write.kind == LockWriteKind)),
      assert(visibleValue(lockCommitted.engine, 2, ts(4, 0)) == MissingValue),
      assert(checkResult.response.outcome == OutcomeOk),
      assert(not(hasActiveLock(checkResult.engine, 2, 2)))
    }
  }

  run lockOnlyIfExistsAndDeferredConstraintTest = {
    val initial = initialState(smokeConfig)
    val lock = requestFor(PessimisticLockRpc, 1, 2, ts(1, 0))
      .with("forUpdateTS", ts(1, 0))
      .with("returnValues", true)
      .with("onlyIfExists", true)
    val lockResult = executeRequest(smokeConfig, initial, lock)
    val seeded = committedState(initial, 1, ts(1, 0), ts(2, 0), 10)
    val deferredInsert = mutation(
      InsertMutationOp,
      PresentValue(20),
      NoAssertion,
      DeferredConstraint,
      false
    )
    val constraintResult = executeRequest(
      smokeConfig,
      seeded,
      prewriteRequest(1, 1, ts(3, 0), deferredInsert)
    )
    val pessimisticAssertion = requestFor(
      PessimisticLockRpc,
      2,
      1,
      ts(3, 0)
    )
      .with("forUpdateTS", ts(3, 0))
      .with("isPessimistic", true)
      .with("mutations", emptyRequest(smokeConfig).mutations.set(
        1,
        mutation(
          PutMutationOp,
          PresentValue(20),
          AssertNotExists,
          NoConstraint,
          true
        )
      ))
    val assertionResult = executeRequest(
      smokeConfig,
      seeded,
      pessimisticAssertion
    )
    val deferredLock = pessimisticAssertion
      .with("txn", 1)
      .with("mutations", emptyRequest(smokeConfig).mutations.set(
        1,
        mutation(
          CheckNotExistsMutationOp,
          MissingValue,
          NoAssertion,
          DeferredConstraint,
          true
        )
      ))
    val deferredLockResult = executeRequest(
      smokeConfig,
      seeded,
      deferredLock
    )
    all {
      assert(lockResult.response.outcome == OutcomeOk),
      assert(not(hasActiveLock(lockResult.engine, 2, 1))),
      assert(lockResult.response.values.get(2) == MissingValue),
      assert(constraintResult.response.outcome == OutcomeConstraintFailed),
      assert(assertionResult.response.outcome == OutcomeAssertionFailed),
      assert(assertionResult.engine == seeded.engine),
      assert(deferredLockResult.response.outcome == OutcomeOk),
      assert(hasActiveLock(deferredLockResult.engine, 1, 1))
    }
  }

  run regionBatchRejectsWithoutPartialEffectTest = {
    val singleRegionConfig = smokeConfig.with(
      "keyRegions",
      Map((1, 1), (2, 1))
    )
    val initial = committedState(
      initialState(singleRegionConfig),
      2,
      ts(1, 0),
      ts(2, 0),
      10
    )
    val base = prewriteRequest(1, 1, ts(1, 4), putMutation(20))
    val request = base
      .with("keys", Set(1, 2))
      .with("mutations", base.mutations.set(1, putMutation(20)).set(2, putMutation(20)))
    val result = executeRequest(singleRegionConfig, initial, request)
    val invalidLayoutResult = executeRequest(
      smokeConfig,
      initialState(smokeConfig),
      request
    )
    all {
      assert(result.response.outcome == OutcomeWriteConflict),
      assert(result.engine == initial.engine),
      assert(not(hasActiveLock(result.engine, 1, 1))),
      assert(invalidLayoutResult.response.outcome == OutcomeRejected),
      assert(invalidLayoutResult.engine == initialState(smokeConfig).engine)
    }
  }

  run parameterizedReadShapesTest = {
    val initial = committedState(
      initialState(smokeConfig),
      1,
      ts(1, 0),
      ts(2, 0),
      10
    )
    val read = requestFor(SnapshotReadRpc, 2, 1, ts(2, 1))
      .with("readTS", ts(3, 0))
    val point = executeRequest(
      smokeConfig,
      initial,
      read.with("readShape", PointReadShape)
    )
    val batch = executeRequest(
      smokeConfig,
      initial,
      read.with("readShape", BatchReadShape)
    )
    val forward = executeRequest(
      smokeConfig,
      initial,
      read.with("readShape", ForwardScanShape)
    )
    val reverse = executeRequest(
      smokeConfig,
      initial,
      read.with("readShape", ReverseScanShape)
    )
    all {
      assert(point.response.values == batch.response.values),
      assert(batch.response.values == forward.response.values),
      assert(forward.response.values == reverse.response.values),
      assert(reverse.response.values.get(1) == PresentValue(10))
    }
  }

  run pipelinedFlushGenerationTest = {
    val initial = initialState(smokeConfig)
    val base = requestFor(FlushRpc, 1, 1, ts(1, 0))
      .with("mutations", emptyRequest(smokeConfig).mutations.set(
        1,
        putMutation(10)
      ))
      .with("ttl", 3)
      .with("minCommitTS", ts(1, 1))
      .with("generation", 1)
    val firstResult = executeRequest(smokeConfig, initial, base)
    val first = applyResult(initial, firstResult)
    val newer = base
      .with("mutations", base.mutations.set(1, putMutation(20)))
      .with("generation", 2)
    val newerResult = executeRequest(smokeConfig, first, newer)
    val updated = applyResult(first, newerResult)
    val staleResult = executeRequest(smokeConfig, updated, base)
    val stale = applyResult(updated, staleResult)
    val lock = holderRecord(stale.engine, 1, 1)
    all {
      assert(firstResult.response.outcome == OutcomeOk),
      assert(newerResult.response.outcome == OutcomeOk),
      assert(staleResult.response.outcome == OutcomeOk),
      assert(lock.generation == 2),
      assert(lock.mutation.value == PresentValue(20)),
      assert(lock.minCommitTS == ts(1, 1))
    }
  }

  run aggressiveLockWithConflictRollbackTest = {
    val initial = committedState(
      initialState(smokeConfig),
      1,
      ts(0, 1),
      ts(2, 0),
      10
    )
    val ordinary = requestFor(PessimisticLockRpc, 2, 1, ts(1, 0))
      .with("forUpdateTS", ts(1, 0))
      .with("mutations", emptyRequest(smokeConfig).mutations.set(
        1,
        putMutation(20).with("pessimisticAction", DoPessimisticCheck)
      ))
    val conflict = executeRequest(smokeConfig, initial, ordinary)
    val force = ordinary.with("allowLockWithConflict", true)
    val forceResult = executeRequest(smokeConfig, initial, force)
    val locked = applyResult(initial, forceResult)
    val rollback = requestFor(PessimisticRollbackRpc, 2, 1, ts(1, 0))
      .with("forUpdateTS", ts(2, 0))
    val rollbackResult = executeRequest(smokeConfig, locked, rollback)
    val noReturn = ordinary.with("forUpdateTS", ts(2, 0))
    val noReturnResult = executeRequest(smokeConfig, initial, noReturn)
    all {
      assert(conflict.response.outcome == OutcomeWriteConflict),
      assert(forceResult.response.outcome == OutcomeOk),
      assert(holderRecord(locked.engine, 1, 2).forUpdateTS == ts(2, 0)),
      assert(rollbackResult.response.outcome == OutcomePessimisticRolledBack),
      assert(not(hasActiveLock(rollbackResult.engine, 1, 2))),
      assert(forceResult.response.commitTS == ts(2, 0)),
      assert(forceResult.response.values.get(1) == PresentValue(10)),
      assert(forceResult.response.existing.contains(1)),
      assert(noReturnResult.response.outcome == OutcomeOk),
      assert(noReturnResult.response.values.get(1) == MissingValue),
      assert(noReturnResult.response.existing.size() == 0)
    }
  }

  run pessimisticResolveVariantTest = {
    val initial = initialState(smokeConfig)
    val lockRequest = requestFor(PessimisticLockRpc, 1, 1, ts(1, 0))
      .with("forUpdateTS", ts(1, 1))
      .with("mutations", emptyRequest(smokeConfig).mutations.set(
        1,
        putMutation(10).with("pessimisticAction", DoPessimisticCheck)
      ))
    val locked = applyResult(
      initial,
      executeRequest(smokeConfig, initial, lockRequest)
    )
    val resolve = requestFor(ResolvePessimisticRpc, 1, 1, ts(1, 0))
      .with("callerTxn", 2)
      .with("forUpdateTS", ts(1, 1))
    val result = executeRequest(smokeConfig, locked, resolve)
    val resolved = applyResult(locked, result)
    val duplicate = executeRequest(smokeConfig, resolved, resolve)
    all {
      assert(result.response.outcome == OutcomeOk),
      assert(not(hasActiveLock(result.engine, 1, 1))),
      assert(duplicate.response.outcome == OutcomeOk),
      assert(duplicate.engine == resolved.engine),
      assert(duplicate.resolutions == resolved.resolutions),
      assert(result.resolutions.exists(record =>
        record.resolver == 2 and
          record.targetTxn == 1 and
          record.key == 1 and
          record.kind == PessimisticResolution))
    }
  }

  run pessimisticPrewriteConstraintTest = {
    val initial = committedState(
      initialState(smokeConfig),
      1,
      ts(0, 1),
      ts(2, 0),
      10
    )
    val lockRequest = requestFor(PessimisticLockRpc, 2, 1, ts(1, 0))
      .with("forUpdateTS", ts(1, 0))
      .with("allowLockWithConflict", true)
      .with("mutations", emptyRequest(smokeConfig).mutations.set(
        1,
        putMutation(20).with("pessimisticAction", DoPessimisticCheck)
      ))
    val locked = applyResult(
      initial,
      executeRequest(smokeConfig, initial, lockRequest)
    )
    val protectedLock = holderRecord(locked.engine, 1, 2)
      .with("ttl", 3)
      .with("minCommitTS", ts(3, 0))
    val protected = locked.with(
      "engine",
      putLock(locked.engine, protectedLock)
    )
    val matching = prewriteRequest(
      2,
      1,
      ts(1, 0),
      putMutation(20).with("pessimisticAction", DoPessimisticCheck)
    )
      .with("isPessimistic", true)
      .with("forUpdateTS", ts(2, 0))
      .with(
        "expectedForUpdateTS",
        emptyRequest(smokeConfig).expectedForUpdateTS.set(1, ts(2, 0))
      )
    val matchingResult = executeRequest(smokeConfig, protected, matching)
    val matched = applyResult(protected, matchingResult)
    val staleResult = executeRequest(
      smokeConfig,
      protected,
      matching.with(
        "expectedForUpdateTS",
        matching.expectedForUpdateTS.set(1, ts(1, 0))
      )
    )
    all {
      assert(holderRecord(locked.engine, 1, 2).forUpdateTS == ts(2, 0)),
      assert(matchingResult.response.outcome == OutcomeOk),
      assert(holderRecord(matched.engine, 1, 2).kind == PrewriteLockKind),
      assert(holderRecord(matched.engine, 1, 2).forUpdateTS == ts(2, 0)),
      assert(holderRecord(matched.engine, 1, 2).ttl == 3),
      assert(holderRecord(matched.engine, 1, 2).minCommitTS == ts(3, 0)),
      assert(staleResult.response.outcome == OutcomePessimisticLockNotFound)
    }
  }
  run resolvedTransactionIdentityPropertyTest = {
    val initial = initialState(smokeConfig)
    val targetLock = emptyLock(2, 2)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", ts(0, 1))
      .with("kind", PrewriteLockKind)
      .with("mutation", putMutation(10))
    val resolver = initial.clients.get(1)
      .with("phase", ActiveClient)
      .with("resolvedLocks", Set(2))
    val target = initial.clients.get(2)
      .with("phase", CleaningClient)
      .with("startTS", ts(0, 1))
      .with("primary", 1)
    val unresolved = initial
      .with("clients", initial.clients.set(1, resolver).set(2, target))
      .with("engine", putLock(initial.engine, targetLock))
      .with("decisions", initial.decisions.set(2, RolledBackDecision))
      .with("resolutions", Set({
        resolver: 1,
        targetTxn: 2,
        key: 1,
        kind: OrdinaryResolution,
        decision: RolledBackDecision
      }))
    val resolved = unresolved.with(
      "engine",
      removeLock(unresolved.engine, 2, 2)
    )
    all {
      assert(not(primaryRecoveryConsistency(smokeConfig, unresolved))),
      assert(primaryRecoveryConsistency(smokeConfig, resolved))
    }
  }


  run pessimisticReplayAndPrewriteRetryTest = {
    val initial = initialState(smokeConfig)
    val pessimisticMutation = putMutation(10).with("pessimisticAction", DoPessimisticCheck)
    val lockRequest = requestFor(PessimisticLockRpc, 1, 1, ts(1, 0))
      .with("forUpdateTS", ts(2, 0))
      .with(
        "mutations",
        emptyRequest(smokeConfig).mutations.set(1, pessimisticMutation)
      )
    val locked = applyResult(
      initial,
      executeRequest(smokeConfig, initial, lockRequest)
    )
    val prewrite = prewriteRequest(
      1,
      1,
      ts(1, 0),
      pessimisticMutation
    )
      .with("isPessimistic", true)
      .with("forUpdateTS", ts(2, 0))
      .with(
        "expectedForUpdateTS",
        emptyRequest(smokeConfig).expectedForUpdateTS.set(1, ts(2, 0))
      )
    val first = executeRequest(smokeConfig, locked, prewrite)
    val prewritten = applyResult(locked, first)
    val duplicate = executeRequest(smokeConfig, prewritten, prewrite)
    val replay = executeRequest(smokeConfig, prewritten, lockRequest)
    val resolve = requestFor(
      ResolvePessimisticRpc,
      1,
      1,
      ts(1, 0)
    )
      .with("callerTxn", 2)
      .with("forUpdateTS", ts(3, 0))
    val resolved = executeRequest(smokeConfig, prewritten, resolve)
    all {
      assert(first.response.outcome == OutcomeOk),
      assert(holderRecord(prewritten.engine, 1, 1).kind == PrewriteLockKind),
      assert(duplicate.response.outcome == OutcomeOk),
      assert(duplicate.engine == prewritten.engine),
      assert(replay.response.outcome == OutcomePessimisticLockNotFound),
      assert(replay.engine == prewritten.engine),
      assert(resolved.response.outcome == OutcomeOk),
      assert(resolved.response.released == Set()),
      assert(resolved.engine == prewritten.engine)
    }
  }

  run missingAsyncSecondaryProtectsRollbackTest = {
    val initial = initialState(smokeConfig)
    val lockRequest = requestFor(PessimisticLockRpc, 1, 1, ts(1, 0))
      .with("forUpdateTS", ts(2, 0))
      .with(
        "mutations",
        emptyRequest(smokeConfig).mutations.set(
          1,
          putMutation(10).with("pessimisticAction", DoPessimisticCheck)
        )
      )
    val locked = applyResult(
      initial,
      executeRequest(smokeConfig, initial, lockRequest)
    )
    val check = requestFor(
      CheckSecondaryLocksRpc,
      1,
      1,
      ts(1, 0)
    )
      .with("callerTxn", 2)
    val result = executeRequest(smokeConfig, locked, check)
    all {
      assert(result.response.outcome == OutcomeAlreadyRolledBack),
      assert(result.response.status == StatusRolledBack),
      assert(not(hasActiveLock(result.engine, 1, 1))),
      assert(hasRollback(result.engine, 1, ts(1, 0))),
      assert(result.decisions.get(1) == UndecidedDecision)
    }
  }

  run pessimisticOnePhaseRetryTest = {
    val initial = initialState(smokeConfig)
    val pessimisticMutation = putMutation(10).with("pessimisticAction", DoPessimisticCheck)
    val lockRequest = requestFor(PessimisticLockRpc, 1, 1, ts(1, 0))
      .with("forUpdateTS", ts(1, 1))
      .with(
        "mutations",
        emptyRequest(smokeConfig).mutations.set(1, pessimisticMutation)
      )
    val locked = applyResult(
      initial,
      executeRequest(smokeConfig, initial, lockRequest)
    )
    val prewrite = prewriteRequest(
      1,
      1,
      ts(1, 0),
      pessimisticMutation
    )
      .with("isPessimistic", true)
      .with("forUpdateTS", ts(1, 1))
      .with(
        "expectedForUpdateTS",
        emptyRequest(smokeConfig).expectedForUpdateTS.set(1, ts(1, 1))
      )
      .with("tryOnePc", true)
      .with("commitTS", ts(2, 0))
      .with("maxCommitTS", ts(3, 0))
    val committedResult = executeRequest(smokeConfig, locked, prewrite)
    val committed = applyResult(locked, committedResult)
    val duplicate = executeRequest(smokeConfig, committed, prewrite)
    all {
      assert(committedResult.response.outcome == OutcomeOnePcCommitted),
      assert(not(hasActiveLock(committed.engine, 1, 1))),
      assert(visibleValue(committed.engine, 1, ts(2, 0)) == PresentValue(10)),
      assert(duplicate.response.outcome == OutcomeOnePcCommitted),
      assert(duplicate.response.commitTS == ts(2, 0)),
      assert(duplicate.engine == committed.engine),
      assert(duplicate.decisions == committed.decisions)
    }
  }

  run staleDuplicateCommitPreservesDecisionTest = {
    val initial = initialState(smokeConfig)
    val prewrite = prewriteRequest(1, 1, ts(1, 0), putMutation(10))
    val prewritten = applyResult(
      initial,
      executeRequest(smokeConfig, initial, prewrite)
    )
    val commit = requestFor(CommitRpc, 1, 1, ts(1, 0))
      .with("commitTS", ts(2, 0))
    val committed = applyResult(
      prewritten,
      executeRequest(smokeConfig, prewritten, commit)
    )
    val stale = executeRequest(
      smokeConfig,
      committed,
      commit.with("commitTS", ts(3, 0))
    )
    all {
      assert(committed.decisions.get(1) == CommittedDecision(ts(2, 0))),
      assert(stale.response.outcome == OutcomeAlreadyCommitted),
      assert(stale.response.commitTS == ts(2, 0)),
      assert(stale.engine == committed.engine),
      assert(stale.decisions == committed.decisions)
    }
  }

  run snapshotReadBypassesNonConflictingLocksTest = {
    val initial = committedState(
      initialState(smokeConfig),
      1,
      ts(0, 1),
      ts(1, 0),
      10
    )
    val futurePut = prewriteRequest(1, 1, ts(1, 1), putMutation(20))
      .with("minCommitTS", ts(3, 0))
    val futureLocked = applyResult(
      initial,
      executeRequest(smokeConfig, initial, futurePut)
    )
    val lockMutation = mutation(
      LockMutationOp,
      MissingValue,
      NoAssertion,
      NoConstraint,
      false
    )
    val lockOnly = prewriteRequest(1, 1, ts(1, 1), lockMutation)
    val lockOnlyState = applyResult(
      initial,
      executeRequest(smokeConfig, initial, lockOnly)
    )
    val read = requestFor(SnapshotReadRpc, 2, 1, ts(2, 0))
      .with("readTS", ts(2, 0))
    val futureResult = executeRequest(smokeConfig, futureLocked, read)
    val lockOnlyResult = executeRequest(smokeConfig, lockOnlyState, read)
    all {
      assert(futureResult.response.outcome == OutcomeOk),
      assert(futureResult.response.readValue == PresentValue(10)),
      assert(lockOnlyResult.response.outcome == OutcomeOk),
      assert(lockOnlyResult.response.readValue == PresentValue(10))
    }
  }

  run rollbackRecordsParticipateInConflictsTest = {
    val initial = initialState(smokeConfig)
    val rollback = rollbackWrite(1, ts(2, 0), true)
    val protected = initial.with(
      "engine",
      initial.engine.with("writes", initial.engine.writes.union(Set(rollback)))
    )
    val optimistic = prewriteRequest(2, 1, ts(1, 0), putMutation(10))
    val pessimistic = requestFor(
      PessimisticLockRpc,
      2,
      1,
      ts(1, 0)
    )
      .with("forUpdateTS", ts(1, 1))
      .with(
        "mutations",
        emptyRequest(smokeConfig).mutations.set(
          1,
          putMutation(10).with("pessimisticAction", DoPessimisticCheck)
        )
      )
    val optimisticResult = executeRequest(smokeConfig, protected, optimistic)
    val pessimisticResult = executeRequest(smokeConfig, protected, pessimistic)
    all {
      assert(optimisticResult.response.outcome == OutcomeWriteConflict),
      assert(pessimisticResult.response.outcome == OutcomeWriteConflict),
      assert(optimisticResult.engine == protected.engine),
      assert(pessimisticResult.engine == protected.engine)
    }
  }

  run pessimisticStatusResolutionTest = {
    val initial = initialState(smokeConfig)
    val lockRequest = requestFor(PessimisticLockRpc, 1, 1, ts(1, 0))
      .with("forUpdateTS", ts(1, 1))
      .with("ttl", 1)
      .with(
        "mutations",
        emptyRequest(smokeConfig).mutations.set(
          1,
          putMutation(10).with("pessimisticAction", DoPessimisticCheck)
        )
      )
    val locked = applyResult(
      initial,
      executeRequest(smokeConfig, initial, lockRequest)
    )
    val status = requestFor(CheckTxnStatusRpc, 1, 1, ts(1, 0))
      .with("callerTxn", 2)
      .with("currentTS", ts(3, 0))
      .with("rollbackIfNotExist", true)
    val pessimisticResult = executeRequest(
      smokeConfig,
      locked,
      status.with("isPessimistic", true)
    )
    val committingResult = executeRequest(smokeConfig, locked, status)
    all {
      assert(pessimisticResult.response.outcome ==
        OutcomePessimisticRolledBack),
      assert(not(hasActiveLock(pessimisticResult.engine, 1, 1))),
      assert(not(hasRollback(pessimisticResult.engine, 1, ts(1, 0)))),
      assert(pessimisticResult.decisions.get(1) == UndecidedDecision),
      assert(committingResult.response.outcome == OutcomeTtlExpired),
      assert(hasRollback(committingResult.engine, 1, ts(1, 0))),
      assert(committingResult.decisions.get(1) == RolledBackDecision)
    }
  }

  run minCommitTimestampPushBypassTest = {
    val initial = committedState(
      initialState(smokeConfig),
      1,
      ts(0, 1),
      ts(1, 0),
      10
    )
    val prewrite = prewriteRequest(1, 1, ts(1, 1), putMutation(20))
      .with("ttl", 2)
      .with("minCommitTS", ts(2, 0))
    val locked = applyResult(
      initial,
      executeRequest(smokeConfig, initial, prewrite)
    )
    val status = requestFor(CheckTxnStatusRpc, 1, 1, ts(1, 1))
      .with("callerTxn", 2)
      .with("currentTS", ts(2, 0))
      .with("callerStartTS", ts(2, 0))
    val pushedResult = executeRequest(smokeConfig, locked, status)
    val pushed = applyResult(locked, pushedResult)
    val read = requestFor(SnapshotReadRpc, 2, 1, ts(2, 0))
      .with("readTS", ts(2, 0))
    val readResult = executeRequest(smokeConfig, pushed, read)
    all {
      assert(pushedResult.response.status == StatusLocked),
      assert(pushedResult.response.minCommitTS == ts(2, 1)),
      assert(holderRecord(pushed.engine, 1, 1).minCommitTS == ts(2, 1)),
      assert(readResult.response.outcome == OutcomeOk),
      assert(readResult.response.readValue == PresentValue(10))
    }
  }

  run pipelinedGenerationValidationTest = {
    val initial = initialState(smokeConfig)
    val firstMutation = putMutation(10).with("assertion", AssertNotExists)
    val first = requestFor(FlushRpc, 1, 1, ts(1, 0))
      .with(
        "mutations",
        emptyRequest(smokeConfig).mutations.set(1, firstMutation)
      )
      .with("generation", 1)
      .with("ttl", 1)
      .with("minCommitTS", ts(1, 1))
    val firstResult = executeRequest(smokeConfig, initial, first)
    val flushed = applyResult(initial, firstResult)
    val changedAssertion = first
      .with(
        "mutations",
        first.mutations.set(
          1,
          putMutation(20).with("assertion", AssertExists)
        )
      )
      .with("generation", 2)
    val changedResult = executeRequest(
      smokeConfig,
      flushed,
      changedAssertion
    )
    val nonexistence = first
      .with(
        "mutations",
        first.mutations.set(1, mutation(
          CheckNotExistsMutationOp,
          MissingValue,
          NoAssertion,
          DeferredConstraint,
          false
        ))
      )
      .with("generation", 2)
    val constrainedResult = executeRequest(
      smokeConfig,
      flushed,
      nonexistence
    )
    all {
      assert(firstResult.response.outcome == OutcomeOk),
      assert(changedResult.response.outcome == OutcomeOk),
      assert(holderRecord(changedResult.engine, 1, 1).mutation.value ==
        PresentValue(20)),
      assert(constrainedResult.response.outcome == OutcomeConstraintFailed),
      assert(constrainedResult.engine == flushed.engine)
    }
  }

  run pessimisticLockAfterRollbackTest = {
    val initial = initialState(smokeConfig)
    val cleanup = requestFor(CleanupRpc, 1, 1, ts(1, 0))
      .with("currentTS", ts(3, 0))
    val rolledBack = applyResult(
      initial,
      executeRequest(smokeConfig, initial, cleanup)
    )
    val lockRequest = requestFor(PessimisticLockRpc, 1, 1, ts(1, 0))
      .with("forUpdateTS", ts(2, 0))
      .with(
        "mutations",
        emptyRequest(smokeConfig).mutations.set(
          1,
          putMutation(10).with("pessimisticAction", DoPessimisticCheck)
        )
      )
    val result = executeRequest(smokeConfig, rolledBack, lockRequest)
    all {
      assert(hasRollback(rolledBack.engine, 1, ts(1, 0))),
      assert(result.response.outcome == OutcomeAlreadyRolledBack),
      assert(not(hasActiveLock(result.engine, 1, 1))),
      assert(result.engine == rolledBack.engine)
    }
  }
  run delayedNonLockingPessimisticPrewriteRejectedAfterCommitTest = {
    val initial = initialState(smokeConfig)
    val delayed = prewriteRequest(
      1,
      1,
      ts(1, 0),
      putMutation(10)
    )
      .with("isPessimistic", true)
      .with("forUpdateTS", ts(2, 0))
    val prewritten = applyResult(
      initial,
      executeRequest(smokeConfig, initial, delayed)
    )
    val commit = requestFor(CommitRpc, 1, 1, ts(1, 0))
      .with("commitTS", ts(3, 0))
    val committed = applyResult(
      prewritten,
      executeRequest(smokeConfig, prewritten, commit)
    )
    val staleResult = executeRequest(smokeConfig, committed, delayed)
    all {
      assert(hasActiveLock(prewritten.engine, 1, 1)),
      assert(committed.engine.committedStatusCache.exists(entry =>
        entry.startTS == ts(1, 0) and entry.commitTS == ts(3, 0))),
      assert(staleResult.response.outcome == OutcomeWriteConflict),
      assert(not(hasActiveLock(staleResult.engine, 1, 1))),
      assert(staleResult.engine == committed.engine)
    }
  }

  run pessimisticActionRetrySemanticsTest = {
    val initial = committedState(
      initialState(smokeConfig),
      1,
      ts(1, 0),
      ts(3, 0),
      10
    )
    val skipped = prewriteRequest(
      2,
      1,
      ts(1, 1),
      putMutation(20)
    )
      .with("isPessimistic", true)
      .with("forUpdateTS", ts(2, 0))
    val retried = skipped.with("isRetryRequest", true)
    val constrained = skipped.with(
      "mutations",
      skipped.mutations.set(
        1,
        putMutation(20).with(
          "pessimisticAction",
          DoConstraintCheck
        )
      )
    )
    val checked = skipped.with(
      "mutations",
      skipped.mutations.set(
        1,
        putMutation(20).with(
          "pessimisticAction",
          DoPessimisticCheck
        )
      )
    )
    all {
      assert(executeRequest(smokeConfig, initial, skipped).response.outcome ==
        OutcomeOk),
      assert(executeRequest(smokeConfig, initial, retried).response.outcome ==
        OutcomeWriteConflict),
      assert(executeRequest(smokeConfig, initial, constrained).response.outcome ==
        OutcomeWriteConflict),
      assert(executeRequest(smokeConfig, initial, checked).response.outcome ==
        OutcomePessimisticLockNotFound)
    }
  }

  run protectedRollbackOverlapsCommittedWriteTest = {
    val initial = committedState(
      initialState(smokeConfig),
      1,
      ts(1, 0),
      ts(2, 0),
      10
    )
    val cleanup = requestFor(CleanupRpc, 2, 1, ts(2, 0))
      .with("protectRollback", true)
    val result = executeRequest(smokeConfig, initial, cleanup)
    val writesAtCollision = result.engine.writes.filter(write =>
      write.key == 1 and write.commitTS == ts(2, 0))
    all {
      assert(result.response.outcome == OutcomeTtlExpired),
      assert(writesAtCollision.size() == 1),
      assert(writesAtCollision.exists(write =>
        write.kind == PutWriteKind and
          write.startTS == ts(1, 0) and
          write.hasOverlappedRollback)),
      assert(hasRollback(result.engine, 1, ts(2, 0))),
      assert(committedWriteFor(result.engine, 1, ts(1, 0)).size() == 1)
    }
  }

  run unprotectedRollbackCollapseTest = {
    val initial = initialState(smokeConfig)
    val firstRequest = requestFor(CleanupRpc, 1, 1, ts(1, 0))
    val first = applyResult(
      initial,
      executeRequest(smokeConfig, initial, firstRequest)
    )
    val secondRequest = requestFor(CleanupRpc, 2, 1, ts(2, 0))
    val second = executeRequest(smokeConfig, first, secondRequest)
    all {
      assert(not(hasRollback(second.engine, 1, ts(1, 0)))),
      assert(hasRollback(second.engine, 1, ts(2, 0))),
      assert(second.engine.writes.exists(write =>
        write.key == 1 and
          write.startTS == ts(2, 0) and
          write.kind == RollbackWriteKind and
          not(write.rollbackProtected)))
    }
  }

  run asyncCommitPreservesMismatchingProtectedRollbackTest = {
    val initial = initialState(smokeConfig)
    val asyncLock = emptyLock(1, 1)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", ts(1, 0))
      .with("kind", PrewriteLockKind)
      .with("mutation", putMutation(10))
      .with("minCommitTS", ts(2, 0))
      .with("useAsyncCommit", true)
    val locked = initial.with(
      "engine",
      putLock(initial.engine, asyncLock)
    )
    val cleanup = requestFor(CleanupRpc, 2, 1, ts(3, 0))
      .with("protectRollback", true)
    val rolledBack = applyResult(
      locked,
      executeRequest(smokeConfig, locked, cleanup)
    )
    val markedLock = holderRecord(rolledBack.engine, 1, 1)
    val committed = commitOne(rolledBack.engine, 1, 1, ts(3, 0))
    val collision = committed.writes.filter(write =>
      write.key == 1 and write.commitTS == ts(3, 0))
    all {
      assert(markedLock.rollbackTS.contains(ts(3, 0))),
      assert(collision.size() == 1),
      assert(collision.exists(write =>
        write.kind == PutWriteKind and write.hasOverlappedRollback)),
      assert(hasRollback(committed, 1, ts(3, 0))),
      assert(not(hasActiveLock(committed, 1, 1)))
    }
  }

  run checkTxnStatusPrimaryMismatchTest = {
    val initial = initialState(smokeConfig)
    val secondaryLock = emptyLock(1, 1)
      .with("active", true)
      .with("primary", 2)
      .with("startTS", ts(1, 0))
      .with("ttl", 2)
      .with("kind", PrewriteLockKind)
      .with("mutation", putMutation(10))
    val locked = initial.with(
      "engine",
      putLock(initial.engine, secondaryLock)
    )
    val verified = requestFor(CheckTxnStatusRpc, 1, 1, ts(1, 0))
      .with("currentTS", ts(1, 1))
      .with("verifyIsPrimary", true)
      .with("rollbackIfNotExist", true)
    val mismatch = executeRequest(smokeConfig, locked, verified)
    val legacy = executeRequest(
      smokeConfig,
      locked,
      verified.with("verifyIsPrimary", false)
    )
    val pessimistic = secondaryLock.with("kind", PessimisticLockKind)
    val invalidState = initial.with(
      "engine",
      putLock(initial.engine, pessimistic)
    )
    val invalid = executeRequest(smokeConfig, invalidState, verified)
    all {
      assert(mismatch.response.outcome == OutcomePrimaryMismatch),
      assert(mismatch.response.lockPrimary == 2),
      assert(mismatch.response.lockStartTS == ts(1, 0)),
      assert(mismatch.engine == locked.engine),
      assert(legacy.response.outcome == OutcomeTtlAlive),
      assert(invalid.response.outcome == OutcomeTxnNotFound),
      assert(invalid.response.status == StatusRolledBack),
      assert(not(hasActiveLock(invalid.engine, 1, 1))),
      assert(hasRollback(invalid.engine, 1, ts(1, 0)))
    }
  }

  run recreatedCommittedLockDetectorTest = {
    val initial = initialState(smokeConfig)
    val committed = committedState(
      initial,
      1,
      ts(1, 0),
      ts(3, 0),
      10
    )
    val staleLock = emptyLock(1, 1)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", ts(1, 0))
      .with("kind", PrewriteLockKind)
      .with("mutation", putMutation(10))
    val faulty = committed.with(
      "engine",
      putLock(committed.engine, staleLock)
    )
    all {
      assert(noRecreatedCommittedLock(smokeConfig, committed)),
      assert(not(noRecreatedCommittedLock(smokeConfig, faulty)))
    }
  }

  run committedWriteIntentDetectorTest = {
    val request = prewriteRequest(1, 1, ts(1, 0), putMutation(10))
    val client = emptyClient(smokeConfig)
      .with("phase", ActiveClient)
      .with("startTS", ts(1, 0))
      .with(
        "mutations",
        emptyClient(smokeConfig).mutations.set(1, putMutation(20))
      )
    val initial = initialState(smokeConfig)
    val begun = initial
      .with("clients", initial.clients.set(1, client))
      .with("attemptRequests", initial.attemptRequests.set(1, request))
      .with("usedAttempts", Set(1))
      .with(
        "history",
        [
          beginEvent(1, ts(1, 0), 1),
          rpcEvent(RpcExecuteEvent, request, OutcomeOk).with("attemptId", 1)
        ]
      )
    val correct = committedState(begun, 1, ts(1, 0), ts(3, 0), 10)
    val wrong = committedState(begun, 1, ts(1, 0), ts(3, 0), 20)
    all {
      assert(committedWritesMatchIntent(smokeConfig, correct)),
      assert(not(committedWritesMatchIntent(smokeConfig, wrong)))
    }
  }

  run staleForcedPessimisticLockUsesMvccStatusTest = {
    val committed = committedState(
      initialState(smokeConfig),
      1,
      ts(1, 0),
      ts(3, 0),
      10
    )
    val forced = emptyLock(1, 1)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", ts(1, 0))
      .with("ttl", 2)
      .with("kind", PessimisticLockKind)
      .with("lockedWithConflict", true)
    val stale = committed.with(
      "engine",
      putLock(committed.engine, forced)
    )
    val request = requestFor(CheckTxnStatusRpc, 1, 1, ts(1, 0))
      .with("currentTS", ts(1, 1))
      .with("verifyIsPrimary", true)
      .with("rollbackIfNotExist", true)
    val result = executeRequest(smokeConfig, stale, request)
    val ordinary = executeRequest(
      smokeConfig,
      stale.with(
        "engine",
        putLock(committed.engine, forced.with("lockedWithConflict", false))
      ),
      request
    )
    all {
      assert(result.response.status == StatusCommitted),
      assert(result.response.commitTS == ts(3, 0)),
      assert(result.response.released == Set(1)),
      assert(not(hasActiveLock(result.engine, 1, 1))),
      assert(ordinary.response.status == StatusLocked),
      assert(hasActiveLock(ordinary.engine, 1, 1))
    }
  }

  run ghostDecisionCannotShortCircuitPrewriteTest = {
    val initial = initialState(smokeConfig)
      .with(
        "decisions",
        initialState(smokeConfig).decisions.set(
          1,
          CommittedDecision(ts(3, 0))
        )
      )
    val request = prewriteRequest(1, 2, ts(1, 0), putMutation(20))
      .with("primary", 1)
    val result = executeRequest(smokeConfig, initial, request)
    all {
      assert(result.response.outcome == OutcomeOk),
      assert(hasActiveLock(result.engine, 2, 1)),
      assert(committedWriteFor(result.engine, 2, ts(1, 0)).size() == 0)
    }
  }

  run ghostDecisionCannotCommitMissingLockTest = {
    val initial = initialState(smokeConfig)
      .with(
        "decisions",
        initialState(smokeConfig).decisions.set(
          1,
          CommittedDecision(ts(3, 0))
        )
      )
    val request = requestFor(CommitRpc, 1, 2, ts(1, 0))
      .with("primary", 1)
      .with("commitTS", ts(3, 0))
    val result = executeRequest(smokeConfig, initial, request)
    all {
      assert(result.response.outcome == OutcomeTxnNotFound),
      assert(committedWriteFor(result.engine, 2, ts(1, 0)).size() == 0),
      assert(not(hasActiveLock(result.engine, 2, 1)))
    }
  }

  run ghostDecisionCannotCommitResolveRequestTest = {
    val lock = emptyLock(2, 1)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", ts(1, 0))
      .with("kind", PrewriteLockKind)
      .with("mutation", putMutation(20))
    val initial = initialState(smokeConfig)
    val stale = initial
      .with("engine", putLock(initial.engine, lock))
      .with(
        "decisions",
        initial.decisions.set(1, CommittedDecision(ts(3, 0)))
      )
    val request = requestFor(ResolveLockRpc, 1, 2, ts(1, 0))
      .with("primary", 1)
      .with("commitTS", zeroTS)
    val result = executeRequest(smokeConfig, stale, request)
    all {
      assert(result.response.outcome == OutcomeOk),
      assert(hasRollback(result.engine, 2, ts(1, 0))),
      assert(committedWriteFor(result.engine, 2, ts(1, 0)).size() == 0),
      assert(not(hasActiveLock(result.engine, 2, 1)))
    }
  }

  run settledBlockerStillWaitsTest = {
    val blocker = emptyLock(1, 1)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", ts(1, 0))
      .with("kind", PessimisticLockKind)
    val initial = initialState(smokeConfig)
    val stale = initial
      .with("engine", putLock(initial.engine, blocker))
      .with("decisions", initial.decisions.set(1, RolledBackDecision))
    val request = prewriteRequest(2, 1, ts(2, 0), putMutation(20))
      .with("kind", PessimisticLockRpc)
      .with("forUpdateTS", ts(2, 1))
      .with("waitTimeout", 1)
    val result = executeRequest(smokeConfig, stale, request)
    all {
      assert(result.response.outcome == OutcomeWait),
      assert(result.waits.exists(wait =>
        wait.waiter == 2 and wait.holder == 1 and wait.key == 1))
    }
  }

  run committedMutationCompletenessDetectorTest = {
    val base = requestFor(PrewriteRpc, 1, 1, ts(1, 0))
    val request = base
      .with("keys", Set(1, 2))
      .with(
        "mutations",
        base.mutations
          .set(1, putMutation(10))
          .set(2, putMutation(20))
      )
    val client = emptyClient(smokeConfig)
      .with("phase", CommittedClient)
      .with("startTS", ts(1, 0))
      .with("commitTS", ts(3, 0))
      .with("commitReturned", true)
    val initial = initialState(smokeConfig)
    val observed = initial
      .with("clients", initial.clients.set(1, client))
      .with(
        "decisions",
        initial.decisions.set(1, CommittedDecision(ts(3, 0)))
      )
      .with("attemptRequests", initial.attemptRequests.set(1, request))
      .with("usedAttempts", Set(1))
      .with(
        "history",
        [
          beginEvent(1, ts(1, 0), 1),
          rpcEvent(RpcExecuteEvent, request, OutcomeOk).with("attemptId", 1)
        ]
      )
    val partial = committedState(observed, 1, ts(1, 0), ts(3, 0), 10)
    val pendingLock = emptyLock(2, 1)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", ts(1, 0))
      .with("kind", PrewriteLockKind)
      .with("mutation", putMutation(20))
    val inProgress = partial.with(
      "engine",
      putLock(partial.engine, pendingLock)
    )
    val complete = committedState(partial, 2, ts(1, 0), ts(3, 0), 20)
    all {
      assert(not(committedDecisionCoversAcceptedMutations(
        smokeConfig,
        partial
      ))),
      assert(committedDecisionCoversAcceptedMutations(
        smokeConfig,
        inProgress
      )),
      assert(committedDecisionCoversAcceptedMutations(
        smokeConfig,
        complete
      ))
    }
  }

}
