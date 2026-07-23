module workloads {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import constructors.* from "./constructors"
  import history.* from "./history"
  import network.* from "./network"
  import coordinator.* from "./coordinator"
  import client.transactionKeys from "./client"

  pure def beginWork(
    config: Config,
    pessimistic: bool,
    large: bool,
    pipelined: bool,
    aggressiveLocking: bool,
    fairLocking: bool,
    sharedLocking: bool
  ): WorkItem =
    emptyWorkItem(config)
      .with("kind", BeginWork)
      .with("pessimistic", pessimistic)
      .with("large", large)
      .with("pipelined", pipelined)
      .with("aggressiveLocking", aggressiveLocking)
      .with("fairLocking", fairLocking)
      .with("sharedLocking", sharedLocking)

  pure def readWork(
    config: Config,
    key: int,
    shape: ReadShape
  ): WorkItem =
    emptyWorkItem(config)
      .with("kind", ReadWork)
      .with("key", key)
      .with("readShape", shape)

  pure def writeWork(
    config: Config,
    key: int,
    mutation: MutationSpec
  ): WorkItem =
    emptyWorkItem(config)
      .with("kind", WriteWork)
      .with("key", key)
      .with("mutation", mutation)

  pure def lockWork(
    config: Config,
    key: int,
    mutation: MutationSpec,
    waitTimeout: int,
    returnValues: bool,
    checkExistence: bool,
    onlyIfExists: bool
  ): WorkItem =
    emptyWorkItem(config)
      .with("kind", LockWork)
      .with("key", key)
      .with("mutation", mutation)
      .with("waitTimeout", waitTimeout)
      .with("returnValues", returnValues)
      .with("checkExistence", checkExistence)
      .with("onlyIfExists", onlyIfExists)

  pure def commitWork(
    config: Config,
    requestedMode: RequestedMode
  ): WorkItem =
    emptyWorkItem(config)
      .with("kind", CommitWork)
      .with("requestedMode", requestedMode)

  pure def rollbackWork(config: Config): WorkItem =
    emptyWorkItem(config).with("kind", RollbackWork)

  pure def generatedWorkload(
    config: Config,
    key: int,
    mutation: MutationSpec,
    requestedMode: RequestedMode,
    pessimistic: bool,
    large: bool,
    pipelined: bool,
    aggressiveLocking: bool,
    fairLocking: bool,
    sharedLocking: bool,
    includeRead: bool,
    rollback: bool
  ): List[WorkItem] = {
    val effectiveMutation = if (sharedLocking)
      emptyMutation.with("operation", LockMutationOp)
    else
      mutation
    val primaryKey = config.keys.fold(key, (selected, candidate) =>
      if (selected == key and candidate != key) candidate else selected)
    val primaryMutation = emptyMutation
      .with("operation", PutMutationOp)
      .with("value", PresentValue(config.defaultValue))
    val primaryOperation = lockWork(
      config,
      primaryKey,
      primaryMutation,
      config.maxTTL,
      false,
      false,
      false
    )
    val begin = beginWork(
      config,
      pessimistic,
      large,
      pipelined,
      aggressiveLocking,
      fairLocking,
      sharedLocking
    )
    val operation = if (pessimistic)
      lockWork(
        config,
        key,
        effectiveMutation,
        config.maxTTL,
        true,
        true,
        false
      )
    else
      writeWork(config, key, effectiveMutation)
    val terminal = if (rollback)
      rollbackWork(config)
    else
      commitWork(config, requestedMode)
    val prefix = [begin]
    prefix
      .concat(if (includeRead) [readWork(config, key, PointReadShape)] else [])
      .concat(if (pessimistic and sharedLocking)
        [primaryOperation, operation]
      else
        [operation])
      .concat([terminal])
  }

  pure def directedCrossRegionCommit(
    config: Config,
    firstKey: int,
    secondKey: int,
    firstMutation: MutationSpec,
    secondMutation: MutationSpec,
    requestedMode: RequestedMode
  ): List[WorkItem] =
    [
      beginWork(config, false, false, false, false, false, false),
      writeWork(config, firstKey, firstMutation),
      writeWork(config, secondKey, secondMutation),
      commitWork(config, requestedMode)
    ]

  pure def directedConflictWorkload(
    config: Config,
    readKey: int,
    writeKey: int,
    mutation: MutationSpec
  ): List[WorkItem] =
    [
      beginWork(config, false, false, false, false, false, false),
      readWork(config, readKey, PointReadShape),
      writeWork(config, writeKey, mutation),
      commitWork(config, RequestNormalCommit)
    ]

  pure def directedDeadlockWorkload(
    config: Config,
    firstKey: int,
    secondKey: int
  ): List[WorkItem] = {
    val mutation = emptyMutation.with("operation", LockMutationOp)
    [
      beginWork(config, true, false, false, true, true, false),
      lockWork(config, firstKey, mutation, config.maxTTL, false, false, false),
      lockWork(config, secondKey, mutation, config.maxTTL, false, false, false),
      commitWork(config, RequestNormalCommit)
    ]
  }

  pure def directedPipelinedWorkload(
    config: Config,
    firstKey: int,
    secondKey: int,
    firstMutation: MutationSpec,
    secondMutation: MutationSpec
  ): List[WorkItem] =
    [
      beginWork(config, false, false, true, false, false, false),
      writeWork(config, firstKey, firstMutation),
      writeWork(config, secondKey, secondMutation),
      commitWork(config, RequestNormalCommit)
    ]

  pure def directedLargeWorkload(
    config: Config,
    key: int,
    mutation: MutationSpec
  ): List[WorkItem] =
    [
      beginWork(config, false, true, false, false, false, false),
      writeWork(config, key, mutation),
      commitWork(config, RequestNormalCommit)
    ]

  pure def workItemValid(config: Config, work: WorkItem): bool =
    config.keys.contains(work.key) and
      work.waitTimeout >= 0 and
      work.waitTimeout <= config.maxTTL and
      (work.kind != WriteWork and work.kind != LockWork or
        mutationDomain(config).contains(work.mutation)) and
      (work.kind != CommitWork or requestedModes.contains(work.requestedMode)) and
      (work.kind != BeginWork or (
        (not(work.pessimistic) or config.enablePessimistic) and
        (not(work.large) or config.enableLargeTransactions) and
        (not(work.pipelined) or config.enablePipelined) and
        not(work.pipelined and work.sharedLocking) and
        (not(work.aggressiveLocking or work.fairLocking or work.sharedLocking) or
          (config.enableAdvancedLocking and work.pessimistic))))

  pure def workloadValid(config: Config, items: List[WorkItem]): bool =
    if (items.length() == 0) {
      false
    } else {
      val lastIndex = items.length() - 1
      val terminal = items[lastIndex].kind
      items[0].kind == BeginWork and
        (terminal == CommitWork or terminal == RollbackWork) and
        items.indices().forall(index => workItemValid(config, items[index])) and
        items.indices().filter(index => items[index].kind == BeginWork).size() == 1 and
        items.indices().filter(index =>
          items[index].kind == CommitWork or
            items[index].kind == RollbackWork).size() == 1
    }

  pure def workloadsWellFormed(
    config: Config,
    state: ProtocolState
  ): bool =
    state.workloads.keys() == config.txns and
      state.workloadCursor.keys() == config.txns and
      config.txns.forall(txn =>
        state.workloadCursor.get(txn) >= 0 and
          state.workloadCursor.get(txn) <= state.workloads.get(txn).length() and
          (state.workloads.get(txn).length() == 0 or
            workloadValid(config, state.workloads.get(txn))))

  pure def installWorkload(
    state: ProtocolState,
    txn: int,
    items: List[WorkItem]
  ): ProtocolState =
    state
      .with("workloads", state.workloads.set(txn, items))
      .with("workloadCursor", state.workloadCursor.set(txn, 0))

  pure def workloadRemaining(state: ProtocolState, txn: int): bool =
    state.workloadCursor.get(txn) < state.workloads.get(txn).length()

  pure def currentWorkItem(
    config: Config,
    state: ProtocolState,
    txn: int
  ): WorkItem =
    if (workloadRemaining(state, txn))
      state.workloads.get(txn)[state.workloadCursor.get(txn)]
    else
      emptyWorkItem(config)

  pure def workItemEnabled(
    config: Config,
    state: ProtocolState,
    txn: int,
    work: WorkItem,
    messageId: int,
    attemptId: int
  ): bool = {
    val client = state.clients.get(txn)
    val hasMutations = transactionKeys(client).size() > 0
    val minCommitTS =
      timestampMax(client.minCommitTS, initialMinCommitTS(state, client))
    val needsCommitTS =
      hasMutations and client.pipelined and client.dirtyKeys.size() == 0
    not(state.operationRetriesPending.contains(txn)) and (
      if (work.kind == BeginWork)
      client.phase == IdleClient and
        not(work.pipelined and work.sharedLocking) and
        (not(work.pessimistic) or config.enablePessimistic) and
        (not(work.large) or config.enableLargeTransactions) and
        (not(work.pipelined) or config.enablePipelined) and
        (not(work.aggressiveLocking or work.fairLocking or work.sharedLocking) or
          (config.enableAdvancedLocking and work.pessimistic)) and
        canIssueStartTimestamp(config, state) and
        canRecord(config, state)
    else if (work.kind == WriteWork)
      client.phase == ActiveClient and
        client.pendingAttempts.size() == 0 and
        mutationDomain(config).contains(work.mutation) and
        canRecord(config, state)
    else if (work.kind == ReadWork)
      client.phase == ActiveClient and
        client.pendingAttempts.size() == 0 and
        attemptFree(config, state, attemptId) and
        messageIdFree(config, state, messageId) and
        canRecordCount(config, state, 2)
    else if (work.kind == LockWork)
      config.enablePessimistic and
        client.phase == ActiveClient and
        client.pessimistic and
        client.pendingAttempts.size() == 0 and
        (not(client.sharedLocking and
          work.mutation.operation == LockMutationOp) or
          client.primaryEstablished) and
        (not(work.onlyIfExists) or work.returnValues) and
        not(requestedSharedLock(client, work.mutation) and
          (client.aggressiveLocking or client.fairLocking)) and
        pessimisticLockUpgradeValid(state, txn, Set(work.key), work.mutation) and
        attemptFree(config, state, attemptId) and
        messageIdFree(config, state, messageId) and
        canRecord(config, state)
    else if (work.kind == CommitWork)
      client.phase == ActiveClient and
        client.pendingAttempts.size() == 0 and
        not(client.mustRollback) and
        (not(client.pipelined) or
          client.dirtyKeys.size() == 0 or
          client.flushGeneration < config.maxFlushGeneration) and
        (not(hasMutations) or commitPrimaryInvalid(client) or
          (validTimestamp(config, minCommitTS) and
            (not(needsCommitTS) or
              canSelectCommitTimestamp(config, state, minCommitTS)))) and
        canRecordCount(config, state, 2)
      else
        client.phase == ActiveClient and
          client.pendingAttempts.size() == 0 and
          canRecord(config, state)
    )
  }

  pure def executeWorkItem(
    config: Config,
    state: ProtocolState,
    txn: int,
    work: WorkItem,
    messageId: int,
    attemptId: int
  ): ProtocolState = {
    val applied = if (work.kind == BeginWork)
      beginTransaction(
        config,
        state,
        txn,
        work.pessimistic,
        work.large,
        work.pipelined,
        work.aggressiveLocking,
        work.fairLocking,
        work.sharedLocking
      )
    else if (work.kind == WriteWork)
      addMutation(state, txn, work.key, work.mutation)
    else if (work.kind == ReadWork)
      beginRead(
        config,
        state,
        txn,
        work.key,
        work.readShape,
        messageId,
        attemptId
      )
    else if (work.kind == LockWork)
      beginPessimisticLock(
        config,
        state,
        txn,
        work.key,
        work.mutation,
        work.waitTimeout,
        work.returnValues,
        work.checkExistence,
        work.onlyIfExists,
        messageId,
        attemptId
      )
    else if (work.kind == CommitWork)
      beginCommitRequest(config, state, txn, work.requestedMode)
    else
      beginRollback(config, state, txn)
    applied.with(
      "workloadCursor",
      applied.workloadCursor.set(txn, state.workloadCursor.get(txn) + 1)
    )
  }
}
