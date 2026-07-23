module coordinatorTests {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import engine.* from "./engine"
  import history.* from "./history"
  import constructors.* from "./constructors"
  import mvcc.writeFromMutation from "./mvcc"
  import mvcc.executeSnapshotRead from "./mvcc"
  import coordinator.beginTransaction from "./coordinator"
  import coordinator.beginRead from "./coordinator"
  import coordinator.handleReadResponse from "./coordinator"
  import coordinator.readKeysForShape from "./coordinator"
  import properties.committedVersionReads from "./properties"
  import coordinator.requestCanRetry from "./coordinator"
  import coordinator.prewriteRequestFor from "./coordinator"
  import coordinator.checkSecondaryLocksRequestFor from "./coordinator"
  import coordinator.handleSecondaryStatusResponse from "./coordinator"
  import coordinator.handleStatusResponse from "./coordinator"
  import coordinator.observedRecoveryDecision from "./coordinator"
  import coordinator.sharedLockPrimaryValid from "./coordinator"
  import coordinator.recoveryScanKeys from "./coordinator"
  import coordinator.resolveLockRequestFor from "./coordinator"
  import coordinator.handleResolveResponse from "./coordinator"
  import smoke.smokeConfig from "./profiles/smoke"
  import core(CONFIG = smokeConfig).* from "./core"

  pure def putMutation(value: int): MutationSpec =
    emptyMutation
      .with("operation", PutMutationOp)
      .with("value", PresentValue(value))

  pure val lockMutation: MutationSpec =
    emptyMutation.with("operation", LockMutationOp)

  pure val checkNotExistsMutation: MutationSpec =
    emptyMutation
      .with("operation", CheckNotExistsMutationOp)
      .with("constraint", DeferredConstraint)

  action deliverRequestByMessage(messageId: int): bool = {
    nondet envelope = state.network
      .filter(candidate =>
        candidate.messageId == messageId and
          candidate.direction == RequestDirection)
      .oneOf()
    networkDeliverRequest(envelope)
  }

  action executeRequestByMessage(messageId: int): bool = {
    nondet envelope = state.serverInbox
      .filter(candidate => candidate.messageId == messageId)
      .oneOf()
    serverExecuteMessage(envelope)
  }

  action deliverResponseByMessage(messageId: int): bool = {
    nondet envelope = state.network
      .filter(candidate =>
        candidate.messageId == messageId and
          candidate.direction == ResponseDirection)
      .oneOf()
    networkDeliverResponse(envelope)
  }

  action handleResponseByMessage(messageId: int): bool = {
    nondet envelope = state.clientInbox
      .filter(candidate => candidate.messageId == messageId)
      .oneOf()
    clientHandleResponse(envelope)
  }

  action ignoreResponseByMessage(messageId: int): bool = {
    nondet envelope = state.clientInbox
      .filter(candidate => candidate.messageId == messageId)
      .oneOf()
    clientIgnoreAcceptedResponse(envelope)
  }

  action loseResponseByMessage(messageId: int): bool = {
    nondet envelope = state.network
      .filter(candidate =>
        candidate.messageId == messageId and
          candidate.direction == ResponseDirection)
      .oneOf()
    networkLose(envelope)
  }

  action duplicateRequest(
    oldMessageId: int,
    newMessageId: int,
    copyIndex: int
  ): bool = {
    nondet envelope = state.network
      .filter(candidate =>
        candidate.messageId == oldMessageId and
          candidate.direction == RequestDirection)
      .oneOf()
    networkDuplicate(envelope, newMessageId, copyIndex)
  }

  action forceMaxCommitTS(txn: int, maxCommitTS: Timestamp): bool = {
    val client = state.clients.get(txn).with("maxCommitTS", maxCommitTS)
    state' = state.with("clients", state.clients.set(txn, client))
  }

  action detectDeadlockFor(waiter: int): bool = {
    nondet wait = state.waits
      .filter(candidate => candidate.waiter == waiter)
      .oneOf()
    detectDeadlock(wait)
  }

  action wakeWaiterFor(waiter: int): bool = {
    nondet wait = state.waits
      .filter(candidate => candidate.waiter == waiter)
      .oneOf()
    wakeLockWaiter(wait)
  }

  action expireWaitFor(waiter: int): bool = {
    nondet wait = state.waits
      .filter(candidate => candidate.waiter == waiter)
      .oneOf()
    expireWait(wait)
  }

  run normalTwoRegionCoordinatorTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userAddMutation(1, 2, putMutation(20)))
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendPrewrite(1, 2, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 2, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then({
      val client = state.clients.get(1)
      all {
      assert(client.phase == CommittedClient),
      assert(client.commitReturned),
      assert(client.committed == Set(1, 2)),
      assert(state.decisions.get(1) == CommittedDecision(client.commitTS)),
      assert(visibleValue(state.engine, 1, client.commitTS) == PresentValue(10)),
      assert(visibleValue(state.engine, 2, client.commitTS) == PresentValue(20)),
      assert(coreWellFormed),
      state' = state
      }
    })

  run checkNotExistsDoesNotBecomePrimaryTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 2, checkNotExistsMutation))
    .then(all {
      assert(state.clients.get(1).primary == 2),
      state' = state
    })
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(all {
      assert(state.clients.get(1).primary == 1),
      state' = state
    })
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendPrewrite(1, 2, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then({
      val client = state.clients.get(1)
      all {
        assert(client.phase == CommittedClient),
        assert(client.committed == Set(1)),
        assert(state.engine.writes.forall(write => write.key != 2)),
        assert(state.decisions.get(1) == CommittedDecision(client.commitTS)),
        assert(coreWellFormed),
        state' = state
      }
    })

  run lostResponseRetryTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(loseResponseByMessage(1))
    .then(clientRetryAttempt(1, 2, 2))
    .then(deliverRequestByMessage(2))
    .then(executeRequestByMessage(2))
    .then(deliverResponseByMessage(2))
    .then(handleResponseByMessage(2))
    .then(clientSendCommit(1, 1, 1, 3))
    .then(all {
      assert(state.acceptedAttempts.contains(1)),
      assert(state.acceptedAttempts.contains(2)),
      assert(state.clients.get(1).retries == 1),
      assert(state.attemptRetryCounts.get(2) == 1),
      assert(state.attemptRetryCounts.get(3) == 0),
      assert(requestCanRetry(
        smokeConfig.with("maxRetries", 1),
        state,
        3
      )),
      assert(state.clients.get(1).prewritten == Set(1)),
      assert(hasActiveLock(state.engine, 1, 1)),
      assert(coreWellFormed),
      state' = state
    })

  run duplicateAttemptDeduplicationTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(duplicateRequest(1, 2, 1))
    .then(deliverRequestByMessage(1))
    .then(deliverRequestByMessage(2))
    .then(executeRequestByMessage(1))
    .then(executeRequestByMessage(2))
    .then(deliverResponseByMessage(1))
    .then(deliverResponseByMessage(2))
    .then(handleResponseByMessage(1))
    .then(ignoreResponseByMessage(2))
    .then(all {
      assert(state.acceptedAttempts == Set(1)),
      assert(state.clientInbox.size() == 0),
      assert(state.clients.get(1).prewritten == Set(1)),
      assert(state.engine.locks.get(1).holders == Set(1)),
      assert(coreWellFormed),
      state' = state
    })

  run asyncCommitFallbackTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userRequestCommit(1, RequestAsyncCommit))
    .then(forceMaxCommitTS(1, { physical: 0, logical: 1 }))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then({
      val client = state.clients.get(1)
      all {
      assert(client.mode == NormalCommitMode),
      assert(client.fallback == CommitTsFallback),
      assert(client.phase == CommittingPrimaryClient),
      assert(client.prewritten == Set(1)),
      assert(hasActiveLock(state.engine, 1, 1)),
      assert(not(holderRecord(state.engine, 1, 1).useAsyncCommit)),
      assert(coreWellFormed),
      state' = state
      }
    })

  run undeterminedPrimaryRecoveryTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 1, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(loseResponseByMessage(1))
    .then(clientAbandonAttempt(2))
    .then(clientCrash(1))
    .then(userBeginTransaction(2, false, false, false, false, false, false))
    .then(clientBeginRecovery(
      2, 1, 1, 1, { physical: 0, logical: 1 }
    ))
    .then(clientSendCheckTxnStatus(2, 1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendResolveLock(2, 1, 1, false, false, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendResolveLock(2, 1, 2, false, false, 1, 5))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then({
      val owner = state.clients.get(1)
      all {
      assert(owner.crashed),
      assert(owner.undetermined),
      assert(state.decisions.get(1) == CommittedDecision(owner.commitTS)),
      assert(state.clients.get(2).resolvedLocks.contains(1)),
      assert(state.clients.get(2).phase == ActiveClient),
      assert(visibleValue(state.engine, 1, owner.commitTS) == PresentValue(10)),
      assert(coreWellFormed),
      state' = state
      }
    })

  run pessimisticDeadlockTest = init
    .then(userBeginTransaction(1, true, false, false, true, true, false))
    .then(userBeginTransaction(2, true, false, false, true, true, false))
    .then(clientBeginPessimisticLock(
      1,
      1,
      putMutation(10),
      2,
      false,
      false,
      false,
      1,
      1
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientBeginPessimisticLock(
      2,
      2,
      putMutation(20),
      2,
      false,
      false,
      false,
      1,
      2
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(advancePhysicalTime(1))
    .then(clientBeginPessimisticLock(
      1,
      2,
      putMutation(10),
      2,
      false,
      false,
      false,
      1,
      3
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientBeginPessimisticLock(
      2,
      1,
      putMutation(20),
      2,
      false,
      false,
      false,
      1,
      4
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(detectDeadlockFor(2))
    .then(all {
      assert(state.clients.get(2).phase == RollingBackPessimisticClient),
      assert(state.waits.forall(wait => wait.waiter != 2)),
      assert(state.waits.exists(wait => wait.waiter == 1 and wait.holder == 2)),
      assert(coreWellFormed),
      state' = state
    })

  run pipelinedFlushCommitTest = init
    .then(userBeginTransaction(1, false, false, true, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userFlushPipelined(1))
    .then(clientSendFlush(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientBroadcastPipelinedMinCommitTS(1))
    .then(userAddMutation(1, 1, putMutation(20)))
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendFlush(1, 1, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).phase == CommittedClient),
      assert(state.clients.get(1).flushGeneration == 2),
      assert(state.clients.get(1).dirtyKeys.size() == 0),
      assert(state.clients.get(1).retries == 0),
      assert(state.decisions.get(1) ==
        CommittedDecision(state.clients.get(1).commitTS)),
      assert(visibleValue(
        state.engine,
        1,
        state.clients.get(1).commitTS
      ) == PresentValue(20)),
      assert(coreWellFormed),
      state' = state
    })

  run pipelinedFlushFailureRollbackTest = init
    .then(userBeginTransaction(1, false, false, true, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userBeginTransaction(2, false, false, false, false, false, false))
    .then(userAddMutation(2, 1, putMutation(20)))
    .then(userRequestCommit(2, RequestNormalCommit))
    .then(clientSendPrewrite(2, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(2, 1, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendFlush(1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCleanup(1, 1, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).phase == AbortedClient),
      assert(state.clients.get(1).mustRollback),
      assert(state.decisions.get(1) == RolledBackDecision),
      assert(state.decisions.get(2) ==
        CommittedDecision(state.clients.get(2).commitTS)),
      assert(hasRollback(state.engine, 1, state.clients.get(1).startTS)),
      assert(coreWellFormed),
      state' = state
    })

  run largeTransactionLifetimeTest = init
    .then(userBeginTransaction(1, true, true, false, false, false, false))
    .then(clientBeginPessimisticLock(
      1,
      1,
      putMutation(10),
      smokeConfig.maxTTL,
      false,
      false,
      false,
      1,
      1
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendHeartbeat(1, smokeConfig.maxTTL, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(advancePhysicalTime(4))
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendPrewrite(1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCleanup(1, 1, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).large),
      assert(state.clients.get(1).ttl == smokeConfig.maxTTL),
      assert(state.clients.get(1).heartbeatCount == 1),
      assert(state.clients.get(1).phase == AbortedClient),
      assert(state.clients.get(1).mustRollback),
      assert(state.decisions.get(1) == RolledBackDecision),
      assert(not(hasActiveLock(state.engine, 1, 1))),
      assert(coreWellFormed),
      state' = state
    })


  run largeTransactionAdvancedModeFallbackTest = init
    .then(userBeginTransaction(1, false, true, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userRequestCommit(1, RequestAsyncCommit))
    .then(userBeginTransaction(2, false, true, false, false, false, false))
    .then(userAddMutation(2, 2, putMutation(20)))
    .then(userRequestCommit(2, RequestOnePhaseCommit))
    .then(all {
      assert(state.clients.get(1).mode == NormalCommitMode),
      assert(state.clients.get(1).fallback == ProtocolFallback),
      assert(state.clients.get(2).mode == NormalCommitMode),
      assert(state.clients.get(2).fallback == ProtocolFallback),
      assert(coreWellFormed),
      state' = state
    })
  run sharedPessimisticLockLifecycleTest = init
    .then(userBeginTransaction(1, true, false, false, false, false, true))
    .then(clientBeginPessimisticLock(
      1,
      2,
      putMutation(10),
      2,
      false,
      false,
      false,
      1,
      1
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientBeginPessimisticLock(
      1,
      1,
      lockMutation,
      2,
      false,
      false,
      false,
      1,
      2
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).primaryEstablished),
      assert(state.clients.get(1).primary == 2),
      assert(holderRecord(state.engine, 1, 1).mode == SharedLockMode),
      assert(holderRecord(state.engine, 2, 1).mode == ExclusiveLockMode),
      state' = state
    })
    .then(userRequestRollback(1))
    .then(clientSendCleanup(1, 2, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCleanup(1, 1, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).phase == AbortedClient),
      assert(state.decisions.get(1) == RolledBackDecision),
      assert(not(hasActiveLock(state.engine, 1, 1))),
      assert(not(hasActiveLock(state.engine, 2, 1))),
      assert(coreWellFormed),
      state' = state
    })

  run sharedOnlyCommitIsRejectedTest = init
    .then(userBeginTransaction(1, true, false, false, false, false, true))
    .then(all {
      assert(not(sharedLockPrimaryValid(
        state.clients.get(1),
        lockMutation
      ))),
      assert(not(state.clients.get(1).primaryEstablished)),
      assert(coreWellFormed),
      state' = state
    })

  run onePhaseCommitCoordinatorTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userRequestCommit(1, RequestOnePhaseCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).mode == OnePhaseCommitMode),
      assert(state.clients.get(1).phase == CommittedClient),
      assert(state.clients.get(1).commitReturned),
      assert(state.decisions.get(1) ==
        CommittedDecision(state.clients.get(1).commitTS)),
      assert(not(hasActiveLock(state.engine, 1, 1))),
      assert(visibleValue(
        state.engine,
        1,
        state.clients.get(1).commitTS
      ) == PresentValue(10)),
      assert(coreWellFormed),
      state' = state
    })

  run onePhaseCommitUncertaintyRecoveryTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userRequestCommit(1, RequestOnePhaseCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(loseResponseByMessage(1))
    .then(clientAbandonAttempt(1))
    .then(clientCrash(1))
    .then(userBeginTransaction(2, false, false, false, false, false, false))
    .then(clientBeginRecovery(
      2, 1, 1, 1, { physical: 0, logical: 1 }
    ))
    .then(clientSendCheckTxnStatus(2, 1, 1, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendResolveLock(2, 1, 1, false, false, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendResolveLock(2, 1, 2, false, false, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).undetermined),
      assert(state.clients.get(1).crashed),
      assert(match state.decisions.get(1) {
        | CommittedDecision(commitTS) =>
            visibleValue(state.engine, 1, commitTS) == PresentValue(10)
        | RolledBackDecision => false
        | UndecidedDecision => false
      }),
      assert(coreWellFormed),
      state' = state
    })

  run onePhaseCommitRetryDiscoversCommitTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userRequestCommit(1, RequestOnePhaseCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(loseResponseByMessage(1))
    .then(clientRetryAttempt(1, 2, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).phase == CommittedClient),
      assert(state.clients.get(1).commitReturned),
      assert(state.decisions.get(1) ==
        CommittedDecision(state.clients.get(1).commitTS)),
      assert(visibleValue(
        state.engine,
        1,
        state.clients.get(1).commitTS
      ) == PresentValue(10)),
      assert(coreWellFormed),
      state' = state
    })

  run singleKeyAsyncCommitRecoveryTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userRequestCommit(1, RequestAsyncCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(loseResponseByMessage(1))
    .then(clientAbandonAttempt(1))
    .then(clientCrash(1))
    .then(advancePhysicalTime(2))
    .then(userBeginTransaction(2, false, false, false, false, false, false))
    .then(clientBeginRecovery(
      2, 1, 1, 1, { physical: 0, logical: 1 }
    ))
    .then(clientSendCheckTxnStatus(2, 1, 1, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendResolveLock(2, 1, 1, false, false, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(match state.decisions.get(1) {
        | CommittedDecision(commitTS) =>
            visibleValue(state.engine, 1, commitTS) == PresentValue(10)
        | RolledBackDecision => false
        | UndecidedDecision => false
      }),
      assert(state.clients.get(2).resolvedLocks.contains(1)),
      assert(not(hasActiveLock(state.engine, 1, 1))),
      assert(coreWellFormed),
      state' = state
    })

  run asyncCommitSecondaryRecoveryTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userAddMutation(1, 2, putMutation(20)))
    .then(userRequestCommit(1, RequestAsyncCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendPrewrite(1, 2, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(loseResponseByMessage(1))
    .then(clientAbandonAttempt(2))
    .then(clientCrash(1))
    .then(advancePhysicalTime(3))
    .then(userBeginTransaction(2, false, false, false, false, false, false))
    .then(clientBeginRecovery(
      2, 1, 1, 1, { physical: 0, logical: 1 }
    ))
    .then(clientSendCheckTxnStatus(2, 1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(2).recoveryAsyncCommitAllowed),
      assert(state.decisions.get(1) == UndecidedDecision),
      state' = state
    })
    .then(clientSendCheckSecondaryLocks(2, 1, 2, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.decisions.get(1) == UndecidedDecision),
      state' = state
    })
    .then(clientSendResolveLock(2, 1, 1, false, false, 1, 5))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendResolveLock(2, 1, 2, false, false, 1, 6))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(match state.decisions.get(1) {
      | CommittedDecision(commitTS) =>
          visibleValue(state.engine, 1, commitTS) == PresentValue(10) and
            visibleValue(state.engine, 2, commitTS) == PresentValue(20)
      | RolledBackDecision => false
      | UndecidedDecision => false
      }),
      assert(state.clients.get(2).resolvedLocks.contains(1)),
      assert(not(hasActiveLock(state.engine, 1, 1))),
      assert(not(hasActiveLock(state.engine, 2, 1))),
      assert(coreWellFormed),
      state' = state
    })

  run asyncCommitBackgroundCommitTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userAddMutation(1, 2, putMutation(20)))
    .then(userRequestCommit(1, RequestAsyncCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendPrewrite(1, 2, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 2, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 1, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then({
      val client = state.clients.get(1)
      all {
        assert(client.mode == AsyncCommitMode),
        assert(client.phase == CommittedClient),
        assert(client.commitReturned),
        assert(client.committed == Set(1, 2)),
        assert(state.engine.writes.exists(write =>
          write.key == 1 and write.startTS == client.startTS)),
        assert(state.engine.writes.exists(write =>
          write.key == 2 and write.startTS == client.startTS)),
        assert(not(hasActiveLock(state.engine, 1, 1))),
        assert(not(hasActiveLock(state.engine, 2, 1))),
        assert(coreWellFormed),
        state' = state
      }
    })


  run asyncCommitAccumulatesRegionMinCommitTSTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userAddMutation(1, 2, putMutation(20)))
    .then(userRequestCommit(1, RequestAsyncCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(clientSendPrewrite(1, 2, 2, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(advancePhysicalTime(2))
    .then(deliverRequestByMessage(2))
    .then(executeRequestByMessage(2))
    .then(deliverResponseByMessage(2))
    .then(handleResponseByMessage(2))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).phase == CommittingPrimaryClient),
      assert(state.clients.get(1).mode == NormalCommitMode),
      assert(state.clients.get(1).fallback == CommitTsFallback),
      assert(state.clients.get(1).maxCommitTS ==
        { physical: 1, logical: smokeConfig.maxLogicalTime }),
      state' = state
    })
    .then(clientSendCommit(1, 1, 1, 5))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 2, 1, 6))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).phase == CommittedClient),
      assert(timestampGT(
        state.clients.get(1).commitTS,
        state.clients.get(1).maxCommitTS
      )),
      assert(state.engine.writes.exists(write =>
        write.key == 1 and
          write.startTS == state.clients.get(1).startTS and
          write.commitTS == state.clients.get(1).commitTS)),
      assert(state.engine.writes.exists(write =>
        write.key == 2 and
          write.startTS == state.clients.get(1).startTS and
          write.commitTS == state.clients.get(1).commitTS)),
      assert(coreWellFormed),
      state' = state
    })
  run fairLockWakeTest = init
    .then(userBeginTransaction(1, true, false, false, false, true, false))
    .then(userBeginTransaction(2, true, false, false, false, true, false))
    .then(clientBeginPessimisticLock(
      1,
      1,
      lockMutation,
      2,
      false,
      false,
      false,
      1,
      1
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientBeginPessimisticLock(
      2,
      1,
      lockMutation,
      2,
      false,
      false,
      false,
      1,
      2
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(userRequestRollback(1))
    .then(clientSendCleanup(1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(wakeWaiterFor(2))
    .then(clientRetryOperation(2, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(2).phase == ActiveClient),
      assert(state.clients.get(2).pessimisticLocked.contains(1)),
      assert(not(state.operationRetriesPending.contains(2))),
      assert(state.waits.size() == 0),
      assert(state.engine.locks.get(1).waitQueue.length() == 0),
      assert(coreWellFormed),
      state' = state
    })

  run pipelinedCheckOnlyCommitTest = init
    .then(userBeginTransaction(1, false, false, true, false, false, false))
    .then(userAddMutation(1, 1, checkNotExistsMutation))
    .then(userFlushPipelined(1))
    .then(clientSendFlush(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(all {
      assert(state.clients.get(1).phase == CommittedClient),
      assert(state.clients.get(1).commitReturned),
      assert(state.decisions.get(1) ==
        CommittedDecision(state.clients.get(1).commitTS)),
      assert(not(hasActiveLock(state.engine, 1, 1))),
      assert(coreWellFormed),
      state' = state
    })

  run pessimisticWaitTimeoutTest = init
    .then(userBeginTransaction(1, true, false, false, false, false, false))
    .then(userBeginTransaction(2, true, false, false, false, false, false))
    .then(clientBeginPessimisticLock(
      1,
      1,
      lockMutation,
      1,
      false,
      false,
      false,
      1,
      1
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientBeginPessimisticLock(
      2,
      1,
      lockMutation,
      1,
      false,
      false,
      false,
      1,
      2
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(advancePhysicalTime(1))
    .then(expireWaitFor(2))
    .then(all {
      assert(state.clients.get(2).phase == ResolvingClient),
      assert(state.clients.get(2).lockingTimedOut),
      assert(state.waits.size() == 0),
      assert(state.engine.locks.get(1).waitQueue.length() == 0),
      state' = state
    })
    .then(clientSendCheckTxnStatus(2, 1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(2).phase == RollingBackPessimisticClient),
      state' = state
    })
    .then(clientSendCleanup(2, 1, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(2).phase == ActiveClient),
      assert(not(state.clients.get(2).lockingTimedOut)),
      assert(state.engine.locks.get(1).holders == Set(1)),
      assert(coreWellFormed),
      state' = state
    })

  run aggressiveLockPrewriteMetadataTest = init
    .then(userBeginTransaction(1, true, false, false, true, false, false))
    .then(advancePhysicalTime(2))
    .then(all {
      val write = writeFromMutation(
        1,
        { physical: 1, logical: 0 },
        { physical: 2, logical: 0 },
        putMutation(10)
      )
      state' = state.with(
        "engine",
        state.engine.with("writes", state.engine.writes.union(Set(write)))
      )
    })
    .then(clientBeginPessimisticLock(
      1,
      1,
      putMutation(20),
      0,
      true,
      false,
      true,
      1,
      1
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).forUpdateTS == { physical: 2, logical: 0 }),
      assert(state.clients.get(1).maxLockedWithConflictTS ==
        { physical: 2, logical: 0 }),
      assert(state.clients.get(1).forUpdateTSChecks.get(1) ==
        { physical: 2, logical: 0 }),
      assert(state.clients.get(1).pessimisticLocked.contains(1)),
      assert(state.clients.get(1).lastRead == PresentValue(10)),
      assert(holderRecord(state.engine, 1, 1).forUpdateTS ==
        { physical: 2, logical: 0 }),
      state' = state
    })
    .then(all {
      val write = writeFromMutation(
        2,
        { physical: 2, logical: 0 },
        { physical: 2, logical: 1 },
        putMutation(20)
      )
      state' = state.with(
        "engine",
        state.engine.with("writes", state.engine.writes.union(Set(write)))
      )
    })
    .then(clientBeginPessimisticLock(
      1,
      2,
      putMutation(20),
      0,
      true,
      false,
      true,
      1,
      2
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).forUpdateTSChecks.get(1) ==
        { physical: 2, logical: 0 }),
      assert(state.clients.get(1).forUpdateTSChecks.get(2) ==
        { physical: 2, logical: 1 }),
      assert(state.clients.get(1).maxLockedWithConflictTS ==
        { physical: 2, logical: 1 }),
      assert(holderRecord(state.engine, 1, 1).forUpdateTS ==
        { physical: 2, logical: 0 }),
      assert(holderRecord(state.engine, 2, 1).forUpdateTS ==
        { physical: 2, logical: 1 }),
      state' = state
    })
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendPrewrite(1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendPrewrite(1, 2, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).phase == CommittingPrimaryClient),
      assert(holderRecord(state.engine, 1, 1).kind == PrewriteLockKind),
      assert(holderRecord(state.engine, 1, 1).forUpdateTS ==
        { physical: 2, logical: 1 }),
      assert(holderRecord(state.engine, 2, 1).kind == PrewriteLockKind),
      assert(holderRecord(state.engine, 2, 1).forUpdateTS ==
        { physical: 2, logical: 1 }),
      assert(coreWellFormed),
      state' = state
    })



  run asyncRecoveryAggregatesSecondaryRegionsTest = {
    val config = smokeConfig
      .with("keys", Set(1, 2, 3))
      .with("regions", Set(1, 2, 3))
      .with("keyRegions", Map((1, 1), (2, 2), (3, 3)))
    val initial = initialState(config)
    val target = initial.clients.get(1)
      .with("phase", PrewritingClient)
      .with("startTS", { physical: 0, logical: 1 })
      .with("readTS", { physical: 0, logical: 1 })
      .with("primary", 1)
      .with("mode", AsyncCommitMode)
      .with(
        "mutations",
        initial.clients.get(1).mutations
          .set(1, putMutation(10))
          .set(2, putMutation(10))
          .set(3, putMutation(10))
      )
    val caller = initial.clients.get(2)
      .with("phase", ResolvingClient)
      .with("startTS", { physical: 0, logical: 2 })
      .with("readTS", { physical: 0, logical: 2 })
      .with("recoveryTargetTxn", 1)
    val prepared = initial
      .with("clients", initial.clients.set(1, target).set(2, caller))
    val request2 = checkSecondaryLocksRequestFor(config, prepared, 2, 1, 2)
    val response2 = emptyResponse(config)
      .with("request", request2)
      .with("outcome", OutcomeTtlAlive)
      .with("status", StatusLocked)
      .with("minCommitTS", { physical: 0, logical: 2 })
    val primaryRequest = emptyRequest(config)
      .with("kind", CheckTxnStatusRpc)
      .with("txn", 1)
      .with("callerTxn", 2)
      .with("region", 1)
      .with("keys", Set(1))
      .with("primary", 1)
      .with("startTS", { physical: 0, logical: 1 })
    val primaryResponse = emptyResponse(config)
      .with("request", primaryRequest)
      .with("outcome", OutcomeTtlExpired)
      .with("status", StatusUncertain)
      .with("minCommitTS", { physical: 0, logical: 4 })
    val primaryObserved =
      handleStatusResponse(config, prepared, primaryResponse)
    val first = handleSecondaryStatusResponse(config, primaryObserved, response2)
    val request3 = checkSecondaryLocksRequestFor(config, first, 2, 1, 3)
    val response3 = emptyResponse(config)
      .with("request", request3)
      .with("outcome", OutcomeTtlAlive)
      .with("status", StatusLocked)
      .with("minCommitTS", { physical: 0, logical: 3 })
    val second = handleSecondaryStatusResponse(config, first, response3)
    val rolledBack2 = response2
      .with("outcome", OutcomeAlreadyRolledBack)
      .with("status", StatusRolledBack)
    val sawRollback = handleSecondaryStatusResponse(
      config,
      prepared,
      rolledBack2
    )
    val committed3 = response3
      .with("outcome", OutcomeAlreadyCommitted)
      .with("status", StatusCommitted)
      .with("commitTS", { physical: 0, logical: 4 })
    val commitWins = handleSecondaryStatusResponse(
      config,
      sawRollback,
      committed3
    )
    val commitFirst = handleSecondaryStatusResponse(
      config,
      second,
      committed3
    )
    val staleRollback = handleSecondaryStatusResponse(
      config,
      commitFirst,
      rolledBack2
    )
    all {
      assert(first.decisions.get(1) == UndecidedDecision),
      assert(first.clients.get(2).recoveryCheckedRegions == Set(2)),
      assert(second.decisions.get(1) == UndecidedDecision),
      assert(observedRecoveryDecision(config, second, 2, 1) ==
        CommittedDecision({ physical: 0, logical: 4 })),
      assert(commitWins.decisions.get(1) == RolledBackDecision),
      assert(commitWins.clients.get(2).recoveryInconsistent),
      assert(commitFirst.decisions.get(1) ==
        CommittedDecision({ physical: 0, logical: 4 })),
      assert(staleRollback.decisions.get(1) ==
        CommittedDecision({ physical: 0, logical: 4 }))
    }
  }
  run prewriteLockResolutionRetryTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(userBeginTransaction(2, false, false, false, false, false, false))
    .then(userAddMutation(2, 1, putMutation(20)))
    .then(userRequestCommit(2, RequestNormalCommit))
    .then(clientSendPrewrite(2, 1, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(2).phase == ResolvingClient),
      assert(state.operationRetriesPending.contains(2)),
      state' = state
    })
    .then(advancePhysicalTime(2))
    .then(clientSendCheckTxnStatus(2, 1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendResolveLock(2, 1, 1, false, false, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendResolveLock(2, 1, 2, false, false, 1, 5))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientRetryOperation(2, 1, 6))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(2).phase == CommittingPrimaryClient),
      assert(state.clients.get(2).prewritten.contains(1)),
      assert(not(state.operationRetriesPending.contains(2))),
      assert(holderRecord(state.engine, 1, 2).kind == PrewriteLockKind),
      assert(coreWellFormed),
      state' = state
    })

  run lateWaitResponseRetryTest = init
    .then(userBeginTransaction(1, true, false, false, false, false, false))
    .then(userBeginTransaction(2, true, false, false, false, false, false))
    .then(clientBeginPessimisticLock(
      1, 1, putMutation(10), 0, false, false, false, 1, 1
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientBeginPessimisticLock(
      2, 1, putMutation(20), 2, false, false, false, 1, 2
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(userRequestRollback(1))
    .then(clientSendCleanup(1, 1, 2, 3))
    .then(deliverRequestByMessage(2))
    .then(executeRequestByMessage(2))
    .then(deliverResponseByMessage(2))
    .then(handleResponseByMessage(2))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(wakeWaiterFor(2))
    .then(all {
      assert(state.clients.get(2).phase == ActiveClient),
      assert(state.operationRetriesPending.contains(2)),
      assert(not(state.waits.exists(wait => wait.waiter == 2))),
      state' = state
    })
    .then(clientRetryOperation(2, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(2).phase == ActiveClient),
      assert(state.clients.get(2).pessimisticLocked.contains(1)),
      assert(holderRecord(state.engine, 1, 2).kind == PessimisticLockKind),
      assert(coreWellFormed),
      state' = state
    })
  run delayedPrewriteRollbackProtectionTest = init
    .then(all {
      val write = writeFromMutation(
        2,
        zeroTS,
        { physical: 0, logical: 1 },
        putMutation(10)
      )
      state' = state.with(
        "engine",
        state.engine.with("writes", state.engine.writes.union(Set(write)))
      )
    })
    .then(userBeginTransaction(1, true, false, false, false, false, false))
    .then(clientBeginPessimisticLock(
      1,
      1,
      putMutation(10),
      0,
      false,
      false,
      false,
      1,
      1
    ))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(userAddMutation(1, 2, checkNotExistsMutation))
    .then(userRequestCommit(1, RequestNormalCommit))
    .then(clientSendPrewrite(1, 1, 1, 3))
    .then(clientSendPrewrite(1, 2, 2, 4))
    .then(deliverRequestByMessage(2))
    .then(executeRequestByMessage(2))
    .then(deliverResponseByMessage(2))
    .then(handleResponseByMessage(2))
    .then(clientSendCleanup(1, 1, 2, 5))
    .then(deliverRequestByMessage(2))
    .then(executeRequestByMessage(2))
    .then(deliverResponseByMessage(2))
    .then(handleResponseByMessage(2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(all {
      assert(state.attemptRequests.get(5).kind == CleanupRpc),
      assert(state.clients.get(1).prewriteSent == Set(1, 2)),
      assert(hasRollback(
        state.engine,
        1,
        state.clients.get(1).startTS
      )),
      assert(not(hasActiveLock(state.engine, 1, 1))),
      assert(state.history.indices().exists(index =>
        state.history[index].kind == RpcExecuteEvent and
          state.history[index].rpcKind == PrewriteRpc and
          state.history[index].outcome == OutcomeAlreadyRolledBack)),
      assert(coreWellFormed),
      state' = state
    })

  run largeTransactionLifetimeExpiryTest = init
    .then(userBeginTransaction(1, false, true, false, false, false, false))
    .then(userAddMutation(1, 1, putMutation(10)))
    .then(advancePhysicalTime(smokeConfig.maxTTL))
    .then(expireClientLifetime(1))
    .then(all {
      assert(state.clients.get(1).phase == CleaningClient),
      assert(state.clients.get(1).mustRollback),
      assert(state.decisions.get(1) == UndecidedDecision),
      state' = state
    })

  run readShapeKeySelectionTest = {
    val config = smokeConfig
      .with("keys", Set(1, 2, 3))
      .with("keyRegions", Map((1, 1), (2, 1), (3, 1)))
    all {
      assert(readKeysForShape(config, 2, PointReadShape) == Set(2)),
      assert(readKeysForShape(config, 2, BatchReadShape) == Set(1, 2, 3)),
      assert(readKeysForShape(config, 2, ForwardScanShape) == Set(2, 3)),
      assert(readKeysForShape(config, 2, ReverseScanShape) == Set(1))
    }
  }

  run reverseScanCommittedVersionInvariantTest = {
    val config = smokeConfig
      .with("keys", Set(1, 2))
      .with("keyRegions", Map((1, 1), (2, 1)))
    val firstWrite: WriteRecord = {
      key: 1,
      startTS: { physical: 0, logical: 0 },
      commitTS: { physical: 0, logical: 1 },
      kind: PutWriteKind,
      value: PresentValue(10),
      rollbackProtected: false,
      hasOverlappedRollback: false
    }
    val queryKeyWrite: WriteRecord = {
      key: 2,
      startTS: { physical: 0, logical: 1 },
      commitTS: { physical: 0, logical: 2 },
      kind: PutWriteKind,
      value: PresentValue(20),
      rollbackProtected: false,
      hasOverlappedRollback: false
    }
    val initial = initialState(config)
      .with("lastTS", { physical: 0, logical: 2 })
    val seeded = initial.with(
      "engine",
      initial.engine.with("writes", Set(firstWrite, queryKeyWrite))
    )
    val begun = beginTransaction(
      config,
      seeded,
      1,
      false,
      false,
      false,
      false,
      false,
      false
    )
    val reading = beginRead(
      config,
      begun,
      1,
      2,
      ReverseScanShape,
      1,
      1
    )
    val request = reading.attemptRequests.get(1)
    val result = executeSnapshotRead(config, reading, request)
    val completed = handleReadResponse(reading, result.response)
    all {
      assert(request.keys == Set(1)),
      assert(result.response.values.get(1) == PresentValue(10)),
      assert(completed.clients.get(1).lastReadValues.get(1) ==
        PresentValue(10)),
      assert(completed.clients.get(1).lastRead == MissingValue),
      assert(committedVersionReads(config, completed))
    }
  }
  run pessimisticStatementRollbackFinishesWithRequestInFlightTest = init
    .then(all {
      val prior = putMutation(10)
      val attempted = putMutation(20)
      val client = emptyClient(smokeConfig)
        .with("phase", RollingBackPessimisticClient)
        .with("startTS", { physical: 0, logical: 1 })
        .with("primary", 1)
        .with("primaryEstablished", true)
        .with("pessimistic", true)
        .with("forUpdateTS", { physical: 0, logical: 2 })
        .with("mutations", emptyClient(smokeConfig).mutations.set(1, attempted))
        .with(
          "lockingPreviousMutations",
          emptyClient(smokeConfig).mutations.set(1, prior)
        )
        .with("lockingKeys", Set(1))
        .with("pessimisticLocked", Set(1))
      val lock = emptyLock(1, 1)
        .with("active", true)
        .with("primary", 1)
        .with("startTS", { physical: 0, logical: 1 })
        .with("forUpdateTS", { physical: 0, logical: 2 })
        .with("kind", PessimisticLockKind)
      state' = state
        .with("clients", state.clients.set(1, client))
        .with("engine", putLock(state.engine, lock))
    })
    .then(clientSendCleanup(1, 1, 1, 1))
    .then(all {
      assert(state.network.exists(envelope =>
        envelope.request.kind == PessimisticRollbackRpc and
          envelope.request.callerTxn == 1)),
      assert(state.clients.get(1).pendingAttempts == Set(1)),
      assert(state.clients.get(1).completedRegions == Set(1)),
      state' = state
    })
    .then(clientFinishPessimisticRollback(1))
    .then(all {
      assert(state.clients.get(1).phase == ActiveClient),
      assert(state.clients.get(1).pendingAttempts.size() == 0),
      assert(state.clients.get(1).lockingKeys.size() == 0),
      assert(state.clients.get(1).mutations.get(1) == putMutation(10)),
      assert(state.network.exists(envelope =>
        envelope.request.kind == PessimisticRollbackRpc and
          envelope.request.callerTxn == 1)),
      assert(hasActiveLock(state.engine, 1, 1)),
      assert(coreWellFormed),
      state' = state
    })

  run recoveryScansConfiguredKeyspaceTest = {
    val initial = initialState(smokeConfig)
    val target = emptyClient(smokeConfig)
      .with("phase", ActiveClient)
      .with("startTS", { physical: 1, logical: 0 })
      .with("primary", 1)
      .with(
        "mutations",
        emptyClient(smokeConfig).mutations.set(1, putMutation(10))
      )
    val caller = emptyClient(smokeConfig)
      .with("phase", ResolvingClient)
      .with("startTS", { physical: 2, logical: 0 })
      .with("recoveryTargetTxn", 1)
      .with("recoveryPrimary", 1)
      .with("recoveryLockedKey", 2)
      .with("recoveryStartTS", { physical: 1, logical: 0 })
    val state = initial.with(
      "clients",
      initial.clients.set(1, target).set(2, caller)
    )
    val secondaryRequest = checkSecondaryLocksRequestFor(
      smokeConfig,
      state,
      2,
      1,
      2
    )
    val resolveRequest = resolveLockRequestFor(
      smokeConfig,
      state,
      2,
      1,
      2,
      false,
      false
    )
    all {
      assert(recoveryScanKeys(smokeConfig, caller) == Set(1, 2)),
      assert(secondaryRequest.keys == Set(2)),
      assert(resolveRequest.keys == Set(2))
    }
  }

  run resolveCompletionUsesResponseProgressTest = {
    val initial = initialState(smokeConfig)
    val caller = emptyClient(smokeConfig)
      .with("phase", ResolvingClient)
      .with("startTS", { physical: 2, logical: 0 })
      .with("recoveryTargetTxn", 1)
      .with("recoveryPrimary", 1)
      .with("recoveryLockedKey", 2)
      .with("recoveryStartTS", { physical: 1, logical: 0 })
    val resolving = initial.with(
      "clients",
      initial.clients.set(2, caller)
    )
    val firstRequest = emptyRequest(smokeConfig)
      .with("kind", ResolveLockRpc)
      .with("txn", 1)
      .with("callerTxn", 2)
      .with("region", 1)
      .with("keys", Set(1))
      .with("primary", 1)
      .with("startTS", { physical: 1, logical: 0 })
    val firstResponse = emptyResponse(smokeConfig)
      .with("request", firstRequest)
      .with("outcome", OutcomeOk)
    val afterFirst = handleResolveResponse(
      smokeConfig,
      resolving,
      firstResponse
    )
    val secondRequest = firstRequest
      .with("region", 2)
      .with("keys", Set(2))
    val secondResponse = firstResponse.with("request", secondRequest)
    val afterSecond = handleResolveResponse(
      smokeConfig,
      afterFirst,
      secondResponse
    )
    all {
      assert(afterFirst.clients.get(2).phase == ResolvingClient),
      assert(afterFirst.clients.get(2).recoveryResolvedRegions == Set(1)),
      assert(afterSecond.clients.get(2).phase == ActiveClient),
      assert(afterSecond.clients.get(2).resolvedLocks.contains(1)),
      assert(afterSecond.clients.get(2).recoveryResolvedRegions.size() == 0)
    }
  }

  run liteCommittedResolutionDoesNotBypassVisibleLockTest = {
    val initial = initialState(smokeConfig)
    val target = emptyClient(smokeConfig)
      .with("phase", CommittedClient)
      .with("startTS", { physical: 0, logical: 1 })
      .with("primary", 1)
      .with("commitTS", { physical: 0, logical: 3 })
    val caller = emptyClient(smokeConfig)
      .with("phase", ResolvingClient)
      .with("startTS", { physical: 1, logical: 0 })
      .with("readTS", { physical: 1, logical: 0 })
      .with("recoveryTargetTxn", 1)
      .with("recoveryPrimary", 1)
      .with("recoveryLockedKey", 1)
      .with("recoveryStartTS", { physical: 0, logical: 1 })
      .with("recoverySecondaries", Set(2))
    val primaryWrite = writeFromMutation(
      1,
      { physical: 0, logical: 1 },
      { physical: 0, logical: 3 },
      putMutation(10)
    )
    val secondaryLock = emptyLock(2, 1)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", { physical: 0, logical: 1 })
      .with("kind", PrewriteLockKind)
      .with("mutation", putMutation(10))
    val committed = initial
      .with(
        "clients",
        initial.clients.set(1, target).set(2, caller)
      )
      .with(
        "engine",
        putLock(
          initial.engine.with(
            "writes",
            initial.engine.writes.union(Set(primaryWrite))
          ),
          secondaryLock
        )
      )
      .with(
        "decisions",
        initial.decisions.set(
          1,
          CommittedDecision({ physical: 0, logical: 3 })
        )
      )
    val request = emptyRequest(smokeConfig)
      .with("kind", ResolveLockLiteRpc)
      .with("txn", 1)
      .with("callerTxn", 2)
      .with("region", 1)
      .with("keys", Set(1))
      .with("primary", 1)
      .with("startTS", { physical: 0, logical: 1 })
      .with("isLite", true)
    val response = emptyResponse(smokeConfig)
      .with("request", request)
      .with("outcome", OutcomeOk)
    val handled = handleResolveResponse(
      smokeConfig,
      committed,
      response
    )
    all {
      assert(handled.clients.get(2).phase == ActiveClient),
      assert(not(handled.clients.get(2).resolvedLocks.contains(1))),
      assert(hasActiveLock(handled.engine, 2, 1))
    }
  }


}
