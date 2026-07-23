module checkLifetimeFormal {
  import types.* from "../types"
  import constructors.initialState from "../constructors"
  import constructors.emptyLock from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import engine.putLock from "../engine"
  import engine.holderRecord from "../engine"
  import mvcc.executeHeartbeat from "../mvcc"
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
    .with("kind", HeartbeatRpc)
    .with("txn", 1)
    .with("callerTxn", 1)
    .with("region", 1)
    .with("keys", Set(1))
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("ttl", 3)

  var state: ProtocolState
  var outcome: RpcOutcome
  var done: bool

  action init = {
    val initial = initialState(baseConfig)
    all {
      state' = initial.with("engine", putLock(initial.engine, lock)),
      outcome' = OutcomeRejected,
      done' = false
    }
  }

  action step = {
    val result = executeHeartbeat(baseConfig, state, request)
    all {
      not(done),
      state' = applyServerResult(state, result),
      outcome' = result.response.outcome,
      done' = true
    }
  }

  val invariant =
    not(done) or
      (outcome == OutcomeOk and
        holderRecord(state.engine, 1, 1).ttl == 3)
}
