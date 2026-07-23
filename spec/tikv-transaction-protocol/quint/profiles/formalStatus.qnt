module checkStatusFormal {
  import types.* from "../types"
  import constructors.initialState from "../constructors"
  import constructors.emptyLock from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import engine.putLock from "../engine"
  import engine.hasActiveLock from "../engine"
  import engine.hasRollback from "../engine"
  import mvcc.executeCheckTxnStatus from "../mvcc"
  import formalSupport.baseConfig from "./formalSupport"
  import formalSupport.applyServerResult from "./formalSupport"

  pure val mutation = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))

  pure val lock = emptyLock(1, 1)
    .with("active", true)
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("ttl", 1)
    .with("kind", PrewriteLockKind)
    .with("mutation", mutation)
    .with("minCommitTS", { physical: 0, logical: 2 })

  pure val request = emptyRequest(baseConfig)
    .with("kind", CheckTxnStatusRpc)
    .with("txn", 1)
    .with("callerTxn", 1)
    .with("region", 1)
    .with("keys", Set(1))
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("callerStartTS", { physical: 0, logical: 3 })
    .with("currentTS", { physical: 2, logical: 0 })
    .with("rollbackIfNotExist", true)

  var state: ProtocolState
  var outcome: RpcOutcome
  var done: bool

  action init = {
    val initial = initialState(baseConfig).with("physicalTime", 2)
    val client = initial.clients.get(1)
      .with("startTS", { physical: 0, logical: 1 })
      .with("readTS", { physical: 0, logical: 1 })
      .with("primary", 1)
    all {
      state' = initial
        .with("clients", initial.clients.set(1, client))
        .with("engine", putLock(initial.engine, lock)),
      outcome' = OutcomeRejected,
      done' = false
    }
  }

  action step = {
    val result = executeCheckTxnStatus(baseConfig, state, request)
    all {
      not(done),
      state' = applyServerResult(state, result),
      outcome' = result.response.outcome,
      done' = true
    }
  }

  val invariant =
    not(done) or
      (outcome == OutcomeTtlExpired and
        state.decisions.get(1) == RolledBackDecision and
        not(hasActiveLock(state.engine, 1, 1)) and
        hasRollback(state.engine, 1, { physical: 0, logical: 1 }))
}
