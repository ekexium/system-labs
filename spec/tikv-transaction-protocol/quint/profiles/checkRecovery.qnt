module checkRecovery {
  import types.* from "../types"
  import timestamp.zeroTS from "../timestamp"
  import constructors.initialState from "../constructors"
  import constructors.emptyLock from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import engine.removeLock from "../engine"
  import network.deliverRequest from "../network"
  import network.deliverResponse from "../network"
  import network.markAttemptAccepted from "../network"
  import mvcc.executeCleanup from "../mvcc"
  import mvcc.executeCheckTxnStatus from "../mvcc"
  import mvcc.executeCheckSecondaryLocks from "../mvcc"
  import mvcc.executeResolveLock from "../mvcc"
  import mvcc.executeHeartbeat from "../mvcc"
  import mvcc.executePrewrite from "../mvcc"
  import coordinator.heartbeatRequestFor from "../coordinator"
  import coordinator.cleanupRequestFor from "../coordinator"
  import coordinator.checkTxnStatusRequestFor from "../coordinator"
  import coordinator.checkSecondaryLocksRequestFor from "../coordinator"
  import coordinator.resolveLockRequestFor from "../coordinator"
  import coordinator.sendRequest from "../coordinator"
  import coordinator.prewriteRequestFor from "../coordinator"
  import coordinator.retryOperation from "../coordinator"
  import coordinator.handleCleanupResponse from "../coordinator"
  import coordinator.handleStatusResponse from "../coordinator"
  import coordinator.handleSecondaryStatusResponse from "../coordinator"
  import coordinator.handleResolveResponse from "../coordinator"
  import coordinator.handleHeartbeatResponse from "../coordinator"
  import coordinator.handlePrewriteResponse from "../coordinator"
  import coordinator.responseCommitTimestampAvailable from "../coordinator"
  import transitions.serverExecutionEnabled from "../transitions"
  import transitions.finishServerExecution from "../transitions"
  import transitions.clientResponseEnabled from "../transitions"
  import transitions.finishClientResponse from "../transitions"
  import safety.commitTimestampsOrdered from "../safety"
  import properties.primaryRecoveryConsistency from "../properties"
  import properties.rollbackProtection from "../properties"
  import properties.uniqueCommittedWrites from "../properties"
  import witnesses.ttlExpirationWitness from "../witnesses"
  import witnesses.committedLockResolutionWitness from "../witnesses"
  import witnesses.rolledBackLockResolutionWitness from "../witnesses"

  pure val checkConfig: Config = {
    txns: Set(1, 2),
    keys: Set(1, 2),
    regions: Set(1),
    attempts: Set(1),
    messages: Set(1),
    values: Set(10),
    keyRegions: Map((1, 1), (2, 1)),
    defaultTxn: 1,
    defaultKey: 1,
    defaultRegion: 1,
    defaultAttempt: 1,
    defaultMessage: 1,
    defaultValue: 10,
    maxPhysicalTime: 3,
    maxLogicalTime: 4,
    maxTTL: 3,
    asyncSafeWindow: 1,
    maxHeartbeatFailures: 1,
    maxRetries: 0,
    maxAutomaticCopies: 0,
    maxFlushGeneration: 1,
    maxHistory: 12,
    enableLoss: false,
    enableDuplication: false,
    enableCrash: false,
    enableOnePhaseCommit: false,
    enableAsyncCommit: true,
    enablePessimistic: true,
    enablePipelined: false,
    enableAdvancedLocking: false,
    enableLargeTransactions: true
  }

  pure val mutation: MutationSpec = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))

  pure def targetLock(
    key: int,
    kind: LockKind,
    asyncCommit: bool
  ): LockRecord = emptyLock(key, 2)
    .with("active", true)
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("ttl", 1)
    .with("kind", kind)
    .with("mutation", mutation)
    .with("forUpdateTS", { physical: 0, logical: 1 })
    .with("minCommitTS", { physical: 0, logical: 2 })
    .with("useAsyncCommit", asyncCommit)
    .with("secondaries", Set(2))

  pure val primaryCommit: WriteRecord = {
    key: 1,
    startTS: { physical: 0, logical: 1 },
    commitTS: { physical: 0, logical: 3 },
    kind: PutWriteKind,
    value: PresentValue(10),
    rollbackProtected: false,
    hasOverlappedRollback: false
  }

  pure val primaryRollback: WriteRecord = {
    key: 1,
    startTS: { physical: 0, logical: 1 },
    commitTS: { physical: 0, logical: 1 },
    kind: RollbackWriteKind,
    value: MissingValue,
    rollbackProtected: true,
    hasOverlappedRollback: false
  }

  var state: ProtocolState
  var scenario: int

  action init = {
    nondet selected = 0.to(12).oneOf()
    val initial = initialState(checkConfig)
      .with("lastTS", { physical: 0, logical: 4 })
      .with(
        "physicalTime",
        if (selected == 1 or selected == 12) 1
        else if (selected == 2 or selected == 8) 2
        else 0
      )
    val caller = initial.clients.get(1)
      .with("phase", ActiveClient)
      .with(
        "recoveryTargetTxn",
        if (selected == 12)
          initial.clients.get(1).recoveryTargetTxn
        else
          2
      )
      .with(
        "startTS",
        if (selected == 12)
          { physical: 0, logical: 3 }
        else
          { physical: 0, logical: 4 }
      )
      .with(
        "readTS",
        if (selected == 12)
          { physical: 0, logical: 3 }
        else
          { physical: 0, logical: 4 }
      )
      .with("recoveryPrimary", 1)
      .with("recoveryLockedKey", 2)
      .with(
        "recoveryStartTS",
        if (selected == 12)
          zeroTS
        else
          { physical: 0, logical: 1 }
      )
      .with(
        "recoverySecondaries",
        if (selected == 12) Set() else Set(2)
      )
      .with(
        "recoveryLockKind",
        if (selected == 7) PessimisticLockKind else PrewriteLockKind
      )
      .with(
        "recoveryForUpdateTS",
        if (selected == 12)
          zeroTS
        else
          { physical: 0, logical: 1 }
      )
      .with("recoveryLockTxnSize", if (selected == 12) 0 else 2)
      .with(
        "recoveryAsyncCommitAllowed",
        selected == 4 or selected == 10
      )
      .with(
        "recoveryPrimaryChecked",
        Set(5, 6, 10).contains(selected)
      )
      .with(
        "recoveryPrimaryRolledBack",
        selected == 6
      )
      .with(
        "recoveryPrimaryCommitTS",
        if (selected == 5 or selected == 10)
          { physical: 0, logical: 3 }
        else
          zeroTS
      )
      .with(
        "primary",
        if (selected == 12) 1 else initial.clients.get(1).primary
      )
      .with(
        "mutations",
        if (selected == 12)
          initial.clients.get(1).mutations.set(1, mutation)
        else
          initial.clients.get(1).mutations
      )
      .with(
        "pendingRegions",
        if (selected == 12) Set(1) else Set()
      )
      .with(
        "prewriteSent",
        if (selected == 12) Set(1) else Set()
      )
      .with(
        "commitTS",
        if (selected == 12)
          { physical: 0, logical: 4 }
        else
          zeroTS
      )
    val asyncCommit = selected == 4 or selected == 10
    val target = initial.clients.get(2)
      .with("phase", PrewritingClient)
      .with("startTS", { physical: 0, logical: 1 })
      .with("readTS", { physical: 0, logical: 1 })
      .with("primary", 1)
      .with("mutations", initial.clients.get(2).mutations
        .set(1, mutation)
        .set(2, mutation))
      .with("prewritten", Set(1, 2))
      .with("commitTS", { physical: 0, logical: 3 })
      .with("ttl", 1)
      .with("minCommitTS", { physical: 0, logical: 2 })
      .with("mode", if (asyncCommit) AsyncCommitMode else NormalCommitMode)
      .with("pessimistic", selected == 7)
    val clients = initial.clients.set(1, caller).set(2, target)
    val lockKind = if (selected == 7)
      PessimisticLockKind
    else
      PrewriteLockKind
    val lock1 = targetLock(1, lockKind, asyncCommit)
      .with("ttl", if (selected == 11) 0 else 1)
    val lock2 = targetLock(2, lockKind, asyncCommit)
      .with("ttl", if (selected == 11) 0 else 1)
    val keyLocks1 = initial.engine.locks.get(1)
      .with("holders", Set(2))
      .with("records", initial.engine.locks.get(1).records.set(2, lock1))
    val keyLocks2 = initial.engine.locks.get(2)
      .with("holders", Set(2))
      .with("records", initial.engine.locks.get(2).records.set(2, lock2))
    val locks = initial.engine.locks
      .set(1, keyLocks1)
      .set(2, keyLocks2)
    val lockedEngine = initial.engine.with("locks", locks)
    val primarySettledEngine =
      if (selected == 5 or selected == 10) {
        val unlocked = removeLock(lockedEngine, 1, 2)
        unlocked.with(
          "writes",
          unlocked.writes.union(Set(primaryCommit))
        )
      } else if (selected == 6) {
        val unlocked = removeLock(lockedEngine, 1, 2)
        unlocked.with(
          "writes",
          unlocked.writes.union(Set(primaryRollback))
        )
      } else {
        lockedEngine
      }
    val engine = if (selected == 3 or selected == 12)
      initial.engine
    else
      primarySettledEngine
    val decision = if (selected == 5 or selected == 10)
      CommittedDecision({ physical: 0, logical: 3 })
    else if (selected == 6)
      RolledBackDecision
    else
      UndecidedDecision
    val prepared = initial
      .with("clients", clients)
      .with("engine", engine)
      .with("decisions", initial.decisions.set(2, decision))
    val retryRequest = prewriteRequestFor(checkConfig, prepared, 1, 1)
    val retryPrepared = prepared
      .with(
        "operationRetryRequests",
        prepared.operationRetryRequests.set(1, retryRequest)
      )
      .with("operationRetriesPending", Set(1))
    val request = if (selected == 0)
      heartbeatRequestFor(checkConfig, prepared, 2, 2)
    else if (selected <= 3 or selected == 11)
      checkTxnStatusRequestFor(checkConfig, prepared, 1, 2, 1)
    else if (selected == 4)
      checkSecondaryLocksRequestFor(checkConfig, prepared, 1, 2, 1)
    else if (selected == 5 or selected == 10)
      resolveLockRequestFor(checkConfig, prepared, 1, 2, 1, false, false)
    else if (selected == 6)
      resolveLockRequestFor(checkConfig, prepared, 1, 2, 1, true, false)
    else if (selected == 7)
      resolveLockRequestFor(checkConfig, prepared, 1, 2, 1, false, true)
    else
      cleanupRequestFor(checkConfig, prepared, 2, 1)
    all {
      scenario' = selected,
      state' = if (selected == 12)
        retryPrepared
      else
        sendRequest(checkConfig, prepared, 1, 1, request)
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

  def executeRecoveryRequest(request: RpcRequest): ServerResult =
    if (request.kind == CheckTxnStatusRpc)
      executeCheckTxnStatus(checkConfig, state, request)
    else if (request.kind == CheckSecondaryLocksRpc)
      executeCheckSecondaryLocks(checkConfig, state, request)
    else if (request.kind == ResolveLockRpc or
      request.kind == ResolveLockLiteRpc or
      request.kind == ResolvePessimisticRpc)
      executeResolveLock(checkConfig, state, request)
    else if (request.kind == HeartbeatRpc)
      executeHeartbeat(checkConfig, state, request)
    else if (request.kind == PrewriteRpc)
      executePrewrite(checkConfig, state, request)
    else
      executeCleanup(checkConfig, state, request)

  action executeRecovery(envelope: Envelope): bool = {
    val request = envelope.request
    val result = executeRecoveryRequest(request)
    all {
      Set(
        CheckTxnStatusRpc,
        CheckSecondaryLocksRpc,
        ResolveLockRpc,
        ResolveLockLiteRpc,
        ResolvePessimisticRpc,
        HeartbeatRpc,
        CleanupRpc,
        PrewriteRpc
      ).contains(request.kind),
      serverExecutionEnabled(checkConfig, state, envelope, request.kind),
      state' = finishServerExecution(state, envelope, result)
    }
  }

  pure def applyRecoveryResponse(
    accepted: ProtocolState,
    response: RpcResponse
  ): ProtocolState =
    if (response.request.kind == CheckTxnStatusRpc)
      handleStatusResponse(checkConfig, accepted, response)
    else if (response.request.kind == CheckSecondaryLocksRpc)
      handleSecondaryStatusResponse(checkConfig, accepted, response)
    else if (response.request.kind == ResolveLockRpc or
      response.request.kind == ResolveLockLiteRpc or
      response.request.kind == ResolvePessimisticRpc)
      handleResolveResponse(checkConfig, accepted, response)
    else if (response.request.kind == HeartbeatRpc)
      handleHeartbeatResponse(accepted, response)
    else if (response.request.kind == PrewriteRpc)
      handlePrewriteResponse(checkConfig, accepted, response)
    else
      handleCleanupResponse(accepted, response)

  action handleRecovery(envelope: Envelope): bool = {
    val requestKind = envelope.response.request.kind
    val accepted = markAttemptAccepted(state, envelope)
    all {
      clientResponseEnabled(checkConfig, state, envelope, requestKind),
      responseCommitTimestampAvailable(
        checkConfig,
        state,
        envelope.response
      ),
      state' = finishClientResponse(
        applyRecoveryResponse(accepted, envelope.response),
        envelope
      )
    }
  }

  action retryPendingPrewrite = all {
    scenario == 12,
    state.operationRetriesPending.contains(1),
    state' = retryOperation(checkConfig, state, 1, 1, 1)
  }

  action step = all {
    scenario' = scenario,
    any {
      retryPendingPrewrite,
      nondet envelope = state.network.oneOf()
      deliver(envelope),

      nondet envelope = state.serverInbox.oneOf()
      executeRecovery(envelope),

      nondet envelope = state.clientInbox.oneOf()
      handleRecovery(envelope)
    }
  }

  val timestampInvariant = commitTimestampsOrdered(checkConfig, state)
  val recoveryInvariant = primaryRecoveryConsistency(checkConfig, state)
  val rollbackInvariant = rollbackProtection(checkConfig, state)
  val uniqueWritesInvariant = uniqueCommittedWrites(checkConfig, state)
  val invariant =
    timestampInvariant and
      recoveryInvariant and
      rollbackInvariant and
      uniqueWritesInvariant

  val heartbeatReached =
    scenario == 0 and state.engine.locks.get(1).records.get(2).ttl == 2
  val statusAliveReached =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeTtlAlive)
  val ttlExpiredReached = ttlExpirationWitness(state)
  val zeroTtlResolutionReached =
    scenario == 11 and ttlExpirationWitness(state)
  val minCommitTSPushedReached =
    scenario == 1 and
      state.engine.locks.get(1).records.get(2).minCommitTS ==
        { physical: 1, logical: 4 }
  val statusNotFoundReached =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeTxnNotFound)
  val secondaryStatusReached =
    state.history.indices().exists(index =>
      state.history[index].rpcKind == CheckSecondaryLocksRpc and
        state.history[index].kind == RpcExecuteEvent)
  val committedResolutionReached = committedLockResolutionWitness(state)
  val rolledBackResolutionReached = rolledBackLockResolutionWitness(state)
  val liteResolutionReached = state.resolutions.exists(resolution =>
    resolution.kind == LiteResolution)
  val pessimisticResolutionReached = state.resolutions.exists(resolution =>
    resolution.kind == PessimisticResolution)
  val asyncResolutionReached = state.resolutions.exists(resolution =>
    resolution.kind == AsyncResolution)
  val prewriteRetryReached =
    scenario == 12 and
      state.clients.get(1).prewritten.contains(1) and
      state.history.indices().exists(index =>
        state.history[index].rpcKind == PrewriteRpc and
          state.history[index].kind == RpcExecuteEvent and
          state.history[index].outcome == OutcomeOk)
}
