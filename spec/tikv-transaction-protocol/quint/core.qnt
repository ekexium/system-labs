module core {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import constructors.* from "./constructors"
  import engine.* from "./engine"
  import network.* from "./network"
  import history.* from "./history"
  import mvcc.* from "./mvcc"
  import coordinator.* from "./coordinator"
  import client.transactionKeys from "./client"
  import workloads.* from "./workloads"
  import transitions.serverExecutionEnabled from "./transitions"
  import transitions.finishServerExecution from "./transitions"
  import transitions.clientResponseEnabled from "./transitions"
  import transitions.finishClientResponse from "./transitions"

  const CONFIG: Config

  var state: ProtocolState

  action init = all {
    validConfig(CONFIG),
    state' = initialState(CONFIG)
  }

  action installTransactionWorkload(
    txn: int,
    items: List[WorkItem]
  ): bool = all {
    CONFIG.txns.contains(txn),
    workloadValid(CONFIG, items),
    state.clients.get(txn).phase == IdleClient,
    state.workloads.get(txn).length() == 0,
    state.workloadCursor.get(txn) == 0,
    state' = installWorkload(state, txn, items)
  }

  action executeNextWorkItem(
    txn: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val work = currentWorkItem(CONFIG, state, txn)
    all {
      CONFIG.txns.contains(txn),
      workloadRemaining(state, txn),
      workItemEnabled(CONFIG, state, txn, work, messageId, attemptId),
      state' = executeWorkItem(
        CONFIG,
        state,
        txn,
        work,
        messageId,
        attemptId
      )
    }
  }

  action advancePhysicalTime(nextTime: int): bool = all {
    nextTime > state.physicalTime,
    nextTime <= CONFIG.maxPhysicalTime,
    state' = state.with("physicalTime", nextTime)
  }

  action networkDeliverRequest(envelope: Envelope): bool = all {
    state.network.contains(envelope),
    envelope.direction == RequestDirection,
    state' = deliverRequest(state, envelope)
  }

  action networkDeliverResponse(envelope: Envelope): bool = all {
    state.network.contains(envelope),
    envelope.direction == ResponseDirection,
    state' = deliverResponse(state, envelope)
  }

  action networkLose(envelope: Envelope): bool = all {
    CONFIG.enableLoss,
    state.network.contains(envelope),
    state' = loseEnvelope(state, envelope)
  }

  action networkDuplicate(
    envelope: Envelope,
    messageId: int,
    copyIndex: int
  ): bool = all {
    canDuplicate(CONFIG, state, envelope, messageId, copyIndex),
    state' = duplicateEnvelope(state, envelope, messageId, copyIndex)
  }


  action serverExecuteResult(
    envelope: Envelope,
    expectedKind: RpcKind,
    result: ServerResult
  ): bool = all {
    serverExecutionEnabled(CONFIG, state, envelope, expectedKind),
    state' = finishServerExecution(state, envelope, result)
  }

  action serverExecuteMessage(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      envelope.request.kind,
      executeRequest(CONFIG, state, envelope.request)
    )

  action serverExecuteSnapshotRead(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      SnapshotReadRpc,
      executeSnapshotRead(CONFIG, state, envelope.request)
    )

  action serverExecutePrewrite(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      PrewriteRpc,
      executePrewrite(CONFIG, state, envelope.request)
    )

  action serverExecuteFlush(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      FlushRpc,
      executeFlush(CONFIG, state, envelope.request)
    )

  action serverExecuteCommit(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      CommitRpc,
      executeCommit(CONFIG, state, envelope.request)
    )

  action serverExecuteCleanup(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      CleanupRpc,
      executeCleanup(CONFIG, state, envelope.request)
    )

  action serverExecutePessimisticLock(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      PessimisticLockRpc,
      executePessimisticLock(CONFIG, state, envelope.request)
    )

  action serverExecutePessimisticRollback(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      PessimisticRollbackRpc,
      executePessimisticRollback(CONFIG, state, envelope.request)
    )

  action serverExecuteCheckTxnStatus(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      CheckTxnStatusRpc,
      executeCheckTxnStatus(CONFIG, state, envelope.request)
    )

  action serverExecuteCheckSecondaryLocks(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      CheckSecondaryLocksRpc,
      executeCheckSecondaryLocks(CONFIG, state, envelope.request)
    )

  action serverExecuteResolveLock(
    envelope: Envelope,
    expectedKind: RpcKind
  ): bool =
    serverExecuteResult(
      envelope,
      expectedKind,
      executeResolveLock(CONFIG, state, envelope.request)
    )

  action serverExecuteHeartbeat(envelope: Envelope): bool =
    serverExecuteResult(
      envelope,
      HeartbeatRpc,
      executeHeartbeat(CONFIG, state, envelope.request)
    )

  action userBeginTransaction(
    txn: int,
    pessimistic: bool,
    large: bool,
    pipelined: bool,
    aggressiveLocking: bool,
    fairLocking: bool,
    sharedLocking: bool
  ): bool = all {
    CONFIG.txns.contains(txn),
    state.workloads.get(txn).length() == 0,
    state.clients.get(txn).phase == IdleClient,
    not(pessimistic) or CONFIG.enablePessimistic,
    not(large) or CONFIG.enableLargeTransactions,
    not(pipelined) or CONFIG.enablePipelined,
    not(aggressiveLocking) or CONFIG.enableAdvancedLocking,
    not(fairLocking) or CONFIG.enableAdvancedLocking,
    not(sharedLocking) or CONFIG.enableAdvancedLocking,
    not(aggressiveLocking or fairLocking or sharedLocking) or pessimistic,
    not(pipelined and sharedLocking),
    canIssueStartTimestamp(CONFIG, state),
    canRecord(CONFIG, state),
    state' = beginTransaction(
      CONFIG,
      state,
      txn,
      pessimistic,
      large,
      pipelined,
      aggressiveLocking,
      fairLocking,
      sharedLocking
    )
  }

  action userAddMutation(
    txn: int,
    key: int,
    mutation: MutationSpec
  ): bool = all {
    CONFIG.txns.contains(txn),
    state.workloads.get(txn).length() == 0,
    CONFIG.keys.contains(key),
    mutationDomain(CONFIG).contains(mutation),
    state.clients.get(txn).phase == ActiveClient,
    not(state.clients.get(txn).crashed),
    state.clients.get(txn).pendingAttempts.size() == 0,
    not(state.operationRetriesPending.contains(txn)),
    canRecord(CONFIG, state),
    state' = addMutation(state, txn, key, mutation)
  }

  action userRequestCommit(txn: int, requestedMode: RequestedMode): bool = {
    val client = state.clients.get(txn)
    val hasMutations = transactionKeys(client).size() > 0
    val minCommitTS =
      timestampMax(client.minCommitTS, initialMinCommitTS(state, client))
    val needsCommitTS =
      hasMutations and client.pipelined and client.dirtyKeys.size() == 0
    all {
      CONFIG.txns.contains(txn),
      state.workloads.get(txn).length() == 0,
      requestedModes.contains(requestedMode),
      client.phase == ActiveClient,
      not(client.crashed),
      client.pendingAttempts.size() == 0,
      not(state.operationRetriesPending.contains(txn)),
      not(client.mustRollback),
      not(client.pipelined) or
        client.dirtyKeys.size() == 0 or
        client.flushGeneration < CONFIG.maxFlushGeneration,
      not(hasMutations) or commitPrimaryInvalid(client) or
        (validTimestamp(CONFIG, minCommitTS) and
          (not(needsCommitTS) or
            canSelectCommitTimestamp(CONFIG, state, minCommitTS))),
      canRecordCount(CONFIG, state, 2),
      state' = beginCommitRequest(
        CONFIG,
        state,
        txn,
        requestedMode
      )
    }
  }

  action userFlushPipelined(txn: int): bool = all {
    CONFIG.enablePipelined,
    CONFIG.txns.contains(txn),
    state.workloads.get(txn).length() == 0,
    state.clients.get(txn).phase == ActiveClient,
    state.clients.get(txn).pipelined,
    not(state.clients.get(txn).crashed),
    state.clients.get(txn).dirtyKeys.size() > 0,
    primaryCandidates(state.clients.get(txn)).size() > 0 or
      commitKeys(state.clients.get(txn)).size() == 0,
    validTimestamp(
      CONFIG,
      timestampMax(
        state.clients.get(txn).minCommitTS,
        initialMinCommitTS(state, state.clients.get(txn))
      )
    ),
    state.clients.get(txn).flushGeneration < CONFIG.maxFlushGeneration,
    state.clients.get(txn).pendingAttempts.size() == 0,
    not(state.operationRetriesPending.contains(txn)),
    state' = beginPipelinedFlush(CONFIG, state, txn)
  }

  action userRequestRollback(txn: int): bool = all {
    CONFIG.txns.contains(txn),
    state.workloads.get(txn).length() == 0,
    state.clients.get(txn).phase == ActiveClient,
    not(state.clients.get(txn).crashed),
    state.clients.get(txn).pendingAttempts.size() == 0,
    not(state.operationRetriesPending.contains(txn)),
    canRecord(CONFIG, state),
    state' = beginRollback(CONFIG, state, txn)
  }

  action clientBeginRead(
    txn: int,
    key: int,
    shape: ReadShape,
    messageId: int,
    attemptId: int
  ): bool = all {
    CONFIG.txns.contains(txn),
    state.workloads.get(txn).length() == 0,
    CONFIG.keys.contains(key),
    readShapes.contains(shape),
    state.clients.get(txn).phase == ActiveClient,
    not(state.clients.get(txn).crashed),
    state.clients.get(txn).pendingAttempts.size() == 0,
    not(state.operationRetriesPending.contains(txn)),
    attemptFree(CONFIG, state, attemptId),
    messageIdFree(CONFIG, state, messageId),
    canRecordCount(CONFIG, state, 2),
    state' = beginRead(CONFIG, state, txn, key, shape, messageId, attemptId)
  }

  action clientSendReadRegion(
    txn: int,
    region: int,
    messageId: int,
    attemptId: int
  ): bool = all {
    CONFIG.txns.contains(txn),
    CONFIG.regions.contains(region),
    state.clients.get(txn).phase == ReadingClient,
    not(state.clients.get(txn).crashed),
    state.clients.get(txn).pendingAttempts.size() == 0,
    not(state.operationRetriesPending.contains(txn)),
    state.clients.get(txn).pendingRegions.contains(region),
    not(state.clients.get(txn).completedRegions.contains(region)),
    readRequestForRegion(CONFIG, state, txn, region).keys.size() > 0,
    attemptFree(CONFIG, state, attemptId),
    messageIdFree(CONFIG, state, messageId),
    canRecord(CONFIG, state),
    state' = beginReadRegion(
      CONFIG,
      state,
      txn,
      region,
      messageId,
      attemptId
    )
  }

  action clientBeginPessimisticLock(
    txn: int,
    key: int,
    mutation: MutationSpec,
    waitTimeout: int,
    returnValues: bool,
    checkExistence: bool,
    onlyIfExists: bool,
    messageId: int,
    attemptId: int
  ): bool = all {
    CONFIG.enablePessimistic,
    CONFIG.txns.contains(txn),
    state.workloads.get(txn).length() == 0,
    CONFIG.keys.contains(key),
    mutationDomain(CONFIG).contains(mutation),
    mutation.constraint != DeferredConstraint,
    not(onlyIfExists) or returnValues,
    not(onlyIfExists) or
      state.clients.get(txn).primaryEstablished or Set(key).size() == 1,
    not(requestedSharedLock(state.clients.get(txn), mutation) and
      (state.clients.get(txn).aggressiveLocking or
        state.clients.get(txn).fairLocking)),
    pessimisticLockUpgradeValid(state, txn, Set(key), mutation),
    not(state.clients.get(txn).sharedLocking and
      mutation.operation == LockMutationOp) or
      state.clients.get(txn).primaryEstablished,
    state.clients.get(txn).phase == ActiveClient,
    state.clients.get(txn).pessimistic,
    not(state.clients.get(txn).crashed),
    state.clients.get(txn).pendingAttempts.size() == 0,
    not(state.operationRetriesPending.contains(txn)),
    waitTimeout >= 0,
    waitTimeout <= CONFIG.maxTTL,
    canIssueTimestamp(CONFIG, state),
    attemptFree(CONFIG, state, attemptId),
    messageIdFree(CONFIG, state, messageId),
    canRecord(CONFIG, state),
    state' = beginPessimisticLock(
      CONFIG,
      state,
      txn,
      key,
      mutation,
      waitTimeout,
      returnValues,
      checkExistence,
      onlyIfExists,
      messageId,
      attemptId
    )
  }

  action clientBeginPessimisticLockBatch(
    txn: int,
    targetKeys: Set[int],
    mutation: MutationSpec,
    waitTimeout: int,
    returnValues: bool,
    checkExistence: bool,
    onlyIfExists: bool,
    firstRegion: int,
    messageId: int,
    attemptId: int
  ): bool = all {
    CONFIG.enablePessimistic,
    CONFIG.txns.contains(txn),
    targetKeys.size() > 0,
    targetKeys.subseteq(CONFIG.keys),
    state.workloads.get(txn).length() == 0,
    CONFIG.regions.contains(firstRegion),
    newPessimisticLockKeys(state.clients.get(txn), targetKeys).size() == 0 or
      keysForRegion(
        CONFIG,
        newPessimisticLockKeys(state.clients.get(txn), targetKeys),
        firstRegion
      ).size() > 0,
    state.clients.get(txn).primaryEstablished or
      requestedSharedLock(state.clients.get(txn), mutation) or
      newPessimisticLockKeys(
        state.clients.get(txn),
        targetKeys
      ).size() == 0 or
      firstRegion == CONFIG.keyRegions.get(selectedTargetKey(
        CONFIG,
        newPessimisticLockKeys(state.clients.get(txn), targetKeys)
      )),
    mutationDomain(CONFIG).contains(mutation),
    mutation.constraint != DeferredConstraint,
    not(onlyIfExists) or returnValues,
    not(onlyIfExists) or
      state.clients.get(txn).primaryEstablished or targetKeys.size() == 1,
    not(requestedSharedLock(state.clients.get(txn), mutation) and
      (state.clients.get(txn).aggressiveLocking or
        state.clients.get(txn).fairLocking)),
    pessimisticLockUpgradeValid(state, txn, targetKeys, mutation),
    sharedLockPrimaryValid(state.clients.get(txn), mutation),
    state.clients.get(txn).phase == ActiveClient,
    state.clients.get(txn).pessimistic,
    not(state.clients.get(txn).crashed),
    state.clients.get(txn).pendingAttempts.size() == 0,
    not(state.operationRetriesPending.contains(txn)),
    waitTimeout >= 0,
    waitTimeout <= CONFIG.maxTTL,
    canIssueTimestamp(CONFIG, state),
    attemptFree(CONFIG, state, attemptId),
    messageIdFree(CONFIG, state, messageId),
    canRecord(CONFIG, state),
    state' = beginPessimisticLockBatch(
      CONFIG,
      state,
      txn,
      targetKeys,
      mutation,
      waitTimeout,
      returnValues,
      checkExistence,
      onlyIfExists,
      firstRegion,
      messageId,
      attemptId
    )
  }

  action clientSendPessimisticLockRegion(
    txn: int,
    region: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val client = state.clients.get(txn)
    val request =
      pessimisticLockRequestForRegion(CONFIG, state, txn, region)
    all {
      CONFIG.txns.contains(txn),
      CONFIG.regions.contains(region),
      client.phase == LockingClient,
      not(client.crashed),
      client.pendingAttempts.size() == 0,
      request.keys.size() > 0,
      not(client.completedRegions.contains(region)),
      not(client.lockingEstablishedPrimary) or
        client.completedRegions.contains(primaryRegion(CONFIG, client)) or
        region == primaryRegion(CONFIG, client),
      not(requestOutstanding(state, txn, PessimisticLockRpc, region)),
      attemptFree(CONFIG, state, attemptId),
      messageIdFree(CONFIG, state, messageId),
      canRecord(CONFIG, state),
      state' = sendRequest(CONFIG, state, messageId, attemptId, request)
    }
  }

  action clientRetryOperation(
    txn: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val request = state.operationRetryRequests.get(txn)
    all {
      CONFIG.txns.contains(txn),
      state.operationRetriesPending.contains(txn),
      request.kind == SnapshotReadRpc or
        request.kind == PessimisticLockRpc or
        request.kind == PrewriteRpc or
        request.kind == FlushRpc,
      state.clients.get(txn).phase == ActiveClient,
      not(state.clients.get(txn).crashed),
      state.clients.get(txn).pendingAttempts.size() == 0,
      attemptFree(CONFIG, state, attemptId),
      messageIdFree(CONFIG, state, messageId),
      canRecord(CONFIG, state),
      state' = retryOperation(CONFIG, state, txn, messageId, attemptId)
    }
  }

  action clientSendPrewrite(
    txn: int,
    region: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val request = prewriteRequestFor(CONFIG, state, txn, region)
    all {
      CONFIG.txns.contains(txn),
      CONFIG.regions.contains(region),
      state.clients.get(txn).phase == PrewritingClient,
      not(state.clients.get(txn).crashed),
      state.clients.get(txn).pendingRegions.contains(region),
      not(state.clients.get(txn).completedRegions.contains(region)),
      request.keys.size() > 0,
      not(requestOutstanding(state, txn, PrewriteRpc, region)),
      attemptFree(CONFIG, state, attemptId),
      messageIdFree(CONFIG, state, messageId),
      canRecord(CONFIG, state),
      state' =
        sendPrewriteLikeRequest(CONFIG, state, messageId, attemptId, request)
    }
  }

  action clientSendFlush(
    txn: int,
    region: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val client = state.clients.get(txn)
    val request = flushRequestFor(CONFIG, state, txn, region)
    val primaryAlreadyFlushed = client.flushed.contains(client.primary)
    all {
      CONFIG.enablePipelined,
      CONFIG.txns.contains(txn),
      CONFIG.regions.contains(region),
      client.phase == FlushingClient,
      not(client.crashed),
      client.pendingRegions.contains(region),
      not(client.completedRegions.contains(region)),
      request.keys.size() > 0,
      not(requestOutstanding(state, txn, FlushRpc, region)),
      attemptFree(CONFIG, state, attemptId),
      messageIdFree(CONFIG, state, messageId),
      canRecord(CONFIG, state),
      state' =
        sendPrewriteLikeRequest(CONFIG, state, messageId, attemptId, request)
    }
  }

  action clientSendCommit(
    txn: int,
    region: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val client = state.clients.get(txn)
    val request = commitRequestFor(CONFIG, state, txn, region)
    val asyncBackgroundCommit =
      client.phase == CommittedClient and
        client.mode == AsyncCommitMode
    val rightPhase =
      (client.phase == CommittingPrimaryClient and
        region == primaryRegion(CONFIG, client)) or
      client.phase == CommittingSecondariesClient or
      asyncBackgroundCommit
    all {
      CONFIG.txns.contains(txn),
      CONFIG.regions.contains(region),
      rightPhase,
      not(client.crashed),
      request.keys.size() > 0,
      not(request.keys.subseteq(client.committed)),
      not(requestOutstanding(state, txn, CommitRpc, region)),
      attemptFree(CONFIG, state, attemptId),
      messageIdFree(CONFIG, state, messageId),
      canRecord(CONFIG, state),
      state' = sendRequest(CONFIG, state, messageId, attemptId, request)
    }
  }

  action clientSendCleanup(
    txn: int,
    region: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val request = cleanupRequestFor(CONFIG, state, txn, region)
    val client = state.clients.get(txn)
    val dispatchState =
      if (client.phase == RollingBackPessimisticClient)
        state.with(
          "clients",
          state.clients.set(
            txn,
            client.with(
              "completedRegions",
              client.completedRegions.union(Set(region))
            )
          )
        )
      else
        state
    all {
      CONFIG.txns.contains(txn),
      CONFIG.regions.contains(region),
      state.clients.get(txn).phase == CleaningClient or
        state.clients.get(txn).phase == RollingBackPessimisticClient,
      not(state.clients.get(txn).crashed),
      state.clients.get(txn).phase != CleaningClient or
        state.clients.get(txn).pipelined or request.kind != CleanupRpc or
        state.clients.get(txn).cleaned.contains(
          state.clients.get(txn).primary
        ) or
        region == primaryRegion(CONFIG, state.clients.get(txn)),
      request.keys.size() > 0,
      not(request.keys.subseteq(state.clients.get(txn).cleaned)),
      not(requestOutstanding(state, txn, request.kind, region)),
      attemptFree(CONFIG, state, attemptId),
      messageIdFree(CONFIG, state, messageId),
      canRecord(CONFIG, state),
      state' = sendRequest(
        CONFIG,
        dispatchState,
        messageId,
        attemptId,
        request
      )
    }
  }
  action clientFinishPessimisticRollback(txn: int): bool = {
    val client = state.clients.get(txn)
    all {
      CONFIG.txns.contains(txn),
      client.phase == RollingBackPessimisticClient,
      regionsForKeys(CONFIG, client.lockingKeys)
        .subseteq(client.completedRegions),
      state' = finishPessimisticStatementRollback(state, txn)
    }
  }


  action clientHandleResponse(envelope: Envelope): bool = all {
    clientResponseEnabled(
      CONFIG,
      state,
      envelope,
      envelope.response.request.kind
    ),
    responseCommitTimestampAvailable(CONFIG, state, envelope.response),
    state' = handleResponse(CONFIG, state, envelope)
  }


  action clientAcceptResponseResult(
    envelope: Envelope,
    expectedKind: RpcKind,
    handled: ProtocolState
  ): bool = all {
    clientResponseEnabled(CONFIG, state, envelope, expectedKind),
    responseCommitTimestampAvailable(CONFIG, state, envelope.response),
    state' = finishClientResponse(handled, envelope)
  }

  action clientHandleSnapshotRead(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    clientAcceptResponseResult(
      envelope,
      SnapshotReadRpc,
      handleReadResponse(accepted, envelope.response)
    )
  }

  action clientHandlePrewrite(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    clientAcceptResponseResult(
      envelope,
      PrewriteRpc,
      handlePrewriteResponse(CONFIG, accepted, envelope.response)
    )
  }

  action clientHandleFlush(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    clientAcceptResponseResult(
      envelope,
      FlushRpc,
      handleFlushResponse(accepted, envelope.response)
    )
  }

  action clientHandleCommit(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    clientAcceptResponseResult(
      envelope,
      CommitRpc,
      handleCommitResponse(CONFIG, accepted, envelope.response)
    )
  }

  action clientHandleCleanup(
    envelope: Envelope,
    expectedKind: RpcKind
  ): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    clientAcceptResponseResult(
      envelope,
      expectedKind,
      handleCleanupResponse(accepted, envelope.response)
    )
  }

  action clientHandlePessimisticLock(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    clientAcceptResponseResult(
      envelope,
      PessimisticLockRpc,
      handlePessimisticLockResponse(accepted, envelope.response)
    )
  }

  action clientHandleCheckTxnStatus(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    clientAcceptResponseResult(
      envelope,
      CheckTxnStatusRpc,
      handleStatusResponse(CONFIG, accepted, envelope.response)
    )
  }

  action clientHandleCheckSecondaryLocks(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    clientAcceptResponseResult(
      envelope,
      CheckSecondaryLocksRpc,
      handleSecondaryStatusResponse(CONFIG, accepted, envelope.response)
    )
  }

  action clientHandleResolveLock(
    envelope: Envelope,
    expectedKind: RpcKind
  ): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    clientAcceptResponseResult(
      envelope,
      expectedKind,
      handleResolveResponse(CONFIG, accepted, envelope.response)
    )
  }

  action clientHandleHeartbeat(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    clientAcceptResponseResult(
      envelope,
      HeartbeatRpc,
      handleHeartbeatResponse(accepted, envelope.response)
    )
  }

  action clientRetryAttempt(
    oldAttemptId: int,
    newAttemptId: int,
    messageId: int
  ): bool = all {
    CONFIG.attempts.contains(oldAttemptId),
    requestCanRetry(CONFIG, state, oldAttemptId),
    attemptFree(CONFIG, state, newAttemptId),
    messageIdFree(CONFIG, state, messageId),
    canRecord(CONFIG, state),
    state' = retryAttempt(
      CONFIG,
      state,
      oldAttemptId,
      newAttemptId,
      messageId
    )
  }

  action clientAbandonAttempt(attemptId: int): bool = all {
    CONFIG.attempts.contains(attemptId),
    state.usedAttempts.contains(attemptId),
    not(state.acceptedAttempts.contains(attemptId)),
    not(state.clients.get(state.attemptRequests.get(attemptId).callerTxn).crashed),
    state.clients.get(state.attemptRequests.get(attemptId).callerTxn)
      .pendingAttempts.contains(attemptId),
    canRecord(CONFIG, state),
    state' = abandonAttempt(CONFIG, state, attemptId)
  }

  action clientCrash(txn: int): bool = all {
    CONFIG.enableCrash,
    CONFIG.txns.contains(txn),
    state.clients.get(txn).phase != IdleClient,
    not(state.clients.get(txn).crashed),
    canRecord(CONFIG, state),
    state' = crashCoordinator(state, txn)
  }

  action clientBeginRecovery(
    callerTxn: int,
    targetTxn: int,
    lockedKey: int,
    primary: int,
    startTS: Timestamp
  ): bool = {
    val lockPresent =
      hasActiveLock(state.engine, lockedKey, targetTxn) and
        holderRecord(state.engine, lockedKey, targetTxn).startTS == startTS and
        holderRecord(state.engine, lockedKey, targetTxn).primary == primary
    val lock = if (lockPresent)
      holderRecord(state.engine, lockedKey, targetTxn)
    else
      emptyLock(lockedKey, targetTxn)
        .with("primary", primary)
        .with("startTS", startTS)
    val recovery = clearRecoveryTracking(state.clients.get(callerTxn))
      .with("recoveryTargetTxn", targetTxn)
      .with("recoveryLockedKey", lockedKey)
      .with("recoveryPrimary", primary)
      .with("recoveryStartTS", startTS)
      .with("recoverySecondaries", lock.secondaries)
      .with("recoveryLockKind", lock.kind)
      .with("recoveryForUpdateTS", lock.forUpdateTS)
      .with("recoveryLockTxnSize", lock.txnSize)
      .with("recoveryLockedWithConflict", lock.lockedWithConflict)
      .with("recoveryAsyncCommitAllowed", lock.useAsyncCommit)
      .with("phase", ResolvingClient)
    all {
      CONFIG.txns.contains(callerTxn),
      CONFIG.txns.contains(targetTxn),
      CONFIG.keys.contains(lockedKey),
      CONFIG.keys.contains(primary),
      validTimestamp(CONFIG, startTS),
      timestampGT(startTS, zeroTS),
      callerTxn != targetTxn,
      state.clients.get(callerTxn).phase == ActiveClient,
      not(state.clients.get(callerTxn).crashed),
      state.clients.get(callerTxn).pendingAttempts.size() == 0,
      not(state.operationRetriesPending.contains(callerTxn)),
      lockPresent or
        committedWriteFor(state.engine, primary, startTS).size() > 0 or
        hasRollback(state.engine, primary, startTS),
      state' = state.with(
        "clients",
        state.clients.set(callerTxn, recovery)
      )
    }
  }

  action clientSendCheckTxnStatus(
    callerTxn: int,
    targetTxn: int,
    lockedKey: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val request = checkTxnStatusRequestFor(
      CONFIG,
      state,
      callerTxn,
      targetTxn,
      lockedKey
    )
    all {
      CONFIG.txns.contains(callerTxn),
      CONFIG.txns.contains(targetTxn),
      CONFIG.keys.contains(lockedKey),
      callerTxn != targetTxn,
      state.clients.get(callerTxn).phase == ResolvingClient,
      not(state.clients.get(callerTxn).crashed),
      state.clients.get(callerTxn).recoveryTargetTxn == targetTxn,
      state.clients.get(callerTxn).recoveryLockedKey == lockedKey,
      not(requestOutstanding(state, callerTxn, CheckTxnStatusRpc, request.region)),
      attemptFree(CONFIG, state, attemptId),
      messageIdFree(CONFIG, state, messageId),
      canRecord(CONFIG, state),
      state' = sendRequest(CONFIG, state, messageId, attemptId, request)
    }
  }

  action clientSendCheckSecondaryLocks(
    callerTxn: int,
    targetTxn: int,
    region: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val request = checkSecondaryLocksRequestFor(
      CONFIG,
      state,
      callerTxn,
      targetTxn,
      region
    )
    all {
      CONFIG.txns.contains(callerTxn),
      CONFIG.txns.contains(targetTxn),
      CONFIG.regions.contains(region),
      callerTxn != targetTxn,
      state.clients.get(callerTxn).phase == ResolvingClient,
      not(state.clients.get(callerTxn).crashed),
      state.clients.get(callerTxn).recoveryTargetTxn == targetTxn,
      state.clients.get(callerTxn).recoveryAsyncCommitAllowed,
      request.keys.size() > 0,
      not(requestOutstanding(
        state,
        callerTxn,
        CheckSecondaryLocksRpc,
        region
      )),
      attemptFree(CONFIG, state, attemptId),
      messageIdFree(CONFIG, state, messageId),
      canRecord(CONFIG, state),
      state' = sendRequest(CONFIG, state, messageId, attemptId, request)
    }
  }

  action clientSendResolveLock(
    callerTxn: int,
    targetTxn: int,
    region: int,
    lite: bool,
    pessimistic: bool,
    messageId: int,
    attemptId: int
  ): bool = {
    val request = resolveLockRequestFor(
      CONFIG,
      state,
      callerTxn,
      targetTxn,
      region,
      lite,
      pessimistic
    )
    val observed =
      observedRecoveryDecision(CONFIG, state, callerTxn, targetTxn)
    all {
      CONFIG.txns.contains(callerTxn),
      CONFIG.txns.contains(targetTxn),
      CONFIG.regions.contains(region),
      callerTxn != targetTxn,
      state.clients.get(callerTxn).phase == ResolvingClient,
      not(state.clients.get(callerTxn).crashed),
      if (pessimistic)
        state.clients.get(callerTxn).recoveryTargetTxn == targetTxn and
          (state.clients.get(callerTxn).recoveryPessimisticRollback or
            observed == RolledBackDecision) and
          state.clients.get(callerTxn).recoveryLockKind ==
            PessimisticLockKind
      else
        observed != UndecidedDecision,
      request.keys.size() > 0,
      not(requestOutstanding(state, callerTxn, request.kind, region)),
      attemptFree(CONFIG, state, attemptId),
      messageIdFree(CONFIG, state, messageId),
      canRecord(CONFIG, state),
      state' = sendRequest(CONFIG, state, messageId, attemptId, request)
    }
  }

  action clientSendHeartbeat(
    txn: int,
    ttl: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val client = state.clients.get(txn)
    val request = heartbeatRequestFor(CONFIG, state, txn, ttl)
    all {
      CONFIG.txns.contains(txn),
      client.phase != IdleClient,
      not(client.crashed),
      not(client.commitReturned),
      ((client.pessimistic and
        client.pessimisticLocked.contains(client.primary)) or
        (client.pipelined and client.flushed.contains(client.primary)) or
        (client.large and client.prewritten.contains(client.primary))),
      hasActiveLock(state.engine, client.primary, txn),
      ttl >= client.ttl,
      ttl <= CONFIG.maxTTL,
      not(requestOutstanding(state, txn, HeartbeatRpc, request.region)),
      attemptFree(CONFIG, state, attemptId),
      messageIdFree(CONFIG, state, messageId),
      canRecord(CONFIG, state),
      state' = sendRequest(CONFIG, state, messageId, attemptId, request)
    }
  }

  action clientBroadcastPipelinedMinCommitTS(txn: int): bool = {
    val client = state.clients.get(txn)
    val nextMinCommitTS = nextPipelinedMinCommitTS(state, client)
    all {
      CONFIG.enablePipelined,
      CONFIG.txns.contains(txn),
      client.pipelined,
      client.phase == ActiveClient or client.phase == FlushingClient,
      not(client.crashed),
      client.flushed.size() > 0,
      validTimestamp(CONFIG, nextMinCommitTS),
      timestampGT(nextMinCommitTS, client.minCommitTS),
      state' = broadcastPipelinedMinCommitTS(state, txn)
    }
  }


  action expireClientLifetime(txn: int): bool = {
    val client = state.clients.get(txn)
    all {
      CONFIG.txns.contains(txn),
      (CONFIG.enablePipelined and client.pipelined) or
        (CONFIG.enableLargeTransactions and client.large),
      client.phase != IdleClient,
      client.phase != CleaningClient,
      client.phase != CommittedClient,
      client.phase != AbortedClient,
      not(client.mustRollback),
      not(client.commitReturned),
      transactionKeys(client).size() > 0,
      not(client.crashed),
      client.pendingAttempts.size() == 0,
      transactionLifetimeExpired(state, client),
      canRecord(CONFIG, state),
      state' = expireTransactionLifetime(state, txn)
    }
  }

  action detectDeadlock(wait: WaitRecord): bool = all {
    state.waits.contains(wait),
    waitHandlingEnabled(state, wait),
    deadlockExists(state, wait),
    canRecord(CONFIG, state),
    state' = abortDeadlockedWaiter(state, wait)
  }

  action expireWait(wait: WaitRecord): bool = all {
    state.waits.contains(wait),
    waitHandlingEnabled(state, wait),
    wait.deadline <= state.physicalTime,
    canRecord(CONFIG, state),
    state' = timeoutWaiter(state, wait)
  }

  action wakeLockWaiter(wait: WaitRecord): bool = all {
    state.waits.contains(wait),
    waitHandlingEnabled(state, wait),
    waiterCanWake(state, wait),
    state' = wakeWaiter(state, wait)
  }

  action clientIgnoreAcceptedResponse(envelope: Envelope): bool = all {
    state.clientInbox.contains(envelope),
    state.acceptedAttempts.contains(envelope.attemptId),
    state' = ignoreAcceptedResponse(state, envelope)
  }

  action foundationStep = any {
    nondet nextTime = (state.physicalTime + 1).to(CONFIG.maxPhysicalTime).oneOf()
    advancePhysicalTime(nextTime),

    nondet envelope = state.network.oneOf()
    any {
      networkDeliverRequest(envelope),
      networkDeliverResponse(envelope),
      networkLose(envelope)
    },

    nondet envelope = state.network.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet copyIndex = 1.to(CONFIG.maxAutomaticCopies).oneOf()
    networkDuplicate(envelope, messageId, copyIndex),

    nondet envelope = state.serverInbox.oneOf()
    serverExecuteMessage(envelope),

    nondet envelope = state.clientInbox.oneOf()
    clientIgnoreAcceptedResponse(envelope)
  }

  action protocolStep = any {
    foundationStep,

    nondet txn = CONFIG.txns.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    executeNextWorkItem(txn, messageId, attemptId),

    nondet txn = CONFIG.txns.oneOf()
    nondet pessimistic = Set(true, false).oneOf()
    nondet large = Set(true, false).oneOf()
    nondet pipelined = Set(true, false).oneOf()
    nondet aggressiveLocking = Set(true, false).oneOf()
    nondet fairLocking = Set(true, false).oneOf()
    nondet sharedLocking = Set(true, false).oneOf()
    userBeginTransaction(
      txn,
      pessimistic,
      large,
      pipelined,
      aggressiveLocking,
      fairLocking,
      sharedLocking
    ),

    nondet txn = CONFIG.txns.oneOf()
    nondet key = CONFIG.keys.oneOf()
    nondet mutation = mutationDomain(CONFIG).oneOf()
    userAddMutation(txn, key, mutation),

    nondet txn = CONFIG.txns.oneOf()
    nondet requestedMode = requestedModes.oneOf()
    userRequestCommit(txn, requestedMode),

    nondet txn = CONFIG.txns.oneOf()
    userFlushPipelined(txn),

    nondet txn = CONFIG.txns.oneOf()
    expireClientLifetime(txn),

    nondet txn = CONFIG.txns.oneOf()
    userRequestRollback(txn),

    nondet txn = CONFIG.txns.oneOf()
    nondet key = CONFIG.keys.oneOf()
    nondet shape = readShapes.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientBeginRead(txn, key, shape, messageId, attemptId),

    nondet txn = CONFIG.txns.oneOf()
    nondet region = CONFIG.regions.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientSendReadRegion(txn, region, messageId, attemptId),

    nondet txn = CONFIG.txns.oneOf()
    nondet key = CONFIG.keys.oneOf()
    nondet mutation = mutationDomain(CONFIG).oneOf()
    nondet waitTimeout = 0.to(CONFIG.maxTTL).oneOf()
    nondet returnValues = Set(true, false).oneOf()
    nondet checkExistence = Set(true, false).oneOf()
    nondet onlyIfExists = Set(true, false).oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientBeginPessimisticLock(
      txn,
      key,
      mutation,
      waitTimeout,
      returnValues,
      checkExistence,
      onlyIfExists,
      messageId,
      attemptId
    ),

    nondet txn = CONFIG.txns.oneOf()
    nondet firstKey = CONFIG.keys.oneOf()
    nondet secondKey = CONFIG.keys.oneOf()
    nondet mutation = mutationDomain(CONFIG).oneOf()
    nondet waitTimeout = 0.to(CONFIG.maxTTL).oneOf()
    nondet returnValues = Set(true, false).oneOf()
    nondet checkExistence = Set(true, false).oneOf()
    nondet onlyIfExists = Set(true, false).oneOf()
    nondet region = CONFIG.regions.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientBeginPessimisticLockBatch(
      txn,
      Set(firstKey, secondKey),
      mutation,
      waitTimeout,
      returnValues,
      checkExistence,
      onlyIfExists,
      region,
      messageId,
      attemptId
    ),

    nondet txn = CONFIG.txns.oneOf()
    nondet region = CONFIG.regions.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientSendPessimisticLockRegion(txn, region, messageId, attemptId),

    nondet txn = CONFIG.txns.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientRetryOperation(txn, messageId, attemptId),

    nondet txn = CONFIG.txns.oneOf()
    nondet region = CONFIG.regions.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientSendPrewrite(txn, region, messageId, attemptId),

    nondet txn = CONFIG.txns.oneOf()
    nondet region = CONFIG.regions.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientSendFlush(txn, region, messageId, attemptId),

    nondet txn = CONFIG.txns.oneOf()
    nondet region = CONFIG.regions.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientSendCommit(txn, region, messageId, attemptId),

    nondet txn = CONFIG.txns.oneOf()
    nondet region = CONFIG.regions.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientSendCleanup(txn, region, messageId, attemptId),
    nondet txn = CONFIG.txns.oneOf()
    clientFinishPessimisticRollback(txn),


    nondet envelope = state.clientInbox.oneOf()
    clientHandleResponse(envelope),

    nondet oldAttemptId = CONFIG.attempts.oneOf()
    nondet newAttemptId = CONFIG.attempts.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    clientRetryAttempt(oldAttemptId, newAttemptId, messageId),

    nondet attemptId = CONFIG.attempts.oneOf()
    clientAbandonAttempt(attemptId),

    nondet txn = CONFIG.txns.oneOf()
    clientCrash(txn),

    nondet callerTxn = CONFIG.txns.oneOf()
    nondet targetTxn = CONFIG.txns.oneOf()
    nondet lockedKey = CONFIG.keys.oneOf()
    nondet primary = CONFIG.keys.oneOf()
    nondet physical = 0.to(CONFIG.maxPhysicalTime).oneOf()
    nondet logical = 0.to(CONFIG.maxLogicalTime).oneOf()
    clientBeginRecovery(
      callerTxn,
      targetTxn,
      lockedKey,
      primary,
      { physical: physical, logical: logical }
    ),

    nondet callerTxn = CONFIG.txns.oneOf()
    nondet targetTxn = CONFIG.txns.oneOf()
    nondet key = CONFIG.keys.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientSendCheckTxnStatus(
      callerTxn,
      targetTxn,
      key,
      messageId,
      attemptId
    ),

    nondet callerTxn = CONFIG.txns.oneOf()
    nondet targetTxn = CONFIG.txns.oneOf()
    nondet region = CONFIG.regions.oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientSendCheckSecondaryLocks(
      callerTxn,
      targetTxn,
      region,
      messageId,
      attemptId
    ),

    nondet callerTxn = CONFIG.txns.oneOf()
    nondet targetTxn = CONFIG.txns.oneOf()
    nondet region = CONFIG.regions.oneOf()
    nondet lite = Set(true, false).oneOf()
    nondet pessimistic = Set(true, false).oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientSendResolveLock(
      callerTxn,
      targetTxn,
      region,
      lite,
      pessimistic,
      messageId,
      attemptId
    ),

    nondet txn = CONFIG.txns.oneOf()
    nondet ttl = 0.to(CONFIG.maxTTL).oneOf()
    nondet messageId = CONFIG.messages.oneOf()
    nondet attemptId = CONFIG.attempts.oneOf()
    clientSendHeartbeat(txn, ttl, messageId, attemptId),

    nondet txn = CONFIG.txns.oneOf()
    clientBroadcastPipelinedMinCommitTS(txn),


    nondet wait = state.waits.oneOf()
    detectDeadlock(wait),

    nondet wait = state.waits.oneOf()
    expireWait(wait),

    nondet wait = state.waits.oneOf()
    wakeLockWaiter(wait)
  }

  action step = protocolStep

  val coreWellFormed =
    validConfig(CONFIG) and
      state.physicalTime >= 0 and
      state.physicalTime <= CONFIG.maxPhysicalTime and
      validTimestamp(CONFIG, state.lastTS) and
      state.lastTS.physical <= state.physicalTime and
      state.clients.keys() == CONFIG.txns and
      CONFIG.txns.forall(txn => clientWellFormed(CONFIG, state, txn)) and
      state.decisions.keys() == CONFIG.txns and
      state.attemptRequests.keys() == CONFIG.attempts and
      state.attemptRetryCounts.keys() == CONFIG.attempts and
      CONFIG.attempts.forall(attemptId =>
        state.attemptRetryCounts.get(attemptId) >= 0 and
          state.attemptRetryCounts.get(attemptId) <= CONFIG.maxRetries) and
      state.operationRetryRequests.keys() == CONFIG.txns and
      state.operationRetriesPending.subseteq(CONFIG.txns) and
      CONFIG.txns.forall(txn =>
        not(state.operationRetriesPending.contains(txn)) or {
          val request = state.operationRetryRequests.get(txn)
          request.callerTxn == txn and
            (request.kind == SnapshotReadRpc or
              request.kind == PessimisticLockRpc or
              request.kind == PrewriteRpc or
              request.kind == FlushRpc)
        }) and
      workloadsWellFormed(CONFIG, state) and
      state.history.length() <= CONFIG.maxHistory and
      engineWellFormed(CONFIG, state.engine) and
      networkWellFormed(CONFIG, state)
}
