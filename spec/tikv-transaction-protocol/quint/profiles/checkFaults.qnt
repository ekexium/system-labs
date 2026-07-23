module checkFaults {
  import types.* from "../types"
  import constructors.initialState from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import network.attemptFree from "../network"
  import network.messageIdFree from "../network"
  import network.deliverRequest from "../network"
  import network.deliverResponse from "../network"
  import network.loseEnvelope from "../network"
  import network.canDuplicate from "../network"
  import network.duplicateEnvelope from "../network"
  import network.markAttemptAccepted from "../network"
  import network.ignoreAcceptedResponse from "../network"
  import network.networkWellFormed from "../network"
  import history.canRecord from "../history"
  import mvcc.executePrewrite from "../mvcc"
  import coordinator.beginTransaction from "../coordinator"
  import coordinator.addMutation from "../coordinator"
  import coordinator.prepareCommit from "../coordinator"
  import coordinator.prewriteRequestFor from "../coordinator"
  import coordinator.sendRequest from "../coordinator"
  import coordinator.sendPrewriteLikeRequest from "../coordinator"
  import coordinator.handlePrewriteResponse from "../coordinator"
  import coordinator.requestCanRetry from "../coordinator"
  import coordinator.retryAttempt from "../coordinator"
  import coordinator.crashCoordinator from "../coordinator"
  import coordinator.responseCommitTimestampAvailable from "../coordinator"
  import transitions.serverExecutionEnabled from "../transitions"
  import transitions.finishServerExecution from "../transitions"
  import transitions.clientResponseEnabled from "../transitions"
  import transitions.finishClientResponse from "../transitions"
  import safety.atomicFinalDecision from "../safety"
  import properties.attemptDeduplication from "../properties"
  import properties.rollbackProtection from "../properties"
  import properties.uniqueCommittedWrites from "../properties"
  import witnesses.retryWitness from "../witnesses"
  import witnesses.duplicateMessageWitness from "../witnesses"
  import witnesses.duplicateExecutionWitness from "../witnesses"
  import witnesses.crashWitness from "../witnesses"

  pure val checkConfig: Config = {
    txns: Set(1),
    keys: Set(1),
    regions: Set(1),
    attempts: Set(1, 2),
    messages: Set(1, 2),
    values: Set(10),
    keyRegions: Map((1, 1)),
    defaultTxn: 1,
    defaultKey: 1,
    defaultRegion: 1,
    defaultAttempt: 1,
    defaultMessage: 1,
    defaultValue: 10,
    maxPhysicalTime: 1,
    maxLogicalTime: 3,
    maxTTL: 1,
    asyncSafeWindow: 1,
    maxHeartbeatFailures: 1,
    maxRetries: 1,
    maxAutomaticCopies: 1,
    maxFlushGeneration: 1,
    maxHistory: 16,
    enableLoss: true,
    enableDuplication: true,
    enableCrash: true,
    enableOnePhaseCommit: false,
    enableAsyncCommit: false,
    enablePessimistic: false,
    enablePipelined: false,
    enableAdvancedLocking: false,
    enableLargeTransactions: false
  }

  pure val mutation: MutationSpec = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))

  var state: ProtocolState

  action init = {
    val begun = beginTransaction(
      checkConfig,
      initialState(checkConfig),
      1,
      false,
      false,
      false,
      false,
      false,
      false
    )
    val mutated = addMutation(begun, 1, 1, mutation)
    val prepared = prepareCommit(
      checkConfig,
      mutated,
      1,
      RequestNormalCommit
    )
    val request = prewriteRequestFor(checkConfig, prepared, 1, 1)
    state' = sendPrewriteLikeRequest(checkConfig, prepared, 1, 1, request)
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

  action lose(envelope: Envelope): bool = all {
    checkConfig.enableLoss,
    state.network.contains(envelope),
    state' = loseEnvelope(state, envelope)
  }

  action duplicate(
    envelope: Envelope,
    messageId: int,
    copyIndex: int
  ): bool = all {
    canDuplicate(checkConfig, state, envelope, messageId, copyIndex),
    state' = duplicateEnvelope(state, envelope, messageId, copyIndex)
  }

  action executePrewriteCommand(envelope: Envelope): bool = {
    val result = executePrewrite(checkConfig, state, envelope.request)
    all {
      serverExecutionEnabled(checkConfig, state, envelope, PrewriteRpc),
      state' = finishServerExecution(state, envelope, result)
    }
  }

  action handlePrewrite(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    all {
      clientResponseEnabled(checkConfig, state, envelope, PrewriteRpc),
      responseCommitTimestampAvailable(
        checkConfig,
        state,
        envelope.response
      ),
      state' = finishClientResponse(
        handlePrewriteResponse(checkConfig, accepted, envelope.response),
        envelope
      )
    }
  }

  action ignoreDuplicate(envelope: Envelope): bool = all {
    state.clientInbox.contains(envelope),
    state.acceptedAttempts.contains(envelope.attemptId),
    state' = ignoreAcceptedResponse(state, envelope)
  }

  action retry(
    oldAttemptId: int,
    newAttemptId: int,
    messageId: int
  ): bool = all {
    requestCanRetry(checkConfig, state, oldAttemptId),
    attemptFree(checkConfig, state, newAttemptId),
    messageIdFree(checkConfig, state, messageId),
    canRecord(checkConfig, state),
    state' = retryAttempt(
      checkConfig,
      state,
      oldAttemptId,
      newAttemptId,
      messageId
    )
  }

  action crash = all {
    checkConfig.enableCrash,
    not(state.clients.get(1).crashed),
    canRecord(checkConfig, state),
    state' = crashCoordinator(state, 1)
  }

  action step = any {
    nondet envelope = state.network.oneOf()
    any {
      deliver(envelope),
      lose(envelope),
      nondet messageId = checkConfig.messages.oneOf()
      nondet copyIndex = 1.to(checkConfig.maxAutomaticCopies).oneOf()
      duplicate(envelope, messageId, copyIndex)
    },

    nondet envelope = state.serverInbox.oneOf()
    executePrewriteCommand(envelope),

    nondet envelope = state.clientInbox.oneOf()
    any {
      handlePrewrite(envelope),
      ignoreDuplicate(envelope)
    },

    nondet oldAttemptId = checkConfig.attempts.oneOf()
    nondet newAttemptId = checkConfig.attempts.oneOf()
    nondet messageId = checkConfig.messages.oneOf()
    retry(oldAttemptId, newAttemptId, messageId),

    crash
  }

  val atomicDecisionInvariant = atomicFinalDecision(checkConfig, state)
  val deduplicationInvariant = attemptDeduplication(checkConfig, state)
  val networkInvariant = networkWellFormed(checkConfig, state)
  val rollbackInvariant = rollbackProtection(checkConfig, state)
  val uniqueWritesInvariant = uniqueCommittedWrites(checkConfig, state)
  val invariant =
    atomicDecisionInvariant and
      deduplicationInvariant and
      networkInvariant and
      rollbackInvariant and
      uniqueWritesInvariant

  val retryReached = retryWitness(checkConfig, state)
  val duplicateReached = duplicateMessageWitness(state)
  val crashReached = crashWitness(checkConfig, state)
  val prewriteReached =
    state.clients.get(1).prewritten.contains(1) or
      state.engine.locks.get(1).holders.contains(1)
  val duplicateExecutedReached = duplicateExecutionWitness(state)
}
