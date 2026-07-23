module checkPessimistic {
  import types.* from "../types"
  import timestamp.zeroTS from "../timestamp"
  import constructors.initialState from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import network.deliverRequest from "../network"
  import network.deliverResponse from "../network"
  import network.markAttemptAccepted from "../network"
  import network.attemptFree from "../network"
  import network.messageIdFree from "../network"
  import mvcc.executePessimisticLock from "../mvcc"
  import mvcc.executeRequest from "../mvcc"
  import coordinator.beginTransaction from "../coordinator"
  import coordinator.beginPessimisticLock from "../coordinator"
  import coordinator.handlePessimisticLockResponse from "../coordinator"
  import coordinator.prepareCommit from "../coordinator"
  import coordinator.prewriteRequestFor from "../coordinator"
  import coordinator.sendRequest from "../coordinator"
  import coordinator.sendPrewriteLikeRequest from "../coordinator"
  import coordinator.retryOperation from "../coordinator"
  import coordinator.handleResponse from "../coordinator"
  import coordinator.deadlockExists from "../coordinator"
  import coordinator.abortDeadlockedWaiter from "../coordinator"
  import coordinator.timeoutWaiter from "../coordinator"
  import coordinator.waiterCanWake from "../coordinator"
  import coordinator.waitHandlingEnabled from "../coordinator"
  import history.canRecord from "../history"
  import coordinator.wakeWaiter from "../coordinator"
  import transitions.serverExecutionEnabled from "../transitions"
  import transitions.finishServerExecution from "../transitions"
  import transitions.clientResponseEnabled from "../transitions"
  import transitions.finishClientResponse from "../transitions"
  import properties.pessimisticLockCompatibility from "../properties"
  import witnesses.sharedLockWitness from "../witnesses"
  import witnesses.fairWaitWitness from "../witnesses"
  import witnesses.deadlockWitness from "../witnesses"
  import witnesses.timeoutWitness from "../witnesses"

  pure val checkConfig: Config = {
    txns: Set(1, 2),
    keys: Set(1, 2),
    regions: Set(1),
    attempts: Set(1, 2, 3),
    messages: Set(1, 2, 3),
    values: Set(10),
    keyRegions: Map((1, 1), (2, 1)),
    defaultTxn: 1,
    defaultKey: 1,
    defaultRegion: 1,
    defaultAttempt: 1,
    defaultMessage: 1,
    defaultValue: 10,
    maxPhysicalTime: 1,
    maxLogicalTime: 8,
    maxTTL: 2,
    asyncSafeWindow: 1,
    maxHeartbeatFailures: 1,
    maxRetries: 0,
    maxAutomaticCopies: 0,
    maxFlushGeneration: 1,
    maxHistory: 16,
    enableLoss: false,
    enableDuplication: false,
    enableCrash: false,
    enableOnePhaseCommit: false,
    enableAsyncCommit: false,
    enablePessimistic: true,
    enablePipelined: false,
    enableAdvancedLocking: true,
    enableLargeTransactions: false
  }

  pure val lockMutation: MutationSpec = emptyMutation
    .with("operation", LockMutationOp)


  pure val putMutation: MutationSpec = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))
    .with("pessimisticAction", DoPessimisticCheck)
  pure val committedValue: WriteRecord = {
    key: 1,
    startTS: zeroTS,
    commitTS: { physical: 0, logical: 1 },
    kind: PutWriteKind,
    value: PresentValue(10),
    rollbackProtected: false,
    hasOverlappedRollback: false
  }

  pure val aggressiveValue: WriteRecord = committedValue
    .with("commitTS", { physical: 0, logical: 3 })

  pure def seedLockRequest(
    state: ProtocolState,
    txn: int,
    key: int,
    forUpdateTS: Timestamp,
    mode: LockMode,
    mutation: MutationSpec
  ): RpcRequest = {
    val client = state.clients.get(txn)
    emptyRequest(checkConfig)
      .with("kind", PessimisticLockRpc)
      .with("txn", txn)
      .with("callerTxn", txn)
      .with("region", checkConfig.keyRegions.get(key))
      .with("keys", Set(key))
      .with("primary", key)
      .with("startTS", client.startTS)
      .with("forUpdateTS", forUpdateTS)
      .with("lockMode", mode)
      .with(
        "mutations",
        emptyRequest(checkConfig).mutations.set(
          key,
          mutation.with("pessimisticAction", DoPessimisticCheck)
        )
      )
  }

  pure def applySeedLock(
    state: ProtocolState,
    txn: int,
    key: int,
    forUpdateTS: Timestamp,
    mutation: MutationSpec,
    result: ServerResult
  ): ProtocolState = {
    val client = state.clients.get(txn)
      .with("primary", if (state.clients.get(txn).primaryEstablished)
        state.clients.get(txn).primary
      else
        key)
      .with("primaryEstablished", true)
      .with("forUpdateTS", forUpdateTS)
      .with(
        "forUpdateTSChecks",
        state.clients.get(txn).forUpdateTSChecks.set(key, forUpdateTS)
      )
      .with(
        "mutations",
        state.clients.get(txn).mutations.set(key, mutation)
      )
      .with(
        "pessimisticLocked",
        state.clients.get(txn).pessimisticLocked.union(Set(key))
      )
    state
      .with("lastTS", result.lastTS)
      .with("engine", result.engine)
      .with("decisions", result.decisions)
      .with("waits", result.waits)
      .with("resolutions", result.resolutions)
      .with("clients", state.clients.set(txn, client))
  }

  var state: ProtocolState
  var scenario: int

  action init = {
    nondet selected = 0.to(8).oneOf()
    nondet valuePresent = Set(true, false).oneOf()
    nondet returnValues = Set(true, false).oneOf()
    nondet checkExistence = Set(true, false).oneOf()
    nondet onlyIfExists = Set(true, false).oneOf()
    val initial = initialState(checkConfig)
      .with("lastTS", { physical: 0, logical: 1 })
    val baseEngine = initial.engine.with(
      "writes",
      if (valuePresent) Set(committedValue) else Set()
    )
    val dataEngine = if (selected == 6)
      baseEngine.with("writes", Set(aggressiveValue))
    else
      baseEngine
    val dataState = initial.with("engine", dataEngine)
    val holderMode = if (selected == 2)
      SharedLockMode
    else
      ExclusiveLockMode
    val commandHolderBegun = beginTransaction(
      checkConfig,
      dataState,
      2,
      true,
      false,
      false,
      false,
      false,
      selected == 2
    )
    val commandHolderForUpdateTS =
      commandHolderBegun.clients.get(2).forUpdateTS
    val commandHolderRequest = seedLockRequest(
      commandHolderBegun,
      2,
      1,
      commandHolderForUpdateTS,
      holderMode,
      lockMutation
    )
    val commandHolderResult = executePessimisticLock(
      checkConfig,
      commandHolderBegun,
      commandHolderRequest
    )
    val commandHolderState = applySeedLock(
      commandHolderBegun,
      2,
      1,
      commandHolderForUpdateTS,
      lockMutation.with("pessimisticAction", DoPessimisticCheck),
      commandHolderResult
    )
    val commandBase = if (selected == 1 or selected == 2)
      commandHolderState
    else
      dataState
    val begun = beginTransaction(
      checkConfig,
      commandBase,
      1,
      true,
      false,
      false,
      selected >= 6,
      selected >= 3 and selected <= 5,
      selected == 2
    )
    val commandState = beginPessimisticLock(
      checkConfig,
      begun,
      1,
      1,
      lockMutation,
      if (selected == 1) 1 else 0,
      returnValues,
      checkExistence,
      onlyIfExists,
      1,
      1
    )
    val ownForUpdateTS = begun.clients.get(1).forUpdateTS
    val ownRequest = seedLockRequest(
      begun,
      1,
      1,
      ownForUpdateTS,
      ExclusiveLockMode,
      putMutation
    )
    val ownResult = executePessimisticLock(
      checkConfig,
      begun,
      ownRequest
    )
    val prewriteBase = applySeedLock(
      begun,
      1,
      1,
      ownForUpdateTS,
      putMutation,
      ownResult
    )
    val prepared = prepareCommit(
      checkConfig,
      prewriteBase,
      1,
      RequestNormalCommit
    )
    val prewriteRequest =
      prewriteRequestFor(checkConfig, prepared, 1, 1)
        .with(
          "expectedForUpdateTS",
          prepared.clients.get(1).forUpdateTSChecks.set(
            1,
            if (selected == 8)
              { physical: 0, logical: 1 }
            else
              prepared.clients.get(1).forUpdateTS
          )
        )
    val prewriteState =
      sendPrewriteLikeRequest(checkConfig, prepared, 1, 1, prewriteRequest)
    val directedBegun1 = beginTransaction(
      checkConfig,
      initial,
      1,
      true,
      false,
      false,
      false,
      selected == 4,
      false
    )
    val directedBegun = beginTransaction(
      checkConfig,
      directedBegun1,
      2,
      true,
      false,
      false,
      false,
      false,
      false
    )
    val holder1ForUpdateTS = { physical: 0, logical: 4 }
    val holder2ForUpdateTS = { physical: 0, logical: 5 }
    val seedMutation = lockMutation.with("pessimisticAction", DoPessimisticCheck)
    val holder1Request = seedLockRequest(
      directedBegun,
      1,
      1,
      holder1ForUpdateTS,
      ExclusiveLockMode,
      seedMutation
    )
    val holder1Result = executePessimisticLock(
      checkConfig,
      directedBegun,
      holder1Request
    )
    val withHolder1 = applySeedLock(
      directedBegun,
      1,
      1,
      holder1ForUpdateTS,
      seedMutation,
      holder1Result
    )
    val holder2Request = seedLockRequest(
      withHolder1,
      2,
      2,
      holder2ForUpdateTS,
      ExclusiveLockMode,
      seedMutation
    )
    val holder2Result = executePessimisticLock(
      checkConfig,
      withHolder1,
      holder2Request
    )
    val withBothHolders = applySeedLock(
      withHolder1,
      2,
      2,
      holder2ForUpdateTS,
      seedMutation,
      holder2Result
    )
    val singleHolderRequest = seedLockRequest(
      directedBegun,
      2,
      1,
      holder2ForUpdateTS,
      ExclusiveLockMode,
      seedMutation
    )
    val singleHolderResult = executePessimisticLock(
      checkConfig,
      directedBegun,
      singleHolderRequest
    )
    val withSingleHolder = applySeedLock(
      directedBegun,
      2,
      1,
      holder2ForUpdateTS,
      seedMutation,
      singleHolderResult
    )
    val directedBase = (if (selected == 5)
      withBothHolders
    else
      withSingleHolder)
      .with("lastTS", { physical: 0, logical: 5 })
    val firstWaitSent = beginPessimisticLock(
      checkConfig,
      directedBase,
      1,
      if (selected == 5) 2 else 1,
      lockMutation,
      1,
      false,
      false,
      false,
      1,
      1
    )
    val waitsSent = if (selected == 5)
      beginPessimisticLock(
        checkConfig,
        firstWaitSent,
        2,
        1,
        lockMutation,
        1,
        false,
        false,
        false,
        2,
        2
      )
    else
      firstWaitSent
    val rollbackRequest = emptyRequest(checkConfig)
      .with("kind", PessimisticRollbackRpc)
      .with("txn", 2)
      .with("callerTxn", 2)
      .with("region", 1)
      .with("keys", Set(1))
      .with("primary", 1)
      .with("startTS", directedBase.clients.get(2).startTS)
      .with("forUpdateTS", holder2ForUpdateTS)
    val directedState = if (selected == 4)
      sendRequest(checkConfig, waitsSent, 2, 2, rollbackRequest)
    else
      waitsSent
    all {
      (selected != 1 and selected != 2) or
        commandHolderResult.response.outcome == OutcomeOk,
      selected < 7 or ownResult.response.outcome == OutcomeOk,
      (selected < 3 or selected > 5) or
        (if (selected == 5)
          holder1Result.response.outcome == OutcomeOk and
            holder2Result.response.outcome == OutcomeOk
        else
          singleHolderResult.response.outcome == OutcomeOk),
      scenario' = selected,
      state' = if (selected <= 2 or selected == 6)
        commandState
      else if (selected >= 7)
        prewriteState
      else
        directedState
    }
  }

  action deliver(envelope: Envelope): bool = any {
    all {
      state.network.contains(envelope),
      envelope.direction == RequestDirection,
      state' = deliverRequest(state, envelope)
    },
    all {
      state.network.contains(envelope),
      envelope.direction == ResponseDirection,
      state' = deliverResponse(state, envelope)
    }
  }

  action executeCommand(envelope: Envelope): bool = {
    val result = executeRequest(checkConfig, state, envelope.request)
    all {
      serverExecutionEnabled(
        checkConfig,
        state,
        envelope,
        envelope.request.kind
      ),
      state' = finishServerExecution(state, envelope, result)
    }
  }

  action handleCommand(envelope: Envelope): bool = all {
    clientResponseEnabled(
      checkConfig,
      state,
      envelope,
      envelope.response.request.kind
    ),
    state' = handleResponse(checkConfig, state, envelope)
  }

  action timeout(wait: WaitRecord): bool = all {
    state.waits.contains(wait),
    waitHandlingEnabled(state, wait),
    state.physicalTime >= wait.deadline,
    canRecord(checkConfig, state),
    state' = timeoutWaiter(state, wait)
  }

  action wake(wait: WaitRecord): bool = all {
    waitHandlingEnabled(state, wait),
    state.waits.contains(wait),
    waiterCanWake(state, wait),
    state' = wakeWaiter(state, wait)
  }

  action retryPendingOperation: bool = all {
    state.operationRetriesPending.contains(1),
    state.clients.get(1).phase == ActiveClient,
    state.clients.get(1).pendingAttempts.size() == 0,
    attemptFree(checkConfig, state, 3),
    messageIdFree(checkConfig, state, 3),
    canRecord(checkConfig, state),
    state' = retryOperation(checkConfig, state, 1, 3, 3)
  }

  action resolveDeadlock(wait: WaitRecord): bool = all {
    state.waits.contains(wait),
    deadlockExists(state, wait),
    waitHandlingEnabled(state, wait),
    canRecord(checkConfig, state),
    state' = abortDeadlockedWaiter(state, wait)
  }

  action advanceTimeoutClock: bool = all {
    scenario == 3,
    state.physicalTime < checkConfig.maxPhysicalTime,
    state' = state.with("physicalTime", state.physicalTime + 1)
  }

  action step = all {
    scenario' = scenario,
    if (scenario == 4 and
      state.operationRetriesPending.contains(1) and
      state.clients.get(1).phase == ActiveClient) {
      retryPendingOperation
    } else {
      any {
        nondet envelope = state.network.oneOf()
        deliver(envelope),

        nondet envelope = state.serverInbox.oneOf()
        executeCommand(envelope),

        nondet envelope = state.clientInbox.oneOf()
        handleCommand(envelope),

        nondet wait = state.waits.oneOf()
        any {
          timeout(wait),
          wake(wait),
          resolveDeadlock(wait)
        },

        retryPendingOperation,

        advanceTimeoutClock
      }
    }
  }

  val lockCompatibilityInvariant =
    pessimisticLockCompatibility(checkConfig, state)
  val invariant = lockCompatibilityInvariant

  val lockAcquiredReached =
    state.history.indices().exists(index =>
      state.history[index].kind == RpcExecuteEvent and
        state.history[index].rpcKind == PessimisticLockRpc and
        state.history[index].txn == 1 and
        state.history[index].outcome == OutcomeOk)
  val waitReached = state.history.indices().exists(index =>
    state.history[index].kind == RpcExecuteEvent and
      state.history[index].rpcKind == PessimisticLockRpc and
      state.history[index].outcome == OutcomeWait)
  val timeoutReached =
    scenario == 3 and waitReached and timeoutWitness(state)
  val fairWakeReached =
    scenario == 4 and waitReached and state.waits.size() == 0 and
      state.clients.get(1).phase == ActiveClient and
      state.operationRetriesPending.contains(1)
  val lockRetryReached =
    scenario == 4 and waitReached and
      state.clients.get(1).pessimisticLocked.contains(1) and
      not(state.operationRetriesPending.contains(1)) and
      lockAcquiredReached
  val deadlockReached =
    scenario == 5 and deadlockWitness(state) and
      state.history.select(event =>
        event.kind == RpcExecuteEvent and
          event.rpcKind == PessimisticLockRpc and
          event.outcome == OutcomeWait).length() >= 2
  val sharedLockReached = sharedLockWitness(checkConfig, state)
  val fairWaitReached =
    scenario == 4 and waitReached and fairWaitWitness(state)
  val returnedValueReached = state.clients.get(1).lastRead == PresentValue(10)
  val aggressiveLockReached =
    scenario == 6 and
      state.clients.get(1).maxLockedWithConflictTS ==
        { physical: 0, logical: 3 } and
      state.clients.get(1).forUpdateTSChecks.get(1) ==
        { physical: 0, logical: 3 } and
      state.clients.get(1).pessimisticLocked.contains(1)
  val pessimisticPrewriteReached =
    scenario == 7 and state.history.indices().exists(index =>
      state.history[index].rpcKind == PrewriteRpc and
        state.history[index].kind == RpcExecuteEvent and
        state.history[index].outcome == OutcomeOk)
  val stalePessimisticPrewriteRejectedReached =
    scenario == 8 and state.history.indices().exists(index =>
      state.history[index].rpcKind == PrewriteRpc and
        state.history[index].kind == RpcExecuteEvent and
        state.history[index].outcome == OutcomePessimisticLockNotFound)
  val onlyIfExistsSkippedReached =
    state.attemptRequests.get(1).onlyIfExists and
      state.clientInbox.size() == 0 and
      state.network.size() == 0 and
      state.serverInbox.size() == 0 and
      not(state.engine.locks.get(1).holders.contains(1))
}
