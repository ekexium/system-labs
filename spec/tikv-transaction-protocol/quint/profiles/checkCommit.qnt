module checkCommit {
  import types.* from "../types"
  import timestamp.validTimestamp from "../timestamp"
  import timestamp.timestampGT from "../timestamp"
  import timestamp.timestampSuccessor from "../timestamp"
  import timestamp.zeroTS from "../timestamp"
  import constructors.initialState from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import network.attemptFree from "../network"
  import network.messageIdFree from "../network"
  import network.deliverRequest from "../network"
  import network.deliverResponse from "../network"
  import network.markAttemptAccepted from "../network"
  import history.canRecord from "../history"
  import mvcc.executePrewrite from "../mvcc"
  import mvcc.executeCommit from "../mvcc"
  import mvcc.applyPrewriteLocks from "../mvcc"
  import engine.hasActiveLock from "../engine"
  import engine.holderRecord from "../engine"
  import mvcc.updatePrimaryMinCommitTS from "../mvcc"
  import coordinator.beginTransaction from "../coordinator"
  import coordinator.addMutation from "../coordinator"
  import coordinator.prepareCommit from "../coordinator"
  import coordinator.requestOutstanding from "../coordinator"
  import coordinator.prewriteRequestFor from "../coordinator"
  import coordinator.commitRequestFor from "../coordinator"
  import coordinator.sendRequest from "../coordinator"
  import coordinator.sendPrewriteLikeRequest from "../coordinator"
  import coordinator.handlePrewriteResponse from "../coordinator"
  import coordinator.handleCommitResponse from "../coordinator"
  import coordinator.responseCommitTimestampAvailable from "../coordinator"
  import transitions.serverExecutionEnabled from "../transitions"
  import transitions.finishServerExecution from "../transitions"
  import transitions.clientResponseEnabled from "../transitions"
  import transitions.finishClientResponse from "../transitions"
  import safety.atomicFinalDecision from "../safety"
  import properties.committedVersionReads from "../properties"
  import safety.commitTimestampsOrdered from "../safety"
  import properties.primaryRecoveryConsistency from "../properties"
  import properties.rollbackProtection from "../properties"
  import properties.uniqueCommittedWrites from "../properties"
  import witnesses.committedWitness from "../witnesses"
  import witnesses.onePhaseCommitWitness from "../witnesses"
  import witnesses.asyncCommitWitness from "../witnesses"

  pure val checkConfig: Config = {
    txns: Set(1),
    keys: Set(1, 2),
    regions: Set(1, 2),
    attempts: Set(1, 2, 3),
    messages: Set(1),
    values: Set(10),
    keyRegions: Map((1, 1), (2, 2)),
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
    maxAutomaticCopies: 0,
    maxFlushGeneration: 1,
    maxHistory: 20,
    enableLoss: false,
    enableDuplication: false,
    enableCrash: false,
    enableOnePhaseCommit: true,
    enableAsyncCommit: true,
    enablePessimistic: false,
    enablePipelined: false,
    enableAdvancedLocking: false,
    enableLargeTransactions: false
  }

  pure val commitMutations: Set[MutationSpec] = Set(
    emptyMutation
      .with("operation", PutMutationOp)
      .with("value", PresentValue(10)),
    emptyMutation.with("operation", DeleteMutationOp),
    emptyMutation.with("operation", LockMutationOp),
    emptyMutation
      .with("operation", InsertMutationOp)
      .with("value", PresentValue(10)),
    emptyMutation.with("operation", CheckNotExistsMutationOp)
  )

  var state: ProtocolState
  var retryScenario: bool

  action init = {
    nondet requestedMode = Set(
      RequestNormalCommit,
      RequestOnePhaseCommit,
      RequestAsyncCommit
    ).oneOf()
    nondet forceFallback = Set(true, false).oneOf()
    nondet forceCommitRetry = Set(true, false).oneOf()
    nondet includeSecondary = Set(true, false).oneOf()
    nondet mutation = commitMutations.oneOf()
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
    val primaryMutated = addMutation(begun, 1, 1, mutation)
    val mutated = if (includeSecondary)
      addMutation(primaryMutated, 1, 2, mutation)
    else
      primaryMutated
    val prepared = prepareCommit(checkConfig, mutated, 1, requestedMode)
    val staged = if (includeSecondary) {
      val secondaryRequest =
        prewriteRequestFor(checkConfig, prepared, 1, 2)
      val stagedClient = prepared.clients.get(1)
        .with("prewritten", Set(2))
        .with("completedRegions", Set(2))
        .with("prewriteSent", Set(2))
      prepared
        .with(
          "engine",
          applyPrewriteLocks(prepared.engine, secondaryRequest)
        )
        .with("clients", prepared.clients.set(1, stagedClient))
    } else {
      prepared
    }
    val request = prewriteRequestFor(checkConfig, staged, 1, 1)
    val sentRequest = if (forceCommitRetry and
      requestedMode == RequestNormalCommit)
      request.with("minCommitTS", { physical: 0, logical: 3 })
    else if (forceFallback and
      staged.clients.get(1).mode != NormalCommitMode)
      request.with("maxCommitTS", { physical: 0, logical: 1 })
    else
      request
    all {
      request.keys == Set(1),
      retryScenario' = (
        forceCommitRetry and requestedMode == RequestNormalCommit
      ),
      state' =
        sendPrewriteLikeRequest(checkConfig, staged, 1, 1, sentRequest)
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

  action executePrewriteCommand(envelope: Envelope): bool = {
    val result = executePrewrite(checkConfig, state, envelope.request)
    all {
      serverExecutionEnabled(checkConfig, state, envelope, PrewriteRpc),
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

  action sendCommit(
    region: int,
    messageId: int,
    attemptId: int
  ): bool = {
    val request = commitRequestFor(checkConfig, state, 1, region)
    val client = state.clients.get(1)
    val asyncBackgroundCommit =
      client.phase == CommittedClient and
        client.mode == AsyncCommitMode
    val rightPhase =
      (client.phase == CommittingPrimaryClient and
        region == checkConfig.keyRegions.get(client.primary)) or
      client.phase == CommittingSecondariesClient or
      asyncBackgroundCommit
    all {
      checkConfig.regions.contains(region),
      rightPhase,
      request.keys.size() > 0,
      not(request.keys.subseteq(client.committed)),
      not(requestOutstanding(state, 1, CommitRpc, region)),
      attemptFree(checkConfig, state, attemptId),
      messageIdFree(checkConfig, state, messageId),
      canRecord(checkConfig, state),
      state' = sendRequest(checkConfig, state, messageId, attemptId, request)
    }
  }

  action pushPrimaryMinCommitTS = {
    val client = state.clients.get(1)
    val pushedMinCommitTS =
      timestampSuccessor(checkConfig, client.commitTS)
    val statusRequest = emptyRequest(checkConfig)
      .with("txn", 1)
      .with("primary", client.primary)
      .with("startTS", client.startTS)
      .with("callerStartTS", client.startTS)
      .with("currentTS", pushedMinCommitTS)
    all {
      retryScenario,
      client.phase == CommittingPrimaryClient,
      client.commitRetries == 0,
      hasActiveLock(state.engine, client.primary, 1),
      not(timestampGT(
        holderRecord(state.engine, client.primary, 1).minCommitTS,
        client.commitTS
      )),
      validTimestamp(checkConfig, pushedMinCommitTS),
      state' = state.with(
        "engine",
        updatePrimaryMinCommitTS(checkConfig, state.engine, statusRequest)
      )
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

  action handleCommit(envelope: Envelope): bool = {
    val accepted = markAttemptAccepted(state, envelope)
    all {
      clientResponseEnabled(checkConfig, state, envelope, CommitRpc),
      responseCommitTimestampAvailable(
        checkConfig,
        state,
        envelope.response
      ),
      state' = finishClientResponse(
        handleCommitResponse(checkConfig, accepted, envelope.response),
        envelope
      )
    }
  }

  action step = all {
    retryScenario' = retryScenario,
    if (retryScenario and
      state.clients.get(1).phase == CommittingPrimaryClient and
      state.clients.get(1).commitRetries == 0 and
      hasActiveLock(
        state.engine,
        state.clients.get(1).primary,
        1
      ) and
      not(timestampGT(
        holderRecord(
          state.engine,
          state.clients.get(1).primary,
          1
        ).minCommitTS,
        state.clients.get(1).commitTS
      )))
      pushPrimaryMinCommitTS
    else
      any {
        nondet envelope = state.network.oneOf()
        deliver(envelope),

        nondet envelope = state.serverInbox.oneOf()
        any {
          executePrewriteCommand(envelope),
          executeCommitCommand(envelope)
        },

        nondet region = checkConfig.regions.oneOf()
        nondet attemptId = checkConfig.attempts.oneOf()
        sendCommit(region, 1, attemptId),

        nondet envelope = state.clientInbox.oneOf()
        any {
          handlePrewrite(envelope),
          handleCommit(envelope)
        }
      }
  }

  val shapeInvariant =
    validTimestamp(checkConfig, state.lastTS) and
      state.clients.keys() == checkConfig.txns and
      state.decisions.keys() == checkConfig.txns and
      state.attemptRequests.keys() == checkConfig.attempts and
      state.acceptedAttempts.subseteq(state.usedAttempts) and
      state.history.length() <= checkConfig.maxHistory
  val atomicDecisionInvariant = atomicFinalDecision(checkConfig, state)
  val committedReadInvariant = committedVersionReads(checkConfig, state)
  val timestampInvariant = commitTimestampsOrdered(checkConfig, state)
  val recoveryInvariant = primaryRecoveryConsistency(checkConfig, state)
  val rollbackInvariant = rollbackProtection(checkConfig, state)
  val uniqueWritesInvariant = uniqueCommittedWrites(checkConfig, state)
  val invariant =
    shapeInvariant and
      atomicDecisionInvariant and
      committedReadInvariant and
      timestampInvariant and
      recoveryInvariant and
      rollbackInvariant and
      uniqueWritesInvariant

  val committedReached = committedWitness(checkConfig, state)
  val onePhaseCommitReached = onePhaseCommitWitness(state)
  val asyncCommitReached = asyncCommitWitness(state)
  val onePhaseUncertaintyReached =
    onePhaseCommitWitness(state) and not(state.clients.get(1).commitReturned)
  val onePhaseFallbackReached =
    state.clients.get(1).fallback == RegionFallback
  val asyncFallbackReached =
    state.clients.get(1).fallback == CommitTsFallback
  val commitTsExpiredRetryReached =
    state.clients.get(1).commitRetries > 0
  val asyncBackgroundCommitReached =
    state.clients.get(1).mode == AsyncCommitMode and
      state.clients.get(1).committed.contains(1)
  val asyncBackgroundSecondaryReached =
    state.clients.get(1).mode == AsyncCommitMode and
      state.clients.get(1).commitReturned and
      state.engine.writes.exists(write =>
        write.key == 2 and
          write.startTS == state.clients.get(1).startTS)
  val normalCommitReached =
    state.clients.get(1).mode == NormalCommitMode and
      state.clients.get(1).phase == CommittedClient
  val normalBackgroundSecondaryReached =
    state.clients.get(1).mode == NormalCommitMode and
      state.clients.get(1).commitReturned and
      state.engine.writes.exists(write =>
        write.key == 2 and
          write.startTS == state.clients.get(1).startTS)
  val committedPutMutationReached =
    committedReached and
      state.clients.get(1).mutations.get(1).operation == PutMutationOp
  val committedDeleteMutationReached =
    committedReached and
      state.clients.get(1).mutations.get(1).operation == DeleteMutationOp
  val committedLockMutationReached =
    committedReached and
      state.clients.get(1).mutations.get(1).operation == LockMutationOp
  val committedInsertMutationReached =
    committedReached and
      state.clients.get(1).mutations.get(1).operation == InsertMutationOp
  val committedCheckNotExistsMutationReached =
    committedReached and
      state.clients.get(1).mutations.get(1).operation ==
        CheckNotExistsMutationOp
}
