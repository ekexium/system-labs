module checkLifetime {
  import types.* from "../types"
  import timestamp.validTimestamp from "../timestamp"
  import constructors.initialState from "../constructors"
  import constructors.emptyLock from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import network.attemptFree from "../network"
  import network.messageIdFree from "../network"
  import network.deliverRequest from "../network"
  import network.deliverResponse from "../network"
  import network.markAttemptAccepted from "../network"
  import history.canRecord from "../history"
  import mvcc.executeHeartbeat from "../mvcc"
  import coordinator.beginTransaction from "../coordinator"
  import coordinator.heartbeatRequestFor from "../coordinator"
  import coordinator.sendRequest from "../coordinator"
  import coordinator.handleHeartbeatResponse from "../coordinator"
  import coordinator.transactionLifetimeExpired from "../coordinator"
  import coordinator.expireTransactionLifetime from "../coordinator"
  import transitions.serverExecutionEnabled from "../transitions"
  import transitions.finishServerExecution from "../transitions"
  import transitions.clientResponseEnabled from "../transitions"
  import transitions.finishClientResponse from "../transitions"
  import safety.commitTimestampsOrdered from "../safety"
  import properties.rollbackProtection from "../properties"

  pure val checkConfig: Config = {
    txns: Set(1),
    keys: Set(1),
    regions: Set(1),
    attempts: Set(1),
    messages: Set(1),
    values: Set(10),
    keyRegions: Map((1, 1)),
    defaultTxn: 1,
    defaultKey: 1,
    defaultRegion: 1,
    defaultAttempt: 1,
    defaultMessage: 1,
    defaultValue: 10,
    maxPhysicalTime: 4,
    maxLogicalTime: 3,
    maxTTL: 3,
    asyncSafeWindow: 1,
    maxHeartbeatFailures: 1,
    maxRetries: 0,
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
    enableLargeTransactions: true
  }

  var state: ProtocolState

  action init = {
    val begun = beginTransaction(
      checkConfig,
      initialState(checkConfig),
      1,
      false,
      true,
      false,
      false,
      false,
      false
    )
    val mutation = emptyMutation
      .with("operation", PutMutationOp)
      .with("value", PresentValue(10))
    val client = begun.clients.get(1)
      .with("phase", PrewritingClient)
      .with("primary", 1)
      .with("ttl", 1)
      .with("mutations", begun.clients.get(1).mutations.set(1, mutation))
    val lock = emptyLock(1, 1)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", client.startTS)
      .with("ttl", client.ttl)
      .with("kind", PrewriteLockKind)
      .with("mutation", mutation)
    val keyLocks = begun.engine.locks.get(1)
      .with("holders", Set(1))
      .with("records", begun.engine.locks.get(1).records.set(1, lock))
    state' = begun
      .with("clients", begun.clients.set(1, client))
      .with(
        "engine",
        begun.engine.with("locks", begun.engine.locks.set(1, keyLocks))
      )
  }

  action sendHeartbeat(
    messageId: int,
    attemptId: int,
    ttl: int
  ): bool = {
    val request = heartbeatRequestFor(checkConfig, state, 1, ttl)
    all {
      ttl >= state.clients.get(1).ttl,
      ttl <= checkConfig.maxTTL,
      attemptFree(checkConfig, state, attemptId),
      messageIdFree(checkConfig, state, messageId),
      canRecord(checkConfig, state),
      state' = sendRequest(
        checkConfig,
        state,
        messageId,
        attemptId,
        request
      )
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

  action executeHeartbeatCommand(envelope: Envelope): bool = {
    val result = executeHeartbeat(checkConfig, state, envelope.request)
    all {
      serverExecutionEnabled(checkConfig, state, envelope, HeartbeatRpc),
      state' = finishServerExecution(state, envelope, result)
    }
  }

  action handleHeartbeat(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    all {
      clientResponseEnabled(checkConfig, state, envelope, HeartbeatRpc),
      state' = finishClientResponse(
        handleHeartbeatResponse(accepted, envelope.response),
        envelope
      )
    }
  }

  action advance(nextTime: int): bool = all {
    nextTime > state.physicalTime,
    nextTime <= checkConfig.maxPhysicalTime,
    state' = state.with("physicalTime", nextTime)
  }

  action expire = all {
    state.clients.get(1).phase != CommittedClient,
    state.clients.get(1).phase != AbortedClient,
    transactionLifetimeExpired(state, state.clients.get(1)),
    state' = expireTransactionLifetime(state, 1)
  }

  action step = any {
    nondet ttl = 1.to(checkConfig.maxTTL).oneOf()
    sendHeartbeat(1, 1, ttl),

    nondet envelope = state.network.oneOf()
    deliver(envelope),

    nondet envelope = state.serverInbox.oneOf()
    executeHeartbeatCommand(envelope),

    nondet envelope = state.clientInbox.oneOf()
    handleHeartbeat(envelope),

    nondet nextTime = (state.physicalTime + 1)
      .to(checkConfig.maxPhysicalTime).oneOf()
    advance(nextTime),

    expire
  }

  val timestampInvariant = commitTimestampsOrdered(checkConfig, state)
  val rollbackInvariant = rollbackProtection(checkConfig, state)
  val lifetimeShapeInvariant =
    state.clients.get(1).ttl <= checkConfig.maxTTL and
      state.clients.get(1).maxLifetime == checkConfig.maxTTL and
      state.engine.locks.get(1).holders.forall(txn =>
        validTimestamp(
          checkConfig,
          state.engine.locks.get(1).records.get(txn).startTS
        ))
  val invariant =
    timestampInvariant and rollbackInvariant and lifetimeShapeInvariant

  val heartbeatReached = state.clients.get(1).heartbeatCount > 0
  val ttlExtendedReached =
    state.engine.locks.get(1).records.get(1).ttl == checkConfig.maxTTL
  val lifetimeExpiredReached =
    state.clients.get(1).phase == CleaningClient and
      state.clients.get(1).mustRollback
}
