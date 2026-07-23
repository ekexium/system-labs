module checkGenerated {
  import types.* from "../types"
  import timestamp.validTimestamp from "../timestamp"
  import constructors.initialState from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import workloads.generatedWorkload from "../workloads"
  import workloads.workloadValid from "../workloads"
  import workloads.installWorkload from "../workloads"
  import workloads.workloadRemaining from "../workloads"
  import workloads.currentWorkItem from "../workloads"
  import workloads.workItemEnabled from "../workloads"
  import workloads.executeWorkItem from "../workloads"
  import safety.atomicFinalDecision from "../safety"
  import safety.commitTimestampsOrdered from "../safety"

  pure val checkConfig: Config = {
    txns: Set(1),
    keys: Set(1),
    regions: Set(1),
    attempts: Set(1),
    messages: Set(1),
    values: Set(10),
    keyRegions: Map((1, 1)),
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
    maxRetries: 0,
    maxAutomaticCopies: 0,
    maxFlushGeneration: 1,
    maxHistory: 8,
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

  pure val generatedMutations: Set[MutationSpec] = Set(
    emptyMutation
      .with("operation", PutMutationOp)
      .with("value", PresentValue(10)),
    emptyMutation.with("operation", DeleteMutationOp),
    emptyMutation.with("operation", LockMutationOp),
    emptyMutation
      .with("operation", InsertMutationOp)
      .with("value", PresentValue(10))
      .with("constraint", ImmediateConstraint),
    emptyMutation
      .with("operation", CheckNotExistsMutationOp)
      .with("constraint", DeferredConstraint),
    emptyMutation
      .with("operation", PutMutationOp)
      .with("value", PresentValue(10))
      .with("assertion", AssertExists),
    emptyMutation
      .with("operation", PutMutationOp)
      .with("value", PresentValue(10))
      .with("assertion", AssertNotExists)
  )


  var state: ProtocolState

  action init = {
    nondet mutation = generatedMutations.oneOf()
    nondet requestedMode = Set(
      RequestNormalCommit,
      RequestOnePhaseCommit,
      RequestAsyncCommit
    ).oneOf()
    nondet rollback = Set(true, false).oneOf()
    val workload = generatedWorkload(
      checkConfig,
      1,
      mutation,
      requestedMode,
      false,
      false,
      false,
      false,
      false,
      false,
      false,
      rollback
    )
    all {
      workloadValid(checkConfig, workload),
      state' = installWorkload(initialState(checkConfig), 1, workload)
    }
  }


  action step = {
    val work = currentWorkItem(checkConfig, state, 1)
    all {
      workloadRemaining(state, 1),
      workItemEnabled(checkConfig, state, 1, work, 1, 1),
      state' = executeWorkItem(checkConfig, state, 1, work, 1, 1)
    }
  }

  val shapeInvariant =
    validTimestamp(checkConfig, state.lastTS) and
      state.clients.keys() == checkConfig.txns and
      state.decisions.keys() == checkConfig.txns and
      state.history.length() <= checkConfig.maxHistory and
      state.workloadCursor.get(1) >= 0 and
      state.workloadCursor.get(1) <= state.workloads.get(1).length()
  val atomicDecisionInvariant = atomicFinalDecision(checkConfig, state)
  val timestampInvariant = commitTimestampsOrdered(checkConfig, state)
  val invariant =
    shapeInvariant and atomicDecisionInvariant and timestampInvariant

  val normalModeReached =
    state.clients.get(1).mode == NormalCommitMode and
      state.clients.get(1).phase == PrewritingClient and
      state.workloadCursor.get(1) == state.workloads.get(1).length()
  val onePhaseModeReached = state.clients.get(1).mode == OnePhaseCommitMode
  val asyncModeReached = state.clients.get(1).mode == AsyncCommitMode
  val rollbackReached = state.clients.get(1).phase == CleaningClient
  val putMutationReached =
    state.clients.get(1).mutations.get(1).operation == PutMutationOp
  val deleteMutationReached =
    state.clients.get(1).mutations.get(1).operation == DeleteMutationOp
  val lockMutationReached =
    state.clients.get(1).mutations.get(1).operation == LockMutationOp
  val insertMutationReached =
    state.clients.get(1).mutations.get(1).operation == InsertMutationOp
  val checkNotExistsMutationReached =
    state.clients.get(1).mutations.get(1).operation == CheckNotExistsMutationOp
}
