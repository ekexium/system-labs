module checkPessimisticFormal {
  import types.* from "../types"
  import constructors.initialState from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import engine.hasActiveLock from "../engine"
  import engine.holderRecord from "../engine"
  import mvcc.applyPessimisticLock from "../mvcc"
  import mvcc.applyPessimisticRollback from "../mvcc"
  import formalSupport.baseConfig from "./formalSupport"

  pure val config = baseConfig.with("enablePessimistic", true)

  pure val mutation = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))
    .with("pessimisticAction", DoPessimisticCheck)

  pure val lockRequest = emptyRequest(config)
    .with("kind", PessimisticLockRpc)
    .with("txn", 1)
    .with("callerTxn", 1)
    .with("region", 1)
    .with("keys", Set(1))
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("forUpdateTS", { physical: 0, logical: 2 })
    .with("mutations", Map((1, mutation)))
    .with("ttl", 1)

  pure val rollbackRequest = emptyRequest(config)
    .with("kind", PessimisticRollbackRpc)
    .with("txn", 1)
    .with("callerTxn", 1)
    .with("region", 1)
    .with("keys", Set(1))
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("forUpdateTS", { physical: 0, logical: 2 })

  var state: ProtocolState
  var stage: int

  action init = all {
    state' = initialState(config),
    stage' = 0
  }

  action lock = all {
    stage == 0,
    state' = state.with(
      "engine",
      applyPessimisticLock(config, state.engine, lockRequest)
    ),
    stage' = 1
  }

  action rollback = all {
    stage == 1,
    state' = state.with(
      "engine",
      applyPessimisticRollback(state.engine, rollbackRequest)
    ),
    stage' = 2
  }

  action step = any { lock, rollback }

  val invariant =
    state.decisions.get(1) == UndecidedDecision and
      (stage != 1 or
        (hasActiveLock(state.engine, 1, 1) and
          holderRecord(state.engine, 1, 1).kind == PessimisticLockKind and
          holderRecord(state.engine, 1, 1).forUpdateTS ==
            { physical: 0, logical: 2 })) and
      (stage != 2 or not(hasActiveLock(state.engine, 1, 1)))
}
