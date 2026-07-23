module checkGeneratedFormal {
  import types.* from "../types"
  import timestamp.canIssueStartTimestamp from "../timestamp"
  import constructors.initialState from "../constructors"
  import constructors.emptyMutation from "../constructors"
  import history.canRecord from "../history"
  import history.canRecordCount from "../history"
  import coordinator.beginTransaction from "../coordinator"
  import coordinator.addMutation from "../coordinator"
  import coordinator.beginCommitRequest from "../coordinator"
  import safety.atomicFinalDecision from "../safety"
  import safety.commitTimestampsOrdered from "../safety"
  import formalSupport.baseConfig from "./formalSupport"

  pure val mutation = emptyMutation
    .with("operation", PutMutationOp)
    .with("value", PresentValue(10))

  var state: ProtocolState
  var stage: int

  action init = all {
    state' = initialState(baseConfig),
    stage' = 0
  }

  action begin = all {
    stage == 0,
    canIssueStartTimestamp(baseConfig, state),
    canRecord(baseConfig, state),
    state' = beginTransaction(
      baseConfig,
      state,
      1,
      false,
      false,
      false,
      false,
      false,
      false
    ),
    stage' = 1
  }

  action write = all {
    stage == 1,
    canRecord(baseConfig, state),
    state' = addMutation(state, 1, 1, mutation),
    stage' = 2
  }

  action commit = all {
    stage == 2,
    canRecordCount(baseConfig, state, 2),
    state' = beginCommitRequest(baseConfig, state, 1, RequestNormalCommit),
    stage' = 3
  }

  action step = any { begin, write, commit }

  val invariant =
    stage >= 0 and stage <= 3 and
      atomicFinalDecision(baseConfig, state) and
      commitTimestampsOrdered(baseConfig, state) and
      (stage != 3 or state.clients.get(1).phase == PrewritingClient)
}
