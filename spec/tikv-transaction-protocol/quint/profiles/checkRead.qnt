module checkRead {
  import types.* from "../types"
  import timestamp.validTimestamp from "../timestamp"
  import constructors.initialState from "../constructors"
  import constructors.emptyLock from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import network.deliverRequest from "../network"
  import network.deliverResponse from "../network"
  import network.markAttemptAccepted from "../network"
  import mvcc.executeSnapshotRead from "../mvcc"
  import coordinator.beginTransaction from "../coordinator"
  import coordinator.beginRead from "../coordinator"
  import coordinator.handleReadResponse from "../coordinator"
  import coordinator.retryOperation from "../coordinator"
  import transitions.serverExecutionEnabled from "../transitions"
  import transitions.finishServerExecution from "../transitions"
  import transitions.clientResponseEnabled from "../transitions"
  import transitions.finishClientResponse from "../transitions"
  import properties.committedVersionReads from "../properties"
  import witnesses.pointReadWitness from "../witnesses"
  import witnesses.batchReadWitness from "../witnesses"
  import witnesses.forwardScanWitness from "../witnesses"
  import witnesses.reverseScanWitness from "../witnesses"

  pure val checkConfig: Config = {
    txns: Set(1, 2),
    keys: Set(1, 2),
    regions: Set(1),
    attempts: Set(1, 2),
    messages: Set(1, 2),
    values: Set(10, 20),
    keyRegions: Map((1, 1), (2, 1)),
    defaultTxn: 1,
    defaultKey: 1,
    defaultRegion: 1,
    defaultAttempt: 1,
    defaultMessage: 1,
    defaultValue: 10,
    maxPhysicalTime: 1,
    maxLogicalTime: 4,
    maxTTL: 1,
    asyncSafeWindow: 1,
    maxHeartbeatFailures: 1,
    maxRetries: 1,
    maxAutomaticCopies: 0,
    maxFlushGeneration: 1,
    maxHistory: 8,
    enableLoss: false,
    enableDuplication: false,
    enableCrash: false,
    enableOnePhaseCommit: false,
    enableAsyncCommit: false,
    enablePessimistic: false,
    enablePipelined: false,
    enableAdvancedLocking: false,
    enableLargeTransactions: false
  }

  pure val oldWrite: WriteRecord = {
    key: 1,
    startTS: { physical: 0, logical: 0 },
    commitTS: { physical: 0, logical: 1 },
    kind: PutWriteKind,
    value: PresentValue(10),
    rollbackProtected: false,
    hasOverlappedRollback: false
  }

  pure val ownerWrite: WriteRecord = {
    key: 1,
    startTS: { physical: 0, logical: 1 },
    commitTS: { physical: 0, logical: 2 },
    kind: PutWriteKind,
    value: PresentValue(20),
    rollbackProtected: false,
    hasOverlappedRollback: false
  }

  pure val uncommittedMutation: MutationSpec = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(20))

  var state: ProtocolState

  action init = {
    nondet shape = Set(
      PointReadShape,
      BatchReadShape,
      ForwardScanShape,
      ReverseScanShape
    ).oneOf()
    nondet lockScenario = 0.to(4).oneOf()
    val readKey = if (shape == ReverseScanShape) 2 else 1
    val initial = initialState(checkConfig)
      .with("lastTS", { physical: 0, logical: 2 })
    val lock = emptyLock(1, 2)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", { physical: 0, logical: 1 })
      .with("ttl", 1)
      .with("kind", PrewriteLockKind)
      .with("mutation", uncommittedMutation)
    val keyLocks = initial.engine.locks.get(1)
      .with(
        "holders",
        if (lockScenario == 0 or lockScenario == 4) Set() else Set(2)
      )
      .with(
        "records",
        if (lockScenario == 0 or lockScenario == 4)
          initial.engine.locks.get(1).records
        else
          initial.engine.locks.get(1).records.set(2, lock)
      )
    val writes = Set(oldWrite).union(
      if (lockScenario == 3 or lockScenario == 4) Set(ownerWrite) else Set()
    )
    val engine = initial.engine
      .with("locks", initial.engine.locks.set(1, keyLocks))
      .with("writes", writes)
    val begun = beginTransaction(
      checkConfig,
      initial.with("engine", engine),
      1,
      false,
      false,
      false,
      false,
      false,
      false
    )
    val reader = begun.clients.get(1).with(
      "resolvedLocks",
      if (lockScenario >= 2) Set(2) else Set()
    )
    val ready = begun.with("clients", begun.clients.set(1, reader))
    val started = beginRead(
      checkConfig,
      ready,
      1,
      readKey,
      shape,
      1,
      1
    )
    val retryClient = started.clients.get(1)
      .with("phase", ActiveClient)
      .with("pendingAttempts", Set())
    val retryReady = started
      .with("clients", started.clients.set(1, retryClient))
      .with("network", Set())
      .with(
        "operationRetryRequests",
        started.operationRetryRequests.set(1, started.attemptRequests.get(1))
      )
      .with("operationRetriesPending", Set(1))
    state' = if (lockScenario == 4) retryReady else started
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

  action executeRead(envelope: Envelope): bool = {
    val result = executeSnapshotRead(checkConfig, state, envelope.request)
    all {
      serverExecutionEnabled(
        checkConfig,
        state,
        envelope,
        SnapshotReadRpc
      ),
      state' = finishServerExecution(state, envelope, result)
    }
  }

  action handleRead(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    all {
      clientResponseEnabled(checkConfig, state, envelope, SnapshotReadRpc),
      state' = finishClientResponse(
        handleReadResponse(accepted, envelope.response),
        envelope
      )
    }
  }

  action retryPendingRead: bool = all {
    state.operationRetriesPending.contains(1),
    state.clients.get(1).phase == ActiveClient,
    state' = retryOperation(checkConfig, state, 1, 2, 2)
  }

  action step = any {
    nondet envelope = state.network.oneOf()
    deliver(envelope),

    nondet envelope = state.serverInbox.oneOf()
    executeRead(envelope),

    nondet envelope = state.clientInbox.oneOf()
    handleRead(envelope),

    retryPendingRead
  }

  val shapeInvariant =
    validTimestamp(checkConfig, state.lastTS) and
      state.history.length() <= checkConfig.maxHistory and
      state.engine.writes.forall(writeRecord =>
        validTimestamp(checkConfig, writeRecord.startTS) and
          validTimestamp(checkConfig, writeRecord.commitTS))
  val committedReadInvariant = committedVersionReads(checkConfig, state)
  val invariant = shapeInvariant and committedReadInvariant

  val pointReadReached = pointReadWitness(checkConfig, state)
  val batchReadReached = batchReadWitness(checkConfig, state)
  val forwardScanReached = forwardScanWitness(checkConfig, state)
  val reverseScanReached = reverseScanWitness(checkConfig, state)
  val lockConflictReached = state.history.indices().exists(index =>
    state.history[index].outcome == OutcomeLocked)
  val resolvedLockReadReached =
    state.attemptRequests.get(1).resolvedLocks.contains(2) and
      state.history.indices().exists(index =>
        state.history[index].kind == ReadReturnEvent)
  val committedLockReadReached =
    state.engine.writes.contains(ownerWrite) and
      state.engine.locks.get(1).holders.contains(2) and
      state.history.indices().exists(index =>
        state.history[index].kind == ReadReturnEvent and
          state.history[index].value == PresentValue(20))
  val readRetryReached =
    state.history.select(event =>
      event.kind == RpcSendEvent and
        event.rpcKind == SnapshotReadRpc).length() >= 2 and
      state.clients.get(1).lastRead == PresentValue(20) and
      not(state.operationRetriesPending.contains(1))
}

