module checkPrewriteFormal {
  import types.* from "../types"
  import constructors.initialState from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import engine.hasActiveLock from "../engine"
  import engine.holderRecord from "../engine"
  import mvcc.applyPrewriteLocks from "../mvcc"
  import formalSupport.baseConfig from "./formalSupport"

  pure val mutation = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))

  pure val request = emptyRequest(baseConfig)
    .with("kind", PrewriteRpc)
    .with("txn", 1)
    .with("callerTxn", 1)
    .with("region", 1)
    .with("keys", Set(1))
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("mutations", Map((1, mutation)))
    .with("ttl", 1)
    .with("minCommitTS", { physical: 0, logical: 2 })
    .with("maxCommitTS", { physical: 0, logical: 5 })
    .with("txnSize", 1)

  var state: ProtocolState
  var outcome: RpcOutcome
  var done: bool

  action init = {
    val initial = initialState(baseConfig)
    val client = initial.clients.get(1)
      .with("phase", PrewritingClient)
      .with("startTS", { physical: 0, logical: 1 })
      .with("readTS", { physical: 0, logical: 1 })
      .with("primary", 1)
      .with("mutations", initial.clients.get(1).mutations.set(1, mutation))
    all {
      state' = initial.with("clients", initial.clients.set(1, client)),
      outcome' = OutcomeRejected,
      done' = false
    }
  }

  action step = all {
    not(done),
    state' = state.with(
      "engine",
      applyPrewriteLocks(state.engine, request)
    ),
    outcome' = OutcomeOk,
    done' = true
  }

  val invariant =
    state.decisions.get(1) == UndecidedDecision and
      (not(done) or
        (outcome == OutcomeOk and
          hasActiveLock(state.engine, 1, 1) and
          holderRecord(state.engine, 1, 1).kind == PrewriteLockKind))
}
