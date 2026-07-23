module checkPipelinedFormal {
  import types.* from "../types"
  import constructors.initialState from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import engine.hasActiveLock from "../engine"
  import engine.holderRecord from "../engine"
  import mvcc.applyFlushLocks from "../mvcc"
  import formalSupport.baseConfig from "./formalSupport"

  pure val config = baseConfig.with("enablePipelined", true)

  pure val firstMutation = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))

  pure val secondMutation = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(20))

  pure def flushRequest(
    mutation: MutationSpec,
    generation: int,
    ttl: int,
    minCommitTS: Timestamp
  ): RpcRequest =
    emptyRequest(config)
      .with("kind", FlushRpc)
      .with("txn", 1)
      .with("callerTxn", 1)
      .with("region", 1)
      .with("keys", Set(1))
      .with("primary", 1)
      .with("startTS", { physical: 0, logical: 1 })
      .with("mutations", Map((1, mutation)))
      .with("ttl", ttl)
      .with("minCommitTS", minCommitTS)
      .with("generation", generation)
      .with("txnSize", 1)

  pure val firstRequest = flushRequest(
    firstMutation,
    1,
    1,
    { physical: 0, logical: 2 }
  )

  pure val secondRequest = flushRequest(
    secondMutation,
    2,
    2,
    { physical: 0, logical: 3 }
  )

  var state: ProtocolState
  var stage: int

  action init = all {
    state' = initialState(config),
    stage' = 0
  }

  action firstFlush = all {
    stage == 0,
    state' = state.with(
      "engine",
      applyFlushLocks(state.engine, firstRequest)
    ),
    stage' = 1
  }

  action secondFlush = all {
    stage == 1,
    state' = state.with(
      "engine",
      applyFlushLocks(state.engine, secondRequest)
    ),
    stage' = 2
  }

  action step = any { firstFlush, secondFlush }

  val invariant =
    (stage == 0 or hasActiveLock(state.engine, 1, 1)) and
      (stage != 1 or
        (holderRecord(state.engine, 1, 1).generation == 1 and
          holderRecord(state.engine, 1, 1).mutation == firstMutation)) and
      (stage != 2 or
        (holderRecord(state.engine, 1, 1).generation == 2 and
          holderRecord(state.engine, 1, 1).mutation == secondMutation and
          holderRecord(state.engine, 1, 1).ttl == 2 and
          holderRecord(state.engine, 1, 1).minCommitTS ==
            { physical: 0, logical: 3 }))
}
