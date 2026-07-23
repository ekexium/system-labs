module checkPipelined {
  import types.* from "../types"
  import timestamp.validTimestamp from "../timestamp"
  import timestamp.timestampGT from "../timestamp"
  import constructors.initialState from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import network.attemptFree from "../network"
  import network.messageIdFree from "../network"
  import network.deliverRequest from "../network"
  import network.deliverResponse from "../network"
  import network.markAttemptAccepted from "../network"
  import history.canRecord from "../history"
  import mvcc.executeFlush from "../mvcc"
  import mvcc.executeCommit from "../mvcc"
  import coordinator.beginTransaction from "../coordinator"
  import coordinator.addMutation from "../coordinator"
  import coordinator.prepareCommit from "../coordinator"
  import coordinator.flushRequestFor from "../coordinator"
  import coordinator.commitRequestFor from "../coordinator"
  import coordinator.requestOutstanding from "../coordinator"
  import coordinator.sendRequest from "../coordinator"
  import coordinator.sendPrewriteLikeRequest from "../coordinator"
  import coordinator.handleFlushResponse from "../coordinator"
  import coordinator.handleCommitResponse from "../coordinator"
  import coordinator.nextPipelinedMinCommitTS from "../coordinator"
  import coordinator.broadcastPipelinedMinCommitTS from "../coordinator"
  import coordinator.responseCommitTimestampAvailable from "../coordinator"
  import transitions.serverExecutionEnabled from "../transitions"
  import transitions.finishServerExecution from "../transitions"
  import transitions.clientResponseEnabled from "../transitions"
  import transitions.finishClientResponse from "../transitions"
  import safety.atomicFinalDecision from "../safety"
  import safety.commitTimestampsOrdered from "../safety"
  import properties.primaryRecoveryConsistency from "../properties"
  import properties.rollbackProtection from "../properties"
  import properties.uniqueCommittedWrites from "../properties"
  import witnesses.pipelinedFlushWitness from "../witnesses"
  import witnesses.committedWitness from "../witnesses"

  pure val checkConfig: Config = {
    txns: Set(1),
    keys: Set(1, 2),
    regions: Set(1, 2),
    attempts: Set(1, 2, 3, 4),
    messages: Set(1, 2),
    values: Set(10),
    keyRegions: Map((1, 1), (2, 2)),
    defaultTxn: 1,
    defaultKey: 1,
    defaultRegion: 1,
    defaultAttempt: 1,
    defaultMessage: 1,
    defaultValue: 10,
    maxPhysicalTime: 1,
    maxLogicalTime: 5,
    maxTTL: 1,
    asyncSafeWindow: 1,
    maxHeartbeatFailures: 1,
    maxRetries: 0,
    maxAutomaticCopies: 0,
    maxFlushGeneration: 2,
    maxHistory: 24,
    enableLoss: false,
    enableDuplication: false,
    enableCrash: false,
    enableOnePhaseCommit: false,
    enableAsyncCommit: false,
    enablePessimistic: false,
    enablePipelined: true,
    enableAdvancedLocking: false,
    enableLargeTransactions: false
  }

  pure val putMutation: MutationSpec = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))

  pure val checkOnlyMutation: MutationSpec = emptyMutation
    .with("operation", CheckNotExistsMutationOp)
    .with("constraint", DeferredConstraint)

  pure val failingMutation: MutationSpec = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))
    .with("assertion", AssertExists)

  var state: ProtocolState
  var scenario: int

  action init = {
    nondet selected = 0.to(3).oneOf()
    val firstMutation = if (selected == 1)
      checkOnlyMutation
    else if (selected == 2)
      failingMutation
    else
      putMutation
    val begun = beginTransaction(
      checkConfig,
      initialState(checkConfig),
      1,
      false,
      false,
      true,
      false,
      false,
      false
    )
    val first = addMutation(begun, 1, 1, firstMutation)
    val mutated = if (selected == 3)
      addMutation(first, 1, 2, putMutation)
    else
      first
    val prepared = prepareCommit(
      checkConfig,
      mutated,
      1,
      RequestNormalCommit
    )
    val request = flushRequestFor(checkConfig, prepared, 1, 1)
    all {
      request.keys == Set(1),
      scenario' = selected,
      state' =
        sendPrewriteLikeRequest(checkConfig, prepared, 1, 1, request)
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

  action sendFlush(
    region: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val request = flushRequestFor(checkConfig, state, 1, region)
    val client = state.clients.get(1)
    val primaryAlreadyFlushed = client.flushed.contains(client.primary)
    all {
      client.phase == FlushingClient,
      client.pendingRegions.contains(region),
      not(client.completedRegions.contains(region)),
      primaryAlreadyFlushed or
        region == checkConfig.keyRegions.get(client.primary),
      request.keys.size() > 0,
      not(request.keys.subseteq(client.flushed)),
      not(requestOutstanding(state, 1, FlushRpc, region)),
      attemptFree(checkConfig, state, attemptId),
      messageIdFree(checkConfig, state, messageId),
      canRecord(checkConfig, state),
      state' = sendPrewriteLikeRequest(
        checkConfig,
        state,
        messageId,
        attemptId,
        request
      )
    }
  }

  action sendCommit(
    region: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val request = commitRequestFor(checkConfig, state, 1, region)
    val client = state.clients.get(1)
    val rightPhase =
      (client.phase == CommittingPrimaryClient and
        region == checkConfig.keyRegions.get(client.primary)) or
      client.phase == CommittingSecondariesClient
    all {
      rightPhase,
      request.keys.size() > 0,
      not(request.keys.subseteq(client.committed)),
      not(requestOutstanding(state, 1, CommitRpc, region)),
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

  action executeFlushCommand(envelope: Envelope): bool = {
    val result = executeFlush(checkConfig, state, envelope.request)
    all {
      serverExecutionEnabled(checkConfig, state, envelope, FlushRpc),
      state' = finishServerExecution(state, envelope, result)
    }
  }

  action executeCommitCommand(envelope: Envelope): bool = {
    val result = executeCommit(checkConfig, state, envelope.request)
    all {
      serverExecutionEnabled(checkConfig, state, envelope, CommitRpc),
      state' = finishServerExecution(state, envelope, result)
    }
  }

  action handleFlush(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    all {
      clientResponseEnabled(checkConfig, state, envelope, FlushRpc),
      responseCommitTimestampAvailable(
        checkConfig,
        state,
        envelope.response
      ),
      state' = finishClientResponse(
        handleFlushResponse(accepted, envelope.response),
        envelope
      )
    }
  }

  action handleCommit(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    all {
      clientResponseEnabled(checkConfig, state, envelope, CommitRpc),
      state' = finishClientResponse(
        handleCommitResponse(checkConfig, accepted, envelope.response),
        envelope
      )
    }
  }

  action broadcastMinCommitTS = {
    val client = state.clients.get(1)
    val nextMinCommitTS = nextPipelinedMinCommitTS(state, client)
    all {
      client.pipelined,
      client.flushed.size() > 0,
      validTimestamp(checkConfig, nextMinCommitTS),
      timestampGT(nextMinCommitTS, client.minCommitTS),
      state' = broadcastPipelinedMinCommitTS(state, 1)
    }
  }

  action step = all {
    scenario' = scenario,
    any {
      nondet region = checkConfig.regions.oneOf()
      nondet messageId = checkConfig.messages.oneOf()
      nondet attemptId = checkConfig.attempts.oneOf()
      any {
        sendFlush(region, messageId, attemptId),
        sendCommit(region, messageId, attemptId)
      },

      nondet envelope = state.network.oneOf()
      deliver(envelope),

      nondet envelope = state.serverInbox.oneOf()
      any {
        executeFlushCommand(envelope),
        executeCommitCommand(envelope)
      },

      nondet envelope = state.clientInbox.oneOf()
      any {
        handleFlush(envelope),
        handleCommit(envelope)
      },

      broadcastMinCommitTS
    }
  }

  val atomicDecisionInvariant = atomicFinalDecision(checkConfig, state)
  val timestampInvariant = commitTimestampsOrdered(checkConfig, state)
  val recoveryInvariant = primaryRecoveryConsistency(checkConfig, state)
  val rollbackInvariant = rollbackProtection(checkConfig, state)
  val uniqueWritesInvariant = uniqueCommittedWrites(checkConfig, state)
  val generationInvariant = checkConfig.keys.forall(key =>
    state.engine.locks.get(key).holders.forall(txn =>
      state.engine.locks.get(key).records.get(txn).generation <=
        state.clients.get(txn).flushGeneration))
  val invariant =
    atomicDecisionInvariant and
      timestampInvariant and
      recoveryInvariant and
      rollbackInvariant and
      uniqueWritesInvariant and
      generationInvariant

  val flushReached = pipelinedFlushWitness(state)
  val partialFlushReached =
    scenario == 3 and state.clients.get(1).flushed.size() == 1
  val crossRegionFlushReached =
    scenario == 3 and state.clients.get(1).flushed == Set(1, 2)
  val flushFailureReached =
    scenario == 2 and state.clients.get(1).mustRollback
  val checkOnlyCommitReached =
    scenario == 1 and state.clients.get(1).phase == CommittedClient
  val minCommitBroadcastReached =
    state.clients.get(1).minCommitTS.logical >= 3 and
      state.clients.get(1).flushed.size() > 0
  val committedReached = committedWitness(checkConfig, state)
}
