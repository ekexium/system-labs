module workloadTests {
  import types.* from "./types"
  import engine.* from "./engine"
  import constructors.* from "./constructors"
  import workloads.* from "./workloads"
  import smoke.smokeConfig from "./profiles/smoke"
  import core(CONFIG = smokeConfig).* from "./core"

  pure def putMutation(value: int): MutationSpec =
    emptyMutation
      .with("operation", PutMutationOp)
      .with("value", PresentValue(value))

  action deliverRequestByMessage(messageId: int): bool = {
    nondet envelope = state.network
      .filter(candidate =>
        candidate.messageId == messageId and
          candidate.direction == RequestDirection)
      .oneOf()
    networkDeliverRequest(envelope)
  }

  action executeRequestByMessage(messageId: int): bool = {
    nondet envelope = state.serverInbox
      .filter(candidate => candidate.messageId == messageId)
      .oneOf()
    serverExecuteMessage(envelope)
  }

  action deliverResponseByMessage(messageId: int): bool = {
    nondet envelope = state.network
      .filter(candidate =>
        candidate.messageId == messageId and
          candidate.direction == ResponseDirection)
      .oneOf()
    networkDeliverResponse(envelope)
  }

  action handleResponseByMessage(messageId: int): bool = {
    nondet envelope = state.clientInbox
      .filter(candidate => candidate.messageId == messageId)
      .oneOf()
    clientHandleResponse(envelope)
  }

  run generatedOptimisticWorkloadTest = init
    .then(installTransactionWorkload(
      1,
      generatedWorkload(
        smokeConfig,
        1,
        putMutation(10),
        RequestNormalCommit,
        false,
        false,
        false,
        false,
        false,
        false,
        false,
        false
      )
    ))
    .then(executeNextWorkItem(1, 1, 1))
    .then(executeNextWorkItem(1, 1, 1))
    .then(executeNextWorkItem(1, 1, 1))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 1, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.workloadCursor.get(1) == state.workloads.get(1).length()),
      assert(state.clients.get(1).phase == CommittedClient),
      assert(state.decisions.get(1) ==
        CommittedDecision(state.clients.get(1).commitTS)),
      assert(visibleValue(
        state.engine,
        1,
        state.clients.get(1).commitTS
      ) == PresentValue(10)),
      assert(coreWellFormed),
      state' = state
    })

  run directedCrossRegionWorkloadTest = init
    .then(installTransactionWorkload(
      1,
      directedCrossRegionCommit(
        smokeConfig,
        1,
        2,
        putMutation(10),
        putMutation(20),
        RequestNormalCommit
      )
    ))
    .then(executeNextWorkItem(1, 1, 1))
    .then(executeNextWorkItem(1, 1, 1))
    .then(executeNextWorkItem(1, 1, 1))
    .then(executeNextWorkItem(1, 1, 1))
    .then(clientSendPrewrite(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendPrewrite(1, 2, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 2, 1, 4))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.workloadCursor.get(1) == 4),
      assert(state.clients.get(1).committed == Set(1, 2)),
      assert(state.clients.get(1).phase == CommittedClient),
      assert(coreWellFormed),
      state' = state
    })

  run generatedPessimisticWorkloadTest = init
    .then(installTransactionWorkload(
      1,
      generatedWorkload(
        smokeConfig,
        1,
        putMutation(10),
        RequestNormalCommit,
        true,
        false,
        false,
        false,
        false,
        false,
        false,
        false
      )
    ))
    .then(executeNextWorkItem(1, 1, 1))
    .then(executeNextWorkItem(1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(executeNextWorkItem(1, 1, 2))
    .then(clientSendPrewrite(1, 1, 1, 2))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(clientSendCommit(1, 1, 1, 3))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).phase == CommittedClient),
      assert(state.workloadCursor.get(1) == 3),
      assert(not(hasActiveLock(state.engine, 1, 1))),
      assert(coreWellFormed),
      state' = state
    })

  run generatedRollbackWorkloadTest = init
    .then(installTransactionWorkload(
      1,
      generatedWorkload(
        smokeConfig,
        1,
        putMutation(10),
        RequestNormalCommit,
        false,
        false,
        false,
        false,
        false,
        false,
        false,
        true
      )
    ))
    .then(executeNextWorkItem(1, 1, 1))
    .then(executeNextWorkItem(1, 1, 1))
    .then(executeNextWorkItem(1, 1, 1))
    .then(clientSendCleanup(1, 1, 1, 1))
    .then(deliverRequestByMessage(1))
    .then(executeRequestByMessage(1))
    .then(deliverResponseByMessage(1))
    .then(handleResponseByMessage(1))
    .then(all {
      assert(state.clients.get(1).phase == AbortedClient),
      assert(state.decisions.get(1) == RolledBackDecision),
      assert(state.workloadCursor.get(1) == 3),
      assert(coreWellFormed),
      state' = state
    })

  run workloadValidationTest = init.then(all {
    assert(workloadValid(
      smokeConfig,
      directedConflictWorkload(smokeConfig, 1, 2, putMutation(10))
    )),
    assert(workloadValid(
      smokeConfig,
      directedDeadlockWorkload(smokeConfig, 1, 2)
    )),
    assert(workloadValid(
      smokeConfig,
      directedPipelinedWorkload(
        smokeConfig,
        1,
        2,
        putMutation(10),
        putMutation(20)
      )
    )),
    assert(workloadValid(
      smokeConfig,
      directedLargeWorkload(smokeConfig, 1, putMutation(10))
    )),
    assert(not(workloadValid(
      smokeConfig,
      [beginWork(smokeConfig, false, false, false, false, false, false)]
    ))),
    assert(coreWellFormed),
    state' = state
  })
}
