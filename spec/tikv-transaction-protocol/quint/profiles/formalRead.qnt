module checkReadFormal {
  import types.* from "../types"
  import constructors.initialState from "../constructors"
  import constructors.emptyLock from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import engine.putLock from "../engine"
  import mvcc.executeSnapshotRead from "../mvcc"
  import formalSupport.baseConfig from "./formalSupport"
  import formalSupport.applyServerResult from "./formalSupport"

  pure val config = baseConfig
    .with("txns", Set(1, 2))
    .with("keys", Set(1, 2))
    .with("keyRegions", Map((1, 1), (2, 1)))

  pure val oldWrite: WriteRecord = {
    key: 1,
    startTS: { physical: 0, logical: 1 },
    commitTS: { physical: 0, logical: 1 },
    kind: PutWriteKind,
    value: PresentValue(10),
    rollbackProtected: false,
    hasOverlappedRollback: false
  }

  pure val latestWrite: WriteRecord = {
    key: 1,
    startTS: { physical: 0, logical: 2 },
    commitTS: { physical: 0, logical: 3 },
    kind: PutWriteKind,
    value: PresentValue(20),
    rollbackProtected: false,
    hasOverlappedRollback: false
  }

  pure val lockMutation = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(20))

  pure val blockingLock = emptyLock(1, 2)
    .with("active", true)
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 2 })
    .with("ttl", 2)
    .with("kind", PrewriteLockKind)
    .with("mutation", lockMutation)
    .with("minCommitTS", { physical: 0, logical: 3 })

  pure def shapeKeys(queryKey: int, shape: ReadShape): Set[int] =
    match shape {
    | PointReadShape => Set(queryKey)
    | BatchReadShape => config.keys
    | ForwardScanShape =>
        config.keys.filter(candidate => candidate >= queryKey)
    | ReverseScanShape =>
        config.keys.filter(candidate => candidate < queryKey)
    }

  pure def readRequest(scenario: int, shape: ReadShape): RpcRequest = {
    val queryKey = if (shape == ReverseScanShape) 2 else 1
    emptyRequest(config)
      .with("kind", SnapshotReadRpc)
      .with("txn", 1)
      .with("callerTxn", 1)
      .with("region", 1)
      .with("keys", shapeKeys(queryKey, shape))
      .with("primary", queryKey)
      .with("startTS", if (scenario == 0)
        { physical: 0, logical: 2 }
      else
        { physical: 0, logical: 4 })
      .with("readTS", if (scenario == 0)
        { physical: 0, logical: 2 }
      else
        { physical: 0, logical: 4 })
      .with("readShape", shape)
      .with("resolvedLocks", if (scenario == 3) Set(2) else Set())
  }

  var state: ProtocolState
  var scenario: int
  var shape: ReadShape
  var outcome: RpcOutcome
  var done: bool
  var readValues: int -> MaybeValue

  action init = {
    nondet selected = 0.to(3).oneOf()
    nondet selectedShape = Set(
      PointReadShape,
      BatchReadShape,
      ForwardScanShape,
      ReverseScanShape
    ).oneOf()
    val initial = initialState(config)
    val withWrites = initial.with(
      "engine",
      initial.engine.with("writes", Set(oldWrite, latestWrite))
    )
    val prepared = if (selected >= 2)
      withWrites.with("engine", putLock(withWrites.engine, blockingLock))
    else
      withWrites
    all {
      state' = prepared,
      scenario' = selected,
      shape' = selectedShape,
      outcome' = OutcomeRejected,
      readValues' = config.keys.mapBy(_ => MissingValue),
      done' = false
    }
  }

  action step = {
    val result = executeSnapshotRead(config, state, readRequest(scenario, shape))
    all {
      not(done),
      state' = applyServerResult(state, result),
      scenario' = scenario,
      shape' = shape,
      outcome' = result.response.outcome,
      readValues' = result.response.values,
      done' = true
    }
  }

  val invariant =
    not(done) or
      (if (scenario == 2)
        outcome == OutcomeLocked
      else
        outcome == OutcomeOk and
          readValues.get(1) == if (scenario == 0)
            PresentValue(10)
          else
            PresentValue(20))
}
