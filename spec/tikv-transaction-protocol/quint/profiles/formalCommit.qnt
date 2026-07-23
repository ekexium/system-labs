module checkCommitFormal {
  import types.* from "../types"
  import constructors.initialState from "../constructors"
  import constructors.emptyLock from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import engine.putLock from "../engine"
  import mvcc.executeCommit from "../mvcc"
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
    .with("kind", CommitRpc)
    .with("txn", 1)
    .with("callerTxn", 1)
    .with("region", 1)
    .with("keys", Set(1))
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("commitTS", { physical: 0, logical: 3 })

  var state: ProtocolState
  var outcome: RpcOutcome
  var done: bool

  action init = {
    val initial = initialState(baseConfig)
    val client = initial.clients.get(1)
      .with("phase", CommittingPrimaryClient)
      .with("startTS", { physical: 0, logical: 1 })
      .with("readTS", { physical: 0, logical: 1 })
      .with("primary", 1)
      .with("mutations", initial.clients.get(1).mutations.set(1, mutation))
      .with("prewritten", Set(1))
      .with("commitTS", { physical: 0, logical: 3 })
    all {
      state' = initial
        .with("clients", initial.clients.set(1, client))
        .with("engine", putLock(initial.engine, lock)),
      outcome' = OutcomeRejected,
      done' = false
    }
  }

  action step = {
    val result = executeCommit(baseConfig, state, request)
    all {
      not(done),
      state' = applyServerResult(state, result),
      outcome' = result.response.outcome,
      done' = true
    }
  }

  val invariant =
    if (not(done))
      state.decisions.get(1) == UndecidedDecision
    else
      outcome == OutcomeOk and
        state.decisions.get(1) ==
          CommittedDecision({ physical: 0, logical: 3 }) and
        state.engine.writes.exists(write =>
          write.key == 1 and
            write.startTS == { physical: 0, logical: 1 } and
            write.commitTS == { physical: 0, logical: 3 })
}
