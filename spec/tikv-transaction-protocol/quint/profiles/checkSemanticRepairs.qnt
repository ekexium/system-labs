module checkSemanticRepairs {
  import types.* from "../types"
  import timestamp.* from "../timestamp"
  import constructors.* from "../constructors"
  import history.* from "../history"
  import engine.* from "../engine"
  import mvcc.* from "../mvcc"
  import coordinator.beginTransaction from "../coordinator"
  import coordinator.checkSecondaryLocksRequestFor from "../coordinator"
  import coordinator.resolveLockRequestFor from "../coordinator"
  import properties.uniqueTransactionStartTimestamps from "../properties"
  import properties.committedWritesMatchIntent from "../properties"
  import properties.committedDecisionCoversAcceptedMutations from "../properties"
  import smoke.smokeConfig from "./smoke"

  pure def ts(physical: int, logical: int): Timestamp = {
    physical: physical,
    logical: logical
  }

  pure def putMutation(value: int): MutationSpec =
    emptyMutation
      .with("operation", PutMutationOp)
      .with("value", PresentValue(value))

  pure def requestFor(
    kind: RpcKind,
    txn: int,
    key: int,
    startTS: Timestamp
  ): RpcRequest =
    emptyRequest(smokeConfig)
      .with("kind", kind)
      .with("txn", txn)
      .with("callerTxn", txn)
      .with("region", smokeConfig.keyRegions.get(key))
      .with("keys", Set(key))
      .with("primary", key)
      .with("startTS", startTS)
      .with("callerStartTS", startTS)

  pure def prewriteFor(
    txn: int,
    key: int,
    startTS: Timestamp,
    value: int
  ): RpcRequest = {
    val request = requestFor(PrewriteRpc, txn, key, startTS)
    request
      .with("mutations", request.mutations.set(key, putMutation(value)))
      .with("ttl", 1)
      .with("minCommitTS", timestampSuccessorAt(startTS, startTS.physical))
  }

  pure def applyResult(
    state: ProtocolState,
    result: ServerResult
  ): ProtocolState =
    state
      .with("lastTS", result.lastTS)
      .with("engine", result.engine)
      .with("decisions", result.decisions)
      .with("waits", result.waits)
      .with("resolutions", result.resolutions)

  pure def recoveryScanState(): ProtocolState = {
    val initial = initialState(smokeConfig)
    val target = emptyClient(smokeConfig)
      .with("phase", ActiveClient)
      .with("startTS", ts(1, 0))
      .with("primary", 1)
      .with(
        "mutations",
        emptyClient(smokeConfig).mutations.set(1, putMutation(10))
      )
    val caller = emptyClient(smokeConfig)
      .with("phase", ResolvingClient)
      .with("startTS", ts(2, 0))
      .with("recoveryTargetTxn", 1)
      .with("recoveryPrimary", 1)
      .with("recoveryLockedKey", 2)
      .with("recoveryStartTS", ts(1, 0))
    initial.with(
      "clients",
      initial.clients.set(1, target).set(2, caller)
    )
  }

  pure def ghostCommittedState(): ProtocolState = {
    val initial = initialState(smokeConfig)
    initial.with(
      "decisions",
      initial.decisions.set(1, CommittedDecision(ts(3, 0)))
    )
  }

  pure def ghostResolveState(): ProtocolState = {
    val initial = ghostCommittedState
    val lock = emptyLock(2, 1)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", ts(1, 0))
      .with("kind", PrewriteLockKind)
      .with("mutation", putMutation(20))
    initial.with("engine", putLock(initial.engine, lock))
  }

  pure def settledBlockerState(): ProtocolState = {
    val initial = initialState(smokeConfig)
    val lock = emptyLock(1, 1)
      .with("active", true)
      .with("primary", 1)
      .with("startTS", ts(1, 0))
      .with("kind", PessimisticLockKind)
    initial
      .with("engine", putLock(initial.engine, lock))
      .with("decisions", initial.decisions.set(1, RolledBackDecision))
  }

  pure def observedRequestState(
    request: RpcRequest,
    client: ClientTxn
  ): ProtocolState = {
    val initial = initialState(smokeConfig)
    initial
      .with("clients", initial.clients.set(1, client))
      .with("attemptRequests", initial.attemptRequests.set(1, request))
      .with("usedAttempts", Set(1))
      .with(
        "history",
        [
          beginEvent(1, request.startTS, request.primary),
          rpcEvent(RpcExecuteEvent, request, OutcomeOk).with("attemptId", 1)
        ]
      )
  }

  pure def immutableIntentFault(): ProtocolState = {
    val request = prewriteFor(1, 1, ts(1, 0), 10)
    val client = emptyClient(smokeConfig)
      .with("phase", ActiveClient)
      .with("startTS", ts(1, 0))
      .with(
        "mutations",
        emptyClient(smokeConfig).mutations.set(1, putMutation(20))
      )
    val observed = observedRequestState(request, client)
    val wrongWrite = writeFromMutation(
      1,
      ts(1, 0),
      ts(3, 0),
      putMutation(20)
    )
    observed.with(
      "engine",
      observed.engine.with("writes", Set(wrongWrite))
    )
  }

  pure def missingMutationFault(): ProtocolState = {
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
    val observed = observedRequestState(request, client)
    val primaryWrite = writeFromMutation(
      1,
      ts(1, 0),
      ts(3, 0),
      putMutation(10)
    )
    observed
      .with(
        "engine",
        observed.engine.with("writes", Set(primaryWrite))
      )
      .with(
        "decisions",
        observed.decisions.set(1, CommittedDecision(ts(3, 0)))
      )
  }

  pure def stateForScenario(selected: int): ProtocolState =
    if (selected == 1)
      recoveryScanState
    else if (selected == 2 or selected == 3)
      ghostCommittedState
    else if (selected == 4)
      ghostResolveState
    else if (selected == 5)
      settledBlockerState
    else if (selected == 7)
      immutableIntentFault
    else if (selected == 8)
      missingMutationFault
    else
      initialState(smokeConfig)

  var state: ProtocolState
  var scenario: int
  var stage: int
  var outcome: RpcOutcome

  action init = {
    nondet selected = 1.to(8).oneOf()
    all {
      state' = stateForScenario(selected),
      scenario' = selected,
      stage' = 0,
      outcome' = OutcomeRejected
    }
  }

  action runRecoveryScan = {
    val secondary = checkSecondaryLocksRequestFor(
      smokeConfig,
      state,
      2,
      1,
      2
    )
    val resolve = resolveLockRequestFor(
      smokeConfig,
      state,
      2,
      1,
      2,
      false,
      false
    )
    all {
      scenario == 1,
      stage == 0,
      secondary.keys == Set(2),
      resolve.keys == Set(2),
      state' = state,
      scenario' = scenario,
      stage' = 1,
      outcome' = OutcomeOk
    }
  }

  action runGhostPrewrite = {
    val request = prewriteFor(1, 2, ts(1, 0), 20).with("primary", 1)
    val result = executePrewrite(smokeConfig, state, request)
    all {
      scenario == 2,
      stage == 0,
      state' = applyResult(state, result),
      scenario' = scenario,
      stage' = 1,
      outcome' = result.response.outcome
    }
  }

  action runGhostCommit = {
    val request = requestFor(CommitRpc, 1, 2, ts(1, 0))
      .with("primary", 1)
      .with("commitTS", ts(3, 0))
    val result = executeCommit(smokeConfig, state, request)
    all {
      scenario == 3,
      stage == 0,
      state' = applyResult(state, result),
      scenario' = scenario,
      stage' = 1,
      outcome' = result.response.outcome
    }
  }

  action runGhostResolve = {
    val request = requestFor(ResolveLockRpc, 1, 2, ts(1, 0))
      .with("primary", 1)
      .with("commitTS", zeroTS)
    val result = executeResolveLock(smokeConfig, state, request)
    all {
      scenario == 4,
      stage == 0,
      state' = applyResult(state, result),
      scenario' = scenario,
      stage' = 1,
      outcome' = result.response.outcome
    }
  }

  action runSettledBlocker = {
    val request = prewriteFor(2, 1, ts(2, 0), 20)
      .with("kind", PessimisticLockRpc)
      .with("forUpdateTS", ts(2, 1))
      .with("waitTimeout", 1)
    val result = executePessimisticLock(smokeConfig, state, request)
    all {
      scenario == 5,
      stage == 0,
      state' = applyResult(state, result),
      scenario' = scenario,
      stage' = 1,
      outcome' = result.response.outcome
    }
  }

  action issueFirstStartTimestamp = all {
    scenario == 6,
    stage == 0,
    state' = beginTransaction(
      smokeConfig,
      state,
      1,
      false,
      false,
      false,
      false,
      false,
      false
    ),
    scenario' = scenario,
    stage' = 1,
    outcome' = outcome
  }

  action issueSecondStartTimestamp = all {
    scenario == 6,
    stage == 1,
    state' = beginTransaction(
      smokeConfig,
      state,
      2,
      false,
      false,
      false,
      false,
      false,
      false
    ),
    scenario' = scenario,
    stage' = 2,
    outcome' = OutcomeOk
  }

  action calibrateDetector = all {
    (scenario == 7 or scenario == 8),
    stage == 0,
    state' = state,
    scenario' = scenario,
    stage' = 1,
    outcome' = OutcomeOk
  }

  action step = any {
    runRecoveryScan,
    runGhostPrewrite,
    runGhostCommit,
    runGhostResolve,
    runSettledBlocker,
    issueFirstStartTimestamp,
    issueSecondStartTimestamp,
    calibrateDetector
  }

  val invariant =
    scenario >= 1 and scenario <= 8 and
      stage >= 0 and stage <= 2 and
      state.history.length() <= smokeConfig.maxHistory and
      engineWellFormed(smokeConfig, state.engine)

  val configuredRecoveryScanReached =
    scenario == 1 and stage == 1 and outcome == OutcomeOk

  val storageDrivenPrewriteReached =
    scenario == 2 and stage == 1 and outcome == OutcomeOk and
      hasActiveLock(state.engine, 2, 1)

  val missingLockCommitRejectedReached =
    scenario == 3 and stage == 1 and outcome == OutcomeTxnNotFound and
      committedWriteFor(state.engine, 2, ts(1, 0)).size() == 0

  val storageDrivenResolveRollbackReached =
    scenario == 4 and stage == 1 and outcome == OutcomeOk and
      hasRollback(state.engine, 2, ts(1, 0)) and
      committedWriteFor(state.engine, 2, ts(1, 0)).size() == 0

  val settledBlockerWaitReached =
    scenario == 5 and stage == 1 and outcome == OutcomeWait and
      state.waits.exists(wait =>
        wait.waiter == 2 and wait.holder == 1 and wait.key == 1)

  val uniqueStartTimestampsReached =
    scenario == 6 and stage == 2 and
      uniqueTransactionStartTimestamps(smokeConfig, state)

  val immutableIntentDetectorReached =
    scenario == 7 and stage == 1 and
      not(committedWritesMatchIntent(smokeConfig, state))

  val missingMutationDetectorReached =
    scenario == 8 and stage == 1 and
      not(committedDecisionCoversAcceptedMutations(smokeConfig, state))
}
