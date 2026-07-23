module checkRecoveryFormal {
  import types.* from "../types"
  import constructors.initialState from "../constructors"
  import constructors.emptyLock from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import engine.putLock from "../engine"
  import engine.hasActiveLock from "../engine"
  import engine.hasRollback from "../engine"
  import mvcc.executeResolveLock from "../mvcc"
  import formalSupport.baseConfig from "./formalSupport"
  import formalSupport.applyServerResult from "./formalSupport"

  pure val config = baseConfig.with("txns", Set(1, 2))

  pure val mutation = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))

  pure val lock = emptyLock(1, 2)
    .with("active", true)
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("ttl", 1)
    .with("kind", PrewriteLockKind)
    .with("mutation", mutation)
    .with("minCommitTS", { physical: 0, logical: 2 })

  pure val request = emptyRequest(config)
    .with("kind", ResolveLockRpc)
    .with("txn", 2)
    .with("callerTxn", 1)
    .with("region", 1)
    .with("keys", Set(1))
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("commitTS", { physical: 0, logical: 0 })

  var state: ProtocolState
  var outcome: RpcOutcome
  var done: bool

  action init = {
    val initial = initialState(config)
    val target = initial.clients.get(2)
      .with("startTS", { physical: 0, logical: 1 })
      .with("readTS", { physical: 0, logical: 1 })
      .with("primary", 1)
    all {
      state' = initial
        .with("clients", initial.clients.set(2, target))
        .with("engine", putLock(initial.engine, lock))
        .with("decisions", initial.decisions.set(2, RolledBackDecision)),
      outcome' = OutcomeRejected,
      done' = false
    }
  }

  action step = {
    val result = executeResolveLock(config, state, request)
    all {
      not(done),
      state' = applyServerResult(state, result),
      outcome' = result.response.outcome,
      done' = true
    }
  }

  val invariant =
    state.decisions.get(2) == RolledBackDecision and
      (not(done) or
        (outcome == OutcomeOk and
          not(hasActiveLock(state.engine, 1, 2)) and
          hasRollback(state.engine, 1, { physical: 0, logical: 1 }) and
          state.resolutions.exists(resolution =>
            resolution.targetTxn == 2 and
              resolution.key == 1 and
              resolution.decision == RolledBackDecision)))
}
