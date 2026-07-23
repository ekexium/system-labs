module coordinator {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import constructors.* from "./constructors"
  import engine.* from "./engine"
  import network.* from "./network"
  import history.* from "./history"
  import client.transactionKeys from "./client"

  pure def mutationDomain(config: Config): Set[MutationSpec] =
    config.values.map(value =>
      emptyMutation
        .with("operation", PutMutationOp)
        .with("value", PresentValue(value)))
      .union(config.values.map(value =>
        emptyMutation
          .with("operation", InsertMutationOp)
          .with("value", PresentValue(value))
          .with("constraint", ImmediateConstraint)))
      .union(Set(
        emptyMutation.with("operation", DeleteMutationOp),
        emptyMutation.with("operation", LockMutationOp),
        emptyMutation
          .with("operation", CheckNotExistsMutationOp)
          .with("constraint", DeferredConstraint),
        emptyMutation
          .with("operation", PutMutationOp)
          .with("value", PresentValue(config.defaultValue))
          .with("assertion", AssertExists),
        emptyMutation
          .with("operation", PutMutationOp)
          .with("value", PresentValue(config.defaultValue))
          .with("assertion", AssertNotExists)
      ))

  pure val requestedModes: Set[RequestedMode] =
    Set(
      RequestNormalCommit,
      RequestOnePhaseCommit,
      RequestAsyncCommit,
      RequestOnePhaseOrAsyncCommit
    )

  pure val readShapes: Set[ReadShape] =
    Set(PointReadShape, BatchReadShape, ForwardScanShape, ReverseScanShape)


  pure def recoveryScanKeys(
    config: Config,
    caller: ClientTxn
  ): Set[int] =
    if (caller.recoveryAsyncCommitAllowed and caller.recoveryLockTxnSize > 0)
      caller.recoverySecondaries
        .union(Set(caller.recoveryPrimary, caller.recoveryLockedKey))
    else
      config.keys

  pure def commitKeys(client: ClientTxn): Set[int] =
    transactionKeys(client).filter(key =>
      client.mutations.get(key).operation != CheckNotExistsMutationOp or
        client.pipelinedKeys.contains(key))

  pure def primaryCandidates(client: ClientTxn): Set[int] =
    transactionKeys(client).filter(key =>
      client.mutations.get(key).operation != CheckNotExistsMutationOp and
        not(client.mutations.get(key).shared))

  pure def selectedPrimary(client: ClientTxn): int = {
    val candidates = primaryCandidates(client)
    val choices = if (candidates.size() > 0)
      candidates
    else
      transactionKeys(client)
    choices.fold(client.primary, (selected, key) =>
      if (choices.contains(selected)) selected else key)
  }

  pure def sharedPrimaryInvalid(client: ClientTxn): bool =
    client.hasSharedLocks and
      (not(client.primaryEstablished) or
        not(primaryCandidates(client).contains(client.primary)))

  pure def regionsForKeys(config: Config, targetKeys: Set[int]): Set[int] =
    config.regions.filter(region =>
      targetKeys.exists(key => config.keyRegions.get(key) == region))

  pure def keysForRegion(
    config: Config,
    targetKeys: Set[int],
    region: int
  ): Set[int] =
    targetKeys.filter(key => config.keyRegions.get(key) == region)

  pure def primaryRegion(config: Config, client: ClientTxn): int =
    config.keyRegions.get(client.primary)

  pure def selectedTargetKey(config: Config, targetKeys: Set[int]): int =
    targetKeys.fold(config.defaultKey, (selected, key) =>
      if (targetKeys.contains(selected) and selected < key)
        selected
      else
        key)

  pure def onePhaseEligible(config: Config, client: ClientTxn): bool =
    config.enableOnePhaseCommit and
      regionsForKeys(config, transactionKeys(client)).size() == 1 and
      not(client.hasSharedLocks) and
      not(client.large) and
      not(client.pipelined)

  pure def asyncEligible(config: Config, client: ClientTxn): bool =
    config.enableAsyncCommit and
      not(client.hasSharedLocks) and
      not(client.large) and
      not(client.pipelined)

  pure def selectedCommitMode(config: Config, client: ClientTxn): CommitMode =
    if ((client.requestedMode == RequestOnePhaseCommit or
      client.requestedMode == RequestOnePhaseOrAsyncCommit) and
      onePhaseEligible(config, client))
      OnePhaseCommitMode
    else if ((client.requestedMode == RequestAsyncCommit or
      client.requestedMode == RequestOnePhaseOrAsyncCommit) and
      asyncEligible(config, client))
      AsyncCommitMode
    else
      NormalCommitMode

  pure def clearRecoveryTracking(client: ClientTxn): ClientTxn =
    client
      .with("recoveryCheckedRegions", Set())
      .with("recoveryResolvedRegions", Set())
      .with("recoveryPrimaryChecked", false)
      .with("recoveryPrimaryRolledBack", false)
      .with("recoveryPrimaryCommitTS", zeroTS)
      .with("recoveryPessimisticRollback", false)
      .with("recoveryForceSyncCommit", false)
      .with("recoveryLockedKey", client.recoveryLockedKey)
      .with("recoveryAsyncCommitAllowed", false)
      .with("recoveryMinCommitTS", zeroTS)
      .with("recoveryCommitTS", zeroTS)
      .with("recoveryInconsistent", false)
      .with("recoverySawRollback", false)
  pure def withRecoveryLockInfo(
    client: ClientTxn,
    response: RpcResponse
  ): ClientTxn =
    client
      .with("recoveryTargetTxn", response.lockTxn)
      .with("recoveryLockedKey", response.lockKey)
      .with("recoveryAsyncCommitAllowed", response.lockUseAsyncCommit)
      .with("recoveryPrimary", response.lockPrimary)
      .with("recoveryStartTS", response.lockStartTS)
      .with("recoverySecondaries", response.lockSecondaries)
      .with("recoveryLockKind", response.lockKind)
      .with("recoveryForUpdateTS", response.lockForUpdateTS)
      .with("recoveryLockTxnSize", response.lockTxnSize)
      .with("recoveryLockedWithConflict", response.lockLockedWithConflict)


  pure def observedRecoveryDecision(
    config: Config,
    state: ProtocolState,
    callerTxn: int,
    targetTxn: int
  ): Decision = {
    val caller = state.clients.get(callerTxn)
    val secondaryRegions = regionsForKeys(
      config,
      recoveryScanKeys(config, caller).exclude(Set(caller.recoveryPrimary))
    )
    val allSecondariesChecked =
      secondaryRegions.subseteq(caller.recoveryCheckedRegions)
    if (caller.recoveryTargetTxn != targetTxn) {
      UndecidedDecision
    } else if (timestampGT(caller.recoveryPrimaryCommitTS, zeroTS)) {
      CommittedDecision(caller.recoveryPrimaryCommitTS)
    } else if (caller.recoveryPrimaryRolledBack) {
      RolledBackDecision
    } else if (caller.recoveryForceSyncCommit or
      caller.recoveryInconsistent) {
      UndecidedDecision
    } else if (timestampGT(caller.recoveryCommitTS, zeroTS)) {
      CommittedDecision(caller.recoveryCommitTS)
    } else if (caller.recoverySawRollback and allSecondariesChecked) {
      RolledBackDecision
    } else if (caller.recoveryAsyncCommitAllowed and
      allSecondariesChecked and
      timestampGT(caller.recoveryMinCommitTS, zeroTS)) {
      CommittedDecision(caller.recoveryMinCommitTS)
    } else {
      UndecidedDecision
    }
  }

  pure def initialMinCommitTS(state: ProtocolState, client: ClientTxn): Timestamp = {
    val lowerBound = timestampMax(client.startTS, client.forUpdateTS)
    timestampSuccessorAt(lowerBound, state.physicalTime)
  }

  pure def canSelectCommitTimestamp(
    config: Config,
    state: ProtocolState,
    minCommitTS: Timestamp
  ): bool =
    validTimestamp(config, minCommitTS) and
      (timestampGT(minCommitTS, state.lastTS) or canIssueTimestamp(config, state))

  pure def selectCommitTimestamp(
    state: ProtocolState,
    minCommitTS: Timestamp
  ): Timestamp =
    if (timestampGT(minCommitTS, state.lastTS))
      minCommitTS
    else
      timestampSuccessorAt(state.lastTS, state.physicalTime)

  pure def beginTransaction(
    config: Config,
    state: ProtocolState,
    txn: int,
    pessimistic: bool,
    large: bool,
    pipelined: bool,
    aggressiveLocking: bool,
    fairLocking: bool,
    sharedLocking: bool
  ): ProtocolState = {
    val startTS = issueTimestamp(config, state)
    val client = emptyClient(config)
      .with("phase", ActiveClient)
      .with("startTS", startTS)
      .with("readTS", startTS)
      .with("forUpdateTS", startTS)
      .with("ttl", if (large or pipelined) config.maxTTL else 1)
      .with("pessimistic", pessimistic)
      .with("large", large)
      .with("pipelined", pipelined)
      .with("aggressiveLocking", aggressiveLocking)
      .with("fairLocking", fairLocking)
      .with("sharedLocking", sharedLocking)
    val begun = state
      .with("lastTS", startTS)
      .with("clients", state.clients.set(txn, client))
      .with("decisions", state.decisions.set(txn, UndecidedDecision))
    record(begun, beginEvent(txn, startTS, client.primary))
  }

  pure def addMutation(
    state: ProtocolState,
    txn: int,
    key: int,
    mutation: MutationSpec
  ): ProtocolState = {
    val client = state.clients.get(txn)
    val effectiveMutation =
      if (client.pessimistic and mutation.constraint == DeferredConstraint)
        mutation.with("pessimisticAction", DoConstraintCheck)
      else
        mutation
    val mutated = client
      .with("mutations", client.mutations.set(key, effectiveMutation))
      .with("dirtyKeys", if (client.pipelined)
        client.dirtyKeys.union(Set(key))
      else
        client.dirtyKeys)
    val updated = mutated.with(
      "primary",
      if (client.primaryEstablished or
        (client.pipelined and client.flushGeneration > 0))
        client.primary
      else
        selectedPrimary(mutated)
    )
    val kind = if (effectiveMutation.operation == LockMutationOp)
      LockEvent
    else
      WriteEvent
    val event = historyEvent(
      kind,
      txn,
      key,
      effectiveMutation.value,
      client.startTS,
      zeroTS,
      PrewriteRpc,
      OutcomeOk
    )
    record(state.with("clients", state.clients.set(txn, updated)), event)
  }

  pure def prepareCommit(
    config: Config,
    state: ProtocolState,
    txn: int,
    requestedMode: RequestedMode
  ): ProtocolState = {
    val previous = state.clients.get(txn).with("requestedMode", requestedMode)
    val needsFlush = previous.pipelined and previous.dirtyKeys.size() > 0
    val minCommitTS =
      timestampMax(previous.minCommitTS, initialMinCommitTS(state, previous))
    val selectNow = previous.pipelined and not(needsFlush)
    val commitTS = if (selectNow)
      selectCommitTimestamp(state, minCommitTS)
    else
      zeroTS
    val mode = if (previous.pipelined)
      NormalCommitMode
    else
      selectedCommitMode(config, previous)
    val boundedSafePhysical =
      if (state.physicalTime + config.asyncSafeWindow <
        config.maxPhysicalTime)
        state.physicalTime + config.asyncSafeWindow
      else
        config.maxPhysicalTime
    val maxCommitTS =
      if (mode == AsyncCommitMode or mode == OnePhaseCommitMode)
        {
          physical: boundedSafePhysical,
          logical: config.maxLogicalTime
        }
      else
        maxTimestamp(config)
    val requiredSafeTTL =
      boundedSafePhysical - previous.startTS.physical + 1
    val safeTTL = if (mode == AsyncCommitMode and previous.pessimistic and
      previous.ttl < requiredSafeTTL)
      requiredSafeTTL
    else
      previous.ttl
    val regions = if (needsFlush)
      regionsForKeys(config, previous.dirtyKeys)
    else
      regionsForKeys(config, transactionKeys(previous))
    val client = previous
      .with("phase", if (needsFlush)
        FlushingClient
      else if (previous.pipelined)
        CommittingPrimaryClient
      else
        PrewritingClient)
      .with("mode", mode)
      .with("primaryEstablished", true)
      .with("fallback",
        if (requestedMode == RequestOnePhaseOrAsyncCommit and
          mode == AsyncCommitMode)
          RegionFallback
        else if (mode == NormalCommitMode and
          requestedMode != RequestNormalCommit)
          ProtocolFallback
        else
          NoFallback)
      .with("commitTS", commitTS)
      .with("minCommitTS", minCommitTS)
      .with("ttl", if (previous.ttl > safeTTL) previous.ttl else safeTTL)
      .with("maxCommitTS", maxCommitTS)
      .with("pendingRegions", regions)
      .with("completedRegions", Set())
      .with("flushingKeys", if (needsFlush) previous.dirtyKeys else Set())
      .with("flushGeneration", if (needsFlush)
        previous.flushGeneration + 1
      else
        previous.flushGeneration)
      .with("commitAfterFlush", needsFlush)
      .with("prewritten", if (previous.pipelined) previous.flushed else Set())
      .with("flushed", if (needsFlush)
        previous.flushed.exclude(previous.dirtyKeys)
      else
        previous.flushed)
      .with("prewriteSent", previous.prewriteSent)
      .with("committed", Set())
      .with("cleaned", Set())
      .with("commitReturned", false)
      .with("undetermined", false)
    val prepared = state
      .with("lastTS", if (selectNow) commitTS else state.lastTS)
      .with("clients", state.clients.set(txn, client))
    val invoked = record(
      prepared,
      historyEvent(
        CommitInvokeEvent,
        txn,
        client.primary,
        MissingValue,
        client.startTS,
        commitTS,
        PrewriteRpc,
        OutcomeOk
      )
    )
    if (client.pipelined and not(needsFlush) and commitKeys(client).size() == 0) {
      val committed = client
        .with("phase", CommittedClient)
        .with("commitReturned", true)
      record(
        invoked
          .with("clients", invoked.clients.set(txn, committed))
          .with("decisions", invoked.decisions.set(
            txn,
            CommittedDecision(commitTS)
          )),
        commitReturnEvent(committed, txn)
      )
    } else {
      invoked
    }
  }

  pure def beginPipelinedFlush(
    config: Config,
    state: ProtocolState,
    txn: int
  ): ProtocolState = {
    val previous = state.clients.get(txn)
    val newlyPipelined = previous.dirtyKeys.filter(key =>
      previous.mutations.get(key).operation != NoMutationOp and
        previous.mutations.get(key).operation != CheckNotExistsMutationOp)
    val client = previous
      .with("phase", FlushingClient)
      .with("flushingKeys", previous.dirtyKeys)
      .with("flushed", previous.flushed.exclude(previous.dirtyKeys))
      .with("pipelinedKeys", previous.pipelinedKeys.union(newlyPipelined))
      .with("flushGeneration", previous.flushGeneration + 1)
      .with("commitAfterFlush", false)
      .with("pendingRegions", regionsForKeys(config, previous.dirtyKeys))
      .with("completedRegions", Set())
      .with(
        "minCommitTS",
        timestampMax(previous.minCommitTS, initialMinCommitTS(state, previous))
      )
      .with("mustRollback", false)
    state.with("clients", state.clients.set(txn, client))
  }

  pure def nextPipelinedMinCommitTS(
    state: ProtocolState,
    client: ClientTxn
  ): Timestamp =
    timestampSuccessorAt(
      timestampMax(client.startTS, client.minCommitTS),
      state.physicalTime
    )

  pure def broadcastPipelinedMinCommitTS(
    state: ProtocolState,
    txn: int
  ): ProtocolState = {
    val client = state.clients.get(txn)
    val minCommitTS = nextPipelinedMinCommitTS(state, client)
    val updatedEngine = client.flushed.fold(state.engine, (updated, key) =>
      if (hasActiveLock(updated, key, txn)) {
        val lock = holderRecord(updated, key, txn).with(
          "minCommitTS",
          timestampMax(holderRecord(updated, key, txn).minCommitTS, minCommitTS)
        )
        putLock(updated, lock)
      } else {
        updated
      })
    val updatedClient = client.with("minCommitTS", minCommitTS)
    state
      .with("engine", updatedEngine)
      .with("clients", state.clients.set(txn, updatedClient))
  }

  pure def transactionLifetimeExpired(
    state: ProtocolState,
    client: ClientTxn
  ): bool =
    client.startTS.physical + client.maxLifetime <= state.physicalTime

  pure def expireTransactionLifetime(
    state: ProtocolState,
    txn: int
  ): ProtocolState = {
    val previous = state.clients.get(txn)
    if (transactionKeys(previous).size() == 0) {
      val client = previous
        .with("phase", AbortedClient)
        .with("mustRollback", true)
      record(
        state
          .with("clients", state.clients.set(txn, client))
          .with("decisions", state.decisions.set(txn, RolledBackDecision)),
        abortReturnEvent(client, txn)
      )
    } else {
      val client = previous
        .with("phase", CleaningClient)
        .with("mustRollback", true)
      state.with("clients", state.clients.set(txn, client))
    }
  }

  pure def beginRollback(
    config: Config,
    state: ProtocolState,
    txn: int
  ): ProtocolState = {
    val previous = state.clients.get(txn)
    val targetKeys = transactionKeys(previous)
    if (targetKeys.size() == 0) {
      val client = previous.with("phase", AbortedClient)
      record(
        state
          .with("clients", state.clients.set(txn, client))
          .with("decisions", state.decisions.set(txn, RolledBackDecision)),
        abortReturnEvent(client, txn)
      )
    } else {
      val client = previous
        .with("phase", CleaningClient)
        .with("pendingRegions", regionsForKeys(config, targetKeys))
        .with("completedRegions", Set())
        .with("cleaned", Set())
      state.with("clients", state.clients.set(txn, client))
    }
  }

  pure def commitPrimaryInvalid(client: ClientTxn): bool =
    sharedPrimaryInvalid(client) or
      (client.pipelined and not(commitKeys(client).contains(client.primary)))

  pure def completeEmptyCommit(
    state: ProtocolState,
    txn: int
  ): ProtocolState = {
    val client = state.clients.get(txn)
      .with("phase", CommittedClient)
      .with("commitTS", zeroTS)
      .with("commitReturned", true)
    val invoked = record(
      state
        .with("clients", state.clients.set(txn, client))
        .with("decisions", state.decisions.set(
          txn,
          CommittedDecision(zeroTS)
        )),
      historyEvent(
        CommitInvokeEvent,
        txn,
        client.primary,
        MissingValue,
        client.startTS,
        zeroTS,
        PrewriteRpc,
        OutcomeOk
      )
    )
    record(invoked, commitReturnEvent(client, txn))
  }

  pure def beginCommitRequest(
    config: Config,
    state: ProtocolState,
    txn: int,
    requestedMode: RequestedMode
  ): ProtocolState = {
    val client = state.clients.get(txn)
    if (transactionKeys(client).size() == 0 or
      (client.pipelined and client.dirtyKeys.size() == 0 and
        commitKeys(client).size() == 0)) {
      completeEmptyCommit(state, txn)
    } else if (commitPrimaryInvalid(client)) {
      val rejected = beginRollback(config, state, txn)
      val rejectedClient = rejected.clients.get(txn).with("mustRollback", true)
      record(
        rejected.with(
          "clients",
          rejected.clients.set(txn, rejectedClient)
        ),
        historyEvent(
          CommitInvokeEvent,
          txn,
          client.primary,
          MissingValue,
          client.startTS,
          zeroTS,
          PrewriteRpc,
          OutcomeRejected
        )
      )
    } else {
      prepareCommit(config, state, txn, requestedMode)
    }
  }


  pure def baseRequest(
    config: Config,
    client: ClientTxn,
    txn: int,
    kind: RpcKind,
    region: int,
    targetKeys: Set[int]
  ): RpcRequest =
    emptyRequest(config)
      .with("kind", kind)
      .with("txn", txn)
      .with("callerTxn", txn)
      .with("region", region)
      .with("keys", targetKeys)
      .with("mutations", client.mutations)
      .with("primary", client.primary)
      .with("startTS", client.startTS)
      .with("commitTS", client.commitTS)
      .with("forUpdateTS", client.forUpdateTS)
      .with("expectedForUpdateTS", client.forUpdateTSChecks)
      .with("readTS", client.readTS)
      .with("currentTS", client.readTS)
      .with("callerStartTS", client.startTS)
      .with("ttl", client.ttl)
      .with("minCommitTS", client.minCommitTS)
      .with("maxCommitTS", client.maxCommitTS)
      .with("useAsyncCommit", client.mode == AsyncCommitMode)
      .with("tryOnePc", client.mode == OnePhaseCommitMode)
      .with("isPessimistic", client.pessimistic)
      .with("lockMode", ExclusiveLockMode)
      .with("generation", client.flushGeneration)
      .with("txnSize", transactionKeys(client).size())
      .with("resolvedLocks", client.resolvedLocks)

  pure def prewriteRequestFor(
    config: Config,
    state: ProtocolState,
    txn: int,
    region: int
  ): RpcRequest = {
    val client = state.clients.get(txn)
    baseRequest(
      config,
      client,
      txn,
      PrewriteRpc,
      region,
      keysForRegion(config, transactionKeys(client), region)
    )
  }

  pure def flushRequestFor(
    config: Config,
    state: ProtocolState,
    txn: int,
    region: int
  ): RpcRequest = {
    val client = state.clients.get(txn)
    baseRequest(
      config,
      client,
      txn,
      FlushRpc,
      region,
      keysForRegion(config, client.flushingKeys, region)
    )
      .with("useAsyncCommit", false)
      .with("tryOnePc", false)
      .with("isPessimistic", false)
  }

  pure def commitRequestFor(
    config: Config,
    state: ProtocolState,
    txn: int,
    region: int
  ): RpcRequest = {
    val client = state.clients.get(txn)
    val targetKeys =
      if (client.pipelined and client.phase == CommittingPrimaryClient)
        Set(client.primary)
      else
        commitKeys(client)
    baseRequest(
      config,
      client,
      txn,
      CommitRpc,
      region,
      keysForRegion(config, targetKeys, region)
    )
  }

  pure def cleanupRequestFor(
    config: Config,
    state: ProtocolState,
    txn: int,
    region: int
  ): RpcRequest = {
    val client = state.clients.get(txn)
    val targetKeys = if (client.phase == RollingBackPessimisticClient)
      client.lockingKeys
    else
      transactionKeys(client)
    val batchKeys = keysForRegion(config, targetKeys, region)
    val onlyPessimistic =
      client.phase == RollingBackPessimisticClient or
        (batchKeys.subseteq(client.pessimisticLocked) and
          batchKeys.intersect(client.prewriteSent).size() == 0)
    baseRequest(
      config,
      client,
      txn,
      if (onlyPessimistic) PessimisticRollbackRpc else CleanupRpc,
      region,
      batchKeys
    )
      .with("currentTS", zeroTS)
      .with(
        "forUpdateTS",
        timestampMax(client.forUpdateTS, client.maxLockedWithConflictTS)
      )
  }

  pure def readKeysForShape(
    config: Config,
    key: int,
    shape: ReadShape
  ): Set[int] = {
    match shape {
    | PointReadShape => Set(key)
    | BatchReadShape => config.keys
    | ForwardScanShape => config.keys.filter(candidate => candidate >= key)
      | ReverseScanShape => config.keys.filter(candidate => candidate < key)
    }
  }

  pure def localMutationApplies(mutation: MutationSpec): bool =
    mutation.operation == PutMutationOp or
      mutation.operation == InsertMutationOp or
      mutation.operation == DeleteMutationOp

  pure def localMutationValue(mutation: MutationSpec): MaybeValue =
    if (mutation.operation == DeleteMutationOp)
      MissingValue
    else
      mutation.value

  pure def readRemoteKeys(
    config: Config,
    client: ClientTxn,
    key: int,
    shape: ReadShape
  ): Set[int] =
    readKeysForShape(config, key, shape).filter(candidate =>
      not(localMutationApplies(client.mutations.get(candidate))))

  pure def localReadValues(
    config: Config,
    client: ClientTxn,
    targetKeys: Set[int]
  ): int -> MaybeValue =
    targetKeys.fold(
      config.keys.mapBy(_ => MissingValue),
      (values, candidate) =>
        if (localMutationApplies(client.mutations.get(candidate)))
          values.set(
            candidate,
            localMutationValue(client.mutations.get(candidate))
          )
        else
          values
    )

  pure def selectedReadRegion(
    config: Config,
    targetKeys: Set[int]
  ): int =
    regionsForKeys(config, targetKeys).fold(
      config.defaultRegion,
      (selected, region) =>
        if (not(regionsForKeys(config, targetKeys).contains(selected)) or
          region < selected)
          region
        else
          selected
    )

  pure def readRequestForRegion(
    config: Config,
    state: ProtocolState,
    txn: int,
    region: int
  ): RpcRequest = {
    val client = state.clients.get(txn)
    val remoteKeys = client.readTargetKeys.filter(candidate =>
      not(localMutationApplies(client.mutations.get(candidate))))
    baseRequest(
      config,
      client,
      txn,
      SnapshotReadRpc,
      region,
      keysForRegion(config, remoteKeys, region)
    )
      .with("primary", client.lastReadKey)
      .with("readTS", client.startTS)
      .with("readShape", client.lastReadShape)
  }

  pure def readRequestFor(
    config: Config,
    state: ProtocolState,
    txn: int,
    key: int,
    shape: ReadShape
  ): RpcRequest = {
    val client = state.clients.get(txn)
    baseRequest(
      config,
      client,
      txn,
      SnapshotReadRpc,
      config.keyRegions.get(key),
      keysForRegion(
        config,
        readRemoteKeys(config, client, key, shape),
        config.keyRegions.get(key)
      )
    )
      .with("primary", key)
      .with("readTS", client.startTS)
      .with("readShape", shape)
  }

  pure def pessimisticLockRequestFor(
    config: Config,
    state: ProtocolState,
    txn: int,
    key: int,
    mutation: MutationSpec,
    waitTimeout: int,
    returnValues: bool,
    checkExistence: bool,
    onlyIfExists: bool
  ): RpcRequest = {
    val client = state.clients.get(txn)
    val mutations = client.mutations.set(
      key,
      mutation.with("pessimisticAction", DoPessimisticCheck)
    )
    baseRequest(
      config,
      client.with("mutations", mutations),
      txn,
      PessimisticLockRpc,
      config.keyRegions.get(key),
      Set(key)
    )
      .with("forUpdateTS", client.forUpdateTS)
      .with("waitTimeout", waitTimeout)
      .with("fairLocking", client.fairLocking)
      .with("returnValues", returnValues)
      .with("checkExistence", checkExistence)
      .with("onlyIfExists", onlyIfExists)
      .with("allowLockWithConflict", client.aggressiveLocking)
      .with(
        "lockMode",
        if (client.sharedLocking and mutation.operation == LockMutationOp)
          SharedLockMode
        else
          ExclusiveLockMode
      )
  }

  pure def pessimisticLockRequestForRegion(
    config: Config,
    state: ProtocolState,
    txn: int,
    region: int
  ): RpcRequest = {
    val client = state.clients.get(txn)
    baseRequest(
      config,
      client,
      txn,
      PessimisticLockRpc,
      region,
      keysForRegion(config, client.lockingKeys, region)
    )
      .with("forUpdateTS", client.forUpdateTS)
      .with("waitTimeout", client.lockingWaitTimeout)
      .with(
        "fairLocking",
        client.fairLocking and client.lockingKeys.size() == 1
      )
      .with("returnValues", client.lockingReturnValues)
      .with("checkExistence", client.lockingCheckExistence)
      .with("onlyIfExists", client.lockingOnlyIfExists)
      .with(
        "allowLockWithConflict",
        client.aggressiveLocking and client.lockingKeys.size() == 1
      )
      .with(
        "lockMode",
        if (client.lockingShared) SharedLockMode else ExclusiveLockMode
      )
  }

  pure def heartbeatRequestFor(
    config: Config,
    state: ProtocolState,
    txn: int,
    ttl: int
  ): RpcRequest = {
    val client = state.clients.get(txn)
    baseRequest(
      config,
      client,
      txn,
      HeartbeatRpc,
      config.keyRegions.get(client.primary),
      Set(client.primary)
    ).with("ttl", ttl)
  }

  pure def clientWellFormed(
    config: Config,
    state: ProtocolState,
    txn: int
  ): bool = {
    val client = state.clients.get(txn)
    val trackedKeys = client.prewritten
      .union(client.prewriteSent)
      .union(client.committed)
      .union(client.cleaned)
      .union(client.pessimisticLocked)
      .union(client.dirtyKeys)
      .union(client.flushingKeys)
      .union(client.flushed)
    val decisionCommitted = match state.decisions.get(txn) {
    | CommittedDecision(_) => true
    | RolledBackDecision => false
    | UndecidedDecision => false
    }
    val decisionRolledBack = state.decisions.get(txn) == RolledBackDecision
    config.keys.contains(client.primary) and
      config.keys.contains(client.lastReadKey) and
      client.mutations.keys() == config.keys and
      trackedKeys.subseteq(config.keys) and
      client.pendingRegions.subseteq(config.regions) and
      client.completedRegions.subseteq(client.pendingRegions) and
      config.txns.contains(client.recoveryTargetTxn) and
      client.recoveryCheckedRegions.subseteq(config.regions) and
      client.recoveryResolvedRegions.subseteq(config.regions) and
      client.resolvedLocks.subseteq(config.txns) and
      client.pendingAttempts.subseteq(state.usedAttempts) and
      validTimestamp(config, client.startTS) and
      validTimestamp(config, client.readTS) and
      validTimestamp(config, client.commitTS) and
      validTimestamp(config, client.forUpdateTS) and
      validTimestamp(config, client.maxLockedWithConflictTS) and
      client.forUpdateTSChecks.keys() == config.keys and
      config.keys.forall(key =>
        validTimestamp(config, client.forUpdateTSChecks.get(key))) and
      validTimestamp(config, client.minCommitTS) and
      validTimestamp(config, client.maxCommitTS) and
      validTimestamp(config, client.recoveryMinCommitTS) and
      validTimestamp(config, client.recoveryCommitTS) and
      client.ttl >= 0 and
      client.ttl <=
        config.maxPhysicalTime + config.asyncSafeWindow + 1 and
      client.maxLifetime >= 0 and
      client.retries >= 0 and
      client.commitRetries >= 0 and
      client.commitRetries <= config.maxRetries and
      client.commitRetries <= client.retries and
      client.flushGeneration >= 0 and
      client.flushGeneration <= config.maxFlushGeneration and
      client.flushingKeys.subseteq(client.dirtyKeys) and
      client.flushed.subseteq(client.prewritten) and
      (client.phase != FlushingClient or
        (client.pipelined and client.flushingKeys.size() > 0)) and
      (client.pipelined or
        (client.dirtyKeys.size() == 0 and
          client.flushingKeys.size() == 0 and
          client.flushed.size() == 0 and
          client.flushGeneration == 0)) and
      (not(client.aggressiveLocking or client.fairLocking or client.sharedLocking) or
        client.pessimistic) and
      (client.phase != CommittedClient or decisionCommitted) and
      (client.phase != AbortedClient or decisionRolledBack) and
      (not(client.commitReturned) or decisionCommitted)
  }

  pure def requestOutstanding(
    state: ProtocolState,
    callerTxn: int,
    kind: RpcKind,
    region: int
  ): bool =
    state.clients.get(callerTxn).pendingAttempts.exists(attemptId => {
      val request = state.attemptRequests.get(attemptId)
      request.kind == kind and request.region == region
    })

  pure def sendRequest(
    config: Config,
    state: ProtocolState,
    messageId: int,
    attemptId: int,
    request: RpcRequest
  ): ProtocolState =
    enqueueRequest(config, state, messageId, attemptId, request)

  pure def sendPrewriteLikeRequest(
    config: Config,
    state: ProtocolState,
    messageId: int,
    attemptId: int,
    request: RpcRequest
  ): ProtocolState = {
    val txn = request.callerTxn
    val client = state.clients.get(txn).with(
      "prewriteSent",
      state.clients.get(txn).prewriteSent.union(request.keys)
    )
    sendRequest(
      config,
      state.with("clients", state.clients.set(txn, client)),
      messageId,
      attemptId,
      request
    )
  }

  pure def clearOperationRetry(
    state: ProtocolState,
    txn: int
  ): ProtocolState =
    state.with(
      "operationRetriesPending",
      state.operationRetriesPending.exclude(Set(txn))
    )

  pure def rememberOperationRetry(
    state: ProtocolState,
    request: RpcRequest
  ): ProtocolState =
    state
      .with(
        "operationRetryRequests",
        state.operationRetryRequests.set(request.callerTxn, request)
      )
      .with(
        "operationRetriesPending",
        state.operationRetriesPending.union(Set(request.callerTxn))
      )

  pure def retryOperation(
    config: Config,
    state: ProtocolState,
    txn: int,
    messageId: int,
    attemptId: int
  ): ProtocolState = {
    val stored = state.operationRetryRequests.get(txn)
    val refreshed = if (stored.kind == SnapshotReadRpc)
      stored.with("resolvedLocks", state.clients.get(txn).resolvedLocks)
    else
      stored
    val request = refreshed.with("isRetryRequest", true)
    val client = if (request.kind == PessimisticLockRpc)
      state.clients.get(txn)
        .with("phase", LockingClient)
        .with("lockingTimedOut", false)
    else if (request.kind == SnapshotReadRpc)
      state.clients.get(txn).with("phase", ReadingClient)
    else if (request.kind == PrewriteRpc)
      state.clients.get(txn).with("phase", PrewritingClient)
    else if (request.kind == FlushRpc)
      state.clients.get(txn).with("phase", FlushingClient)
    else
      state.clients.get(txn)
    val ready = clearOperationRetry(
      state.with("clients", state.clients.set(txn, client)),
      txn
    )
    sendRequest(config, ready, messageId, attemptId, request)
  }

  pure def beginRead(

    config: Config,
    state: ProtocolState,
    txn: int,
    key: int,
    shape: ReadShape,
    messageId: int,
    attemptId: int
  ): ProtocolState = {
    val previous = state.clients.get(txn)
    val targetKeys = readKeysForShape(config, key, shape)
    val remoteKeys = readRemoteKeys(config, previous, key, shape)
    val values = localReadValues(config, previous, targetKeys)
    val client = previous
      .with("phase", if (remoteKeys.size() > 0) ReadingClient else ActiveClient)
      .with("lastReadKey", key)
      .with("lastReadShape", shape)
      .with("readTargetKeys", targetKeys)
      .with("lastReadValues", values)
      .with("lastReadCommitTS", zeroTS)
      .with("pendingRegions", regionsForKeys(config, remoteKeys))
      .with("completedRegions", Set())
    val invoking = state.with("clients", state.clients.set(txn, client))
    val withEvent = record(
      invoking,
      historyEvent(
        ReadInvokeEvent,
        txn,
        key,
        MissingValue,
        client.startTS,
        zeroTS,
        SnapshotReadRpc,
        OutcomeOk
      )
    )
    if (remoteKeys.size() == 0) {
      val value = values.get(key)
      val completed = client.with("lastRead", value)
      record(
        withEvent.with("clients", withEvent.clients.set(txn, completed)),
        historyEvent(
          ReadReturnEvent,
          txn,
          key,
          value,
          client.startTS,
          zeroTS,
          SnapshotReadRpc,
          OutcomeOk
        )
      )
    } else {
      sendRequest(
        config,
        withEvent,
        messageId,
        attemptId,
        readRequestForRegion(
          config,
          withEvent,
          txn,
          selectedReadRegion(config, remoteKeys)
        )
      )
    }
  }

  pure def beginReadRegion(
    config: Config,
    state: ProtocolState,
    txn: int,
    region: int,
    messageId: int,
    attemptId: int
  ): ProtocolState =
    sendRequest(
      config,
      state,
      messageId,
      attemptId,
      readRequestForRegion(config, state, txn, region)
    )

  pure def requestedSharedLock(
    client: ClientTxn,
    mutation: MutationSpec
  ): bool =
    client.sharedLocking and mutation.operation == LockMutationOp

  pure def sharedLockPrimaryValid(
    client: ClientTxn,
    mutation: MutationSpec
  ): bool =
    not(requestedSharedLock(client, mutation)) or client.primaryEstablished

  pure def newPessimisticLockKeys(
    client: ClientTxn,
    targetKeys: Set[int]
  ): Set[int] =
    targetKeys.exclude(client.pessimisticLocked)

  pure def pessimisticLockUpgradeValid(
    state: ProtocolState,
    txn: int,
    targetKeys: Set[int],
    mutation: MutationSpec
  ): bool = {
    val client = state.clients.get(txn)
    requestedSharedLock(client, mutation) or
      targetKeys.intersect(client.pessimisticLocked).forall(key =>
        not(hasActiveLock(state.engine, key, txn)) or
          holderRecord(state.engine, key, txn).mode != SharedLockMode)
  }

  pure def beginPessimisticLockBatch(
    config: Config,
    state: ProtocolState,
    txn: int,
    targetKeys: Set[int],
    mutation: MutationSpec,
    waitTimeout: int,
    returnValues: bool,
    checkExistence: bool,
    onlyIfExists: bool,
    firstRegion: int,
    messageId: int,
    attemptId: int
  ): ProtocolState = {
    val current = state.clients.get(txn)
    val newKeys = newPessimisticLockKeys(current, targetKeys)
    val shared = requestedSharedLock(current, mutation)
    val mutations = targetKeys.fold(
      current.mutations,
      (updated, key) => {
        val keyShared =
          if (current.pessimisticLocked.contains(key) and
            hasActiveLock(state.engine, key, txn))
            holderRecord(state.engine, key, txn).mode == SharedLockMode
          else
            shared
        updated.set(
          key,
          mutation.with("pessimisticAction", DoPessimisticCheck).with("shared", keyShared)
        )
      }
    )
    if (newKeys.size() == 0) {
      state.with(
        "clients",
        state.clients.set(txn, current.with("mutations", mutations))
      )
    } else {
      val forUpdateTS = issueTimestamp(config, state)
      val previous = current
        .with("forUpdateTS", forUpdateTS)
        .with("mutations", mutations)
      val statementEstablishedPrimary =
        not(previous.primaryEstablished) and not(shared)
      val establishesPrimary =
        previous.primaryEstablished or not(shared)
      val primary = if (previous.primaryEstablished)
        previous.primary
      else if (not(shared))
        selectedTargetKey(config, newKeys)
      else
        previous.primary
      val client = previous
        .with("mutations", mutations)
        .with("phase", LockingClient)
        .with("primary", primary)
        .with("primaryEstablished", establishesPrimary)
        .with("hasSharedLocks", previous.hasSharedLocks)
        .with("lockingKeys", newKeys)
        .with("lockingEstablishedPrimary", statementEstablishedPrimary)
        .with("lockingPreviousMutations", current.mutations)
        .with("lockingShared", shared)
        .with("lockingWaitTimeout", waitTimeout)
        .with("lockingReturnValues", returnValues)
        .with("lockingTimedOut", false)
        .with("lockingCheckExistence", checkExistence)
        .with("lockingOnlyIfExists", onlyIfExists)
        .with("lockingValues", config.keys.mapBy(_ => MissingValue))
        .with("lockingExisting", Set())
        .with("pendingRegions", regionsForKeys(config, newKeys))
        .with("completedRegions", Set())
      val updated = state
        .with("lastTS", forUpdateTS)
        .with("clients", state.clients.set(txn, client))
      sendRequest(
        config,
        updated,
        messageId,
        attemptId,
        pessimisticLockRequestForRegion(config, updated, txn, firstRegion)
      )
    }
  }

  pure def beginPessimisticLock(
    config: Config,
    state: ProtocolState,
    txn: int,
    key: int,
    mutation: MutationSpec,
    waitTimeout: int,
    returnValues: bool,
    checkExistence: bool,
    onlyIfExists: bool,
    messageId: int,
    attemptId: int
  ): ProtocolState =
    beginPessimisticLockBatch(
      config,
      state,
      txn,
      Set(key),
      mutation,
      waitTimeout,
      returnValues,
      checkExistence,
      onlyIfExists,
      config.keyRegions.get(key),
      messageId,
      attemptId
    )

  pure def prewriteSucceeded(outcome: RpcOutcome): bool =
    outcome == OutcomeOk or
      outcome == OutcomeAsyncPrewritten or
      outcome == OutcomeOnePcCommitted

  pure def prewriteRequestMatchesMode(
    client: ClientTxn,
    request: RpcRequest
  ): bool =
    (client.phase == PrewritingClient or client.phase == ResolvingClient) and
      not(client.mustRollback) and
      ((client.mode == OnePhaseCommitMode and request.tryOnePc) or
        (client.mode == AsyncCommitMode and request.useAsyncCommit) or
        (client.mode == NormalCommitMode and (
          (not(request.tryOnePc) and not(request.useAsyncCommit)) or
            client.fallback != NoFallback
        )))

  pure def prewriteResponseNeedsCommitTimestamp(
    state: ProtocolState,
    response: RpcResponse
  ): bool = {
    val request = response.request
    val client = state.clients.get(request.callerTxn)
    val prewritten = client.prewritten.union(request.keys)
    val fallsBackToNormal =
      client.mode != NormalCommitMode and
        prewriteSucceeded(response.outcome) and
        response.minCommitTS == zeroTS
    prewriteRequestMatchesMode(client, request) and
      response.outcome != OutcomeOnePcCommitted and
      prewriteSucceeded(response.outcome) and
      transactionKeys(client).subseteq(prewritten) and
      (client.mode == NormalCommitMode or fallsBackToNormal)
  }

  pure def flushResponseNeedsCommitTimestamp(
    state: ProtocolState,
    response: RpcResponse
  ): bool = {
    val request = response.request
    val client = state.clients.get(request.callerTxn)
    val flushed = client.flushed.union(request.keys)
    request.generation == client.flushGeneration and
      not(client.mustRollback) and
      (client.phase == FlushingClient or
        client.phase == ResolvingClient) and
      response.outcome == OutcomeOk and
      client.flushingKeys.subseteq(flushed) and
      client.commitAfterFlush
  }

  pure def commitResponseNeedsCommitTimestamp(
    config: Config,
    state: ProtocolState,
    response: RpcResponse
  ): bool = {
    val request = response.request
    val client = state.clients.get(request.callerTxn)
    response.outcome == OutcomeCommitTsExpired and
      client.phase == CommittingPrimaryClient and
      request.keys.contains(client.primary) and
      client.commitRetries < config.maxRetries
  }

  pure def responseCommitTimestampAvailable(
    config: Config,
    state: ProtocolState,
    response: RpcResponse
  ): bool = {
    val client = state.clients.get(response.request.callerTxn)
    val minCommitTS =
      timestampMax(client.minCommitTS, response.minCommitTS)
    if (prewriteResponseNeedsCommitTimestamp(state, response) or
      flushResponseNeedsCommitTimestamp(state, response) or
      commitResponseNeedsCommitTimestamp(config, state, response))
      canSelectCommitTimestamp(config, state, minCommitTS)
    else
      true
  }

  pure def commitReturnEvent(client: ClientTxn, txn: int): HistoryEvent =
    historyEvent(
      CommitReturnEvent,
      txn,
      client.primary,
      MissingValue,
      client.startTS,
      client.commitTS,
      CommitRpc,
      OutcomeOk
    )

  pure def abortReturnEvent(client: ClientTxn, txn: int): HistoryEvent =
    historyEvent(
      AbortReturnEvent,
      txn,
      client.primary,
      MissingValue,
      client.startTS,
      zeroTS,
      CleanupRpc,
      OutcomeOk
    )

  pure def handlePrewriteResponse(
    config: Config,
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState = {
    val request = response.request
    val txn = request.callerTxn
    val client = state.clients.get(txn)
    val youngerOptimisticLock =
      response.outcome == OutcomeLocked and
        not(client.pessimistic) and
        config.txns.contains(response.lockTxn) and
        timestampGT(
          state.clients.get(response.lockTxn).startTS,
          client.startTS
        )
    val observedMinCommitTS =
      timestampMax(client.minCommitTS, response.minCommitTS)
    if (not(prewriteRequestMatchesMode(client, request))) {
      state
    } else if (prewriteSucceeded(response.outcome) and
      not(client.mode != NormalCommitMode and
        response.minCommitTS == zeroTS)) {
      val prewritten = client.prewritten.union(request.keys)
      val completed = client.completedRegions.union(Set(request.region))
      val allPrepared = transactionKeys(client).subseteq(prewritten)
      val commitTS = if (allPrepared and client.mode == NormalCommitMode)
        selectCommitTimestamp(state, observedMinCommitTS)
      else
        client.commitTS
      val timestampedState =
        if (allPrepared and client.mode == NormalCommitMode)
          state.with("lastTS", commitTS)
        else
          state
      val expired = allPrepared and
        response.outcome != OutcomeOnePcCommitted and
        transactionLifetimeExpired(timestampedState, client)
      if (response.outcome == OutcomeOnePcCommitted) {
        val committed = client
          .with("phase", CommittedClient)
          .with("prewritten", prewritten)
          .with("completedRegions", completed)
          .with("commitReturned", true)
          .with("commitTS", response.commitTS)
          .with("minCommitTS", observedMinCommitTS)
          .with("undetermined", false)
        record(
          state
            .with("lastTS", timestampMax(state.lastTS, response.commitTS))
            .with("clients", state.clients.set(txn, committed)),
          commitReturnEvent(committed, txn)
        )
      } else if (expired) {
        val failed = client
          .with("phase", CleaningClient)
          .with("mustRollback", true)
          .with("prewritten", prewritten)
          .with("completedRegions", completed)
          .with("minCommitTS", observedMinCommitTS)
          .with("commitTS", commitTS)
        timestampedState.with(
          "clients",
          timestampedState.clients.set(txn, failed)
        )
      } else if (allPrepared and client.mode == AsyncCommitMode) {
        val committed = client
          .with("phase", CommittedClient)
          .with("prewritten", prewritten)
          .with("completedRegions", completed)
          .with("commitReturned", true)
          .with(
            "commitTS",
            timestampMax(client.commitTS, observedMinCommitTS)
          )
          .with("minCommitTS", observedMinCommitTS)
          .with("undetermined", false)
        val decided = state
          .with("lastTS", timestampMax(state.lastTS, committed.commitTS))
          .with("clients", state.clients.set(txn, committed))
          .with("decisions", state.decisions.set(
            txn,
            CommittedDecision(committed.commitTS)
          ))
        record(decided, commitReturnEvent(committed, txn))
      } else if (allPrepared and commitKeys(client).size() == 0) {
        val committed = client
          .with("phase", CommittedClient)
          .with("prewritten", prewritten)
          .with("completedRegions", completed)
          .with("commitReturned", true)
          .with("minCommitTS", observedMinCommitTS)
          .with("commitTS", commitTS)
        val decided = timestampedState
          .with("clients", timestampedState.clients.set(txn, committed))
          .with("decisions", timestampedState.decisions.set(
            txn,
            CommittedDecision(committed.commitTS)
          ))
        record(decided, commitReturnEvent(committed, txn))
      } else {
        val phase = if (state.operationRetriesPending.contains(txn))
          ResolvingClient
        else if (allPrepared)
          CommittingPrimaryClient
        else
          PrewritingClient
        val updated = client
          .with("phase", phase)
          .with("mustRollback", client.mustRollback)
          .with("prewritten", prewritten)
          .with("completedRegions", completed)
          .with("minCommitTS", observedMinCommitTS)
          .with("commitTS", commitTS)
        timestampedState.with(
          "clients",
          timestampedState.clients.set(txn, updated)
        )
      }
    } else if (((response.outcome == OutcomeCommitTsTooLarge or
      response.outcome == OutcomeRejected) or
      (prewriteSucceeded(response.outcome) and
        response.minCommitTS == zeroTS)) and
      client.mode != NormalCommitMode) {
      val prewritten = client.prewritten.union(request.keys)
      val completed = client.completedRegions.union(Set(request.region))
      val allPrepared = transactionKeys(client).subseteq(prewritten)
      val commitTS = if (allPrepared)
        selectCommitTimestamp(state, observedMinCommitTS)
      else
        client.commitTS
      val fallback = client
        .with("mode", NormalCommitMode)
        .with("fallback", if (client.mode == OnePhaseCommitMode)
          RegionFallback
        else
          CommitTsFallback)
        .with("prewritten", prewritten)
        .with("completedRegions", completed)
        .with("minCommitTS", observedMinCommitTS)
        .with("commitTS", commitTS)
        .with("phase", if (allPrepared and commitKeys(client).size() == 0)
          CommittedClient
        else if (allPrepared)
          CommittingPrimaryClient
        else
          PrewritingClient)
        .with(
          "commitReturned",
          allPrepared and commitKeys(client).size() == 0
        )
      val timestampedState = if (allPrepared)
        state.with("lastTS", commitTS)
      else
        state
      val fallbackState = clearOperationRetry(
        timestampedState.with(
          "clients",
          timestampedState.clients.set(txn, fallback)
        ),
        txn
      )
      if (allPrepared and commitKeys(client).size() == 0) {
        val decided = fallbackState.with(
          "decisions",
          fallbackState.decisions.set(txn, CommittedDecision(commitTS))
        )
        record(decided, commitReturnEvent(fallback, txn))
      } else {
        fallbackState
      }
    } else if (response.outcome == OutcomeLocked and
      not(youngerOptimisticLock)) {
      val resolving = withRecoveryLockInfo(
        clearRecoveryTracking(client),
        response
      ).with("phase", ResolvingClient)
      rememberOperationRetry(
        state.with("clients", state.clients.set(txn, resolving)),
        request
      )
    } else if (response.outcome == OutcomeWait) {
      val resolving = withRecoveryLockInfo(
        clearRecoveryTracking(client),
        response
      ).with("phase", ResolvingClient)
      rememberOperationRetry(
        state.with("clients", state.clients.set(txn, resolving)),
        request
      )
    } else {
      val needsCleanup =
        client.prewritten.size() > 0 or client.prewriteSent.size() > 0
      val failed = client.with(
        "phase",
        if (needsCleanup) CleaningClient else AbortedClient
      )
      val failedState = clearOperationRetry(
        state.with("clients", state.clients.set(txn, failed)),
        txn
      )
      if (needsCleanup)
        failedState
      else
        record(
          failedState.with("decisions", state.decisions.set(txn, RolledBackDecision)),
          abortReturnEvent(failed, txn)
        )
    }
  }

  pure def handleFlushResponse(
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState = {
    val request = response.request
    val txn = request.callerTxn
    val client = state.clients.get(txn)
    if (request.generation != client.flushGeneration or
      client.mustRollback or
      (client.phase != FlushingClient and
        client.phase != ResolvingClient)) {
      state
    } else if (response.outcome == OutcomeOk) {
      val flushed = client.flushed.union(request.keys)
      val prewritten = client.prewritten.union(request.keys)
      val completed = client.completedRegions.union(Set(request.region))
      val allFlushed = client.flushingKeys.subseteq(flushed)
      val needsCommitTS = allFlushed and client.commitAfterFlush
      val commitTS = if (needsCommitTS)
        selectCommitTimestamp(
          state,
          timestampMax(client.minCommitTS, response.minCommitTS)
        )
      else
        client.commitTS
      val updated = client
        .with("flushed", flushed)
        .with("prewritten", prewritten)
        .with("completedRegions", completed)
        .with("commitTS", commitTS)
        .with(
          "minCommitTS",
          timestampMax(client.minCommitTS, response.minCommitTS)
        )
        .with("dirtyKeys", if (allFlushed)
          client.dirtyKeys.exclude(client.flushingKeys)
        else
          client.dirtyKeys)
        .with("flushingKeys", if (allFlushed) Set() else client.flushingKeys)
        .with("phase", if (state.operationRetriesPending.contains(txn))
          ResolvingClient
        else if (not(allFlushed))
          FlushingClient
        else if (client.commitAfterFlush)
          CommittingPrimaryClient
        else
          ActiveClient)
        .with("mustRollback", client.mustRollback)
      val progressed = state
        .with("lastTS", if (needsCommitTS) commitTS else state.lastTS)
        .with("clients", state.clients.set(txn, updated))
      if (needsCommitTS and commitKeys(client).size() == 0) {
        val committed = updated
          .with("phase", CommittedClient)
          .with("commitReturned", true)
        record(
          progressed
            .with("clients", progressed.clients.set(txn, committed))
            .with("decisions", progressed.decisions.set(
              txn,
              CommittedDecision(committed.commitTS)
            )),
          commitReturnEvent(committed, txn)
        )
      } else {
        progressed
      }
    } else if (response.outcome == OutcomeLocked) {
      val resolving = withRecoveryLockInfo(
        clearRecoveryTracking(client),
        response
      ).with("phase", ResolvingClient)
      rememberOperationRetry(
        state.with("clients", state.clients.set(txn, resolving)),
        request
      )
    } else if (response.outcome == OutcomeWait) {
      val resolving = withRecoveryLockInfo(
        clearRecoveryTracking(client),
        response
      ).with("phase", ResolvingClient)
      rememberOperationRetry(
        state.with("clients", state.clients.set(txn, resolving)),
        request
      )
    } else {
      val failed = client
        .with("phase", CleaningClient)
        .with("mustRollback", true)
      clearOperationRetry(
        state.with("clients", state.clients.set(txn, failed)),
        txn
      )
    }
  }

  pure def handleCommitResponse(
    config: Config,
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState = {
    val request = response.request
    val txn = request.callerTxn
    val client = state.clients.get(txn)
    if (response.outcome == OutcomeOk or response.outcome == OutcomeAlreadyCommitted) {
      val committedKeys = client.committed.union(request.keys)
      val primaryDone = request.keys.contains(client.primary)
      val allDone = commitKeys(client).subseteq(committedKeys)
      val updated = client
        .with("committed", committedKeys)
        .with("undetermined", false)
        .with("commitReturned", client.commitReturned or primaryDone)
        .with("phase", if (allDone) CommittedClient else CommittingSecondariesClient)
      val committedState = state.with("clients", state.clients.set(txn, updated))
      if (primaryDone and not(client.commitReturned))
        record(committedState, commitReturnEvent(updated, txn))
      else
        committedState
    } else if (commitResponseNeedsCommitTimestamp(config, state, response)) {
      val minCommitTS = timestampMax(
        client.minCommitTS,
        timestampMax(client.commitTS, response.minCommitTS)
      )
      val commitTS = selectCommitTimestamp(state, minCommitTS)
      val retrying = client
        .with("minCommitTS", minCommitTS)
        .with("commitTS", commitTS)
        .with("retries", client.retries + 1)
        .with("commitRetries", client.commitRetries + 1)
        .with("phase", CommittingPrimaryClient)
      state
        .with("lastTS", commitTS)
        .with("clients", state.clients.set(txn, retrying))
    } else if (response.outcome == OutcomeCommitTsExpired and
      request.keys.contains(client.primary)) {
      val cleaning = client.with("phase", CleaningClient)
      state.with("clients", state.clients.set(txn, cleaning))
    } else if (client.commitReturned) {
      state
    } else if (response.outcome == OutcomeAlreadyRolledBack or
      response.outcome == OutcomeTxnNotFound) {
      val failed = client
        .with("phase", CleaningClient)
        .with("mustRollback", true)
      state.with("clients", state.clients.set(txn, failed))
    } else {
      val uncertain = client
        .with("phase", CommittingPrimaryClient)
        .with("undetermined", true)
      state.with("clients", state.clients.set(txn, uncertain))
    }
  }

  pure def handleCleanupResponse(
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState = {
    val request = response.request
    val txn = request.callerTxn
    val client = state.clients.get(txn)
    if (request.kind == PessimisticRollbackRpc and
      client.phase != RollingBackPessimisticClient and
      client.phase != CleaningClient) {
      state
    } else if (client.phase == RollingBackPessimisticClient and
      (response.outcome == OutcomePessimisticRolledBack or
        response.outcome == OutcomeOk or
        response.outcome == OutcomeAlreadyRolledBack)) {
      val cleaned = client.cleaned.union(request.keys)
      val allCleaned = client.lockingKeys.subseteq(cleaned)
      val mutations = if (allCleaned)
        client.lockingKeys.fold(
          client.mutations,
          (updatedMutations, key) =>
            updatedMutations.set(
              key,
              client.lockingPreviousMutations.get(key)
            )
        )
      else
        client.mutations
      val surviving = client.with("mutations", mutations)
      val hasSharedLocks = mutations.keys().exists(key =>
        mutations.get(key).shared)
      val updated = client
        .with("cleaned", if (allCleaned) Set() else cleaned)
        .with("completedRegions", if (allCleaned) Set() else
          client.completedRegions.union(Set(request.region)))
        .with("mutations", mutations)
        .with(
          "hasSharedLocks",
          if (allCleaned) hasSharedLocks else client.hasSharedLocks
        )
        .with(
          "primaryEstablished",
          if (allCleaned and client.lockingEstablishedPrimary)
            false
          else
            client.primaryEstablished
        )
        .with(
          "primary",
          if (allCleaned and client.lockingEstablishedPrimary)
            selectedPrimary(surviving)
          else
            client.primary
        )
        .with(
          "pessimisticLocked",
          if (allCleaned)
            client.pessimisticLocked.exclude(client.lockingKeys)
          else
            client.pessimisticLocked
        )
        .with("lockingKeys", if (allCleaned) Set() else client.lockingKeys)
        .with(
          "lockingEstablishedPrimary",
          if (allCleaned) false else client.lockingEstablishedPrimary
        )
        .with("lockingShared", if (allCleaned) false else client.lockingShared)
        .with(
          "lockingTimedOut",
          if (allCleaned) false else client.lockingTimedOut
        )
        .with(
          "lockingPreviousMutations",
          if (allCleaned)
            client.mutations.keys().mapBy(key => emptyMutation)
          else
            client.lockingPreviousMutations
        )
        .with("phase", if (allCleaned)
          ActiveClient
        else
          RollingBackPessimisticClient)
      state.with("clients", state.clients.set(txn, updated))
    } else if (response.outcome == OutcomeAlreadyCommitted) {
      val committedKeys = client.committed
        .union(request.keys)
        .union(Set(client.primary))
      val allCommitted = commitKeys(client).subseteq(committedKeys)
      val committed = client
        .with("committed", committedKeys)
        .with("commitTS", response.commitTS)
        .with("commitReturned", true)
        .with(
          "phase",
          if (allCommitted) CommittedClient else CommittingSecondariesClient
        )
        .with("mustRollback", false)
      val committedState = state
        .with("clients", state.clients.set(txn, committed))
        .with(
          "decisions",
          state.decisions.set(txn, CommittedDecision(response.commitTS))
        )
      if (client.commitReturned)
        committedState
      else
        record(committedState, commitReturnEvent(committed, txn))
    } else if (response.outcome == OutcomeTtlExpired or
      response.outcome == OutcomePessimisticRolledBack or
      response.outcome == OutcomeOk or
      response.outcome == OutcomeAlreadyRolledBack) {
      val cleaned = client.cleaned.union(request.keys)
      val allCleaned = transactionKeys(client).subseteq(cleaned)
      val updated = client
        .with("cleaned", cleaned)
        .with("phase", if (allCleaned) AbortedClient else CleaningClient)
      val cleanedState = state.with("clients", state.clients.set(txn, updated))
      if (allCleaned)
        record(
          cleanedState.with("decisions", state.decisions.set(txn, RolledBackDecision)),
          abortReturnEvent(updated, txn)
        )
      else
        cleanedState
    } else {
      state
    }
  }

  pure def handleReadResponse(
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState = {
    val request = response.request
    val txn = request.callerTxn
    val client = state.clients.get(txn)
    if (response.outcome == OutcomeOk) {
      val values = request.keys.fold(
        client.lastReadValues,
        (merged, key) => merged.set(key, response.values.get(key))
      )
      val completedRegions = client.completedRegions.union(Set(request.region))
      val allCompleted = client.pendingRegions.subseteq(completedRegions)
      val commitTS = if (request.keys.contains(client.lastReadKey))
        response.commitTS
      else
        client.lastReadCommitTS
      val value = values.get(client.lastReadKey)
      val updated = client
        .with("phase", if (allCompleted) ActiveClient else ReadingClient)
        .with("lastRead", value)
        .with("lastReadValues", values)
        .with("lastReadCommitTS", commitTS)
        .with("completedRegions", completedRegions)
      val progressed = clearOperationRetry(
        state.with("clients", state.clients.set(txn, updated)),
        txn
      )
      if (allCompleted)
        record(
          progressed,
          historyEvent(
            ReadReturnEvent,
            txn,
            client.lastReadKey,
            value,
            client.startTS,
            commitTS,
            SnapshotReadRpc,
            OutcomeOk
          )
        )
      else
        progressed
    } else if (response.outcome == OutcomeLocked) {
      val resolving = withRecoveryLockInfo(
        clearRecoveryTracking(client),
        response
      ).with("phase", ResolvingClient)
      rememberOperationRetry(
        state.with("clients", state.clients.set(txn, resolving)),
        request
      )
    } else {
      clearOperationRetry(
        state.with(
          "clients",
          state.clients.set(txn, client.with("phase", ActiveClient))
        ),
        txn
      )
    }
  }

  pure def addWaits(
    state: ProtocolState,
    request: RpcRequest
  ): ProtocolState = {
    val caller = request.callerTxn
    val deadline = state.physicalTime + request.waitTimeout
    val waits = request.keys.fold(state.waits, (currentWaits, key) =>
      state.engine.locks.get(key).holders.fold(currentWaits, (records, holder) =>
        if (holder != caller)
          records.union(Set({
            waiter: caller,
            holder: holder,
            key: key,
            deadline: deadline,
            fair: state.clients.get(caller).fairLocking
          }))
        else
          records))
    val withQueues = request.keys.fold(state.engine, (updated, key) =>
      if (updated.locks.get(key).holders.exists(holder => holder != caller))
        appendWaiter(updated, key, caller)
      else
        updated)
    state.with("waits", waits).with("engine", withQueues)
  }

  pure def handlePessimisticLockResponse(
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState = {
    val request = response.request
    val txn = request.callerTxn
    val settledState = if (response.outcome == OutcomeWait)
      state
    else
      state
        .with("waits", state.waits.filter(wait => wait.waiter != txn))
        .with("engine", removeWaiterEverywhere(state.engine, txn))
    val client = settledState.clients.get(txn)
    if (response.outcome == OutcomeOk) {
      val lockedKeys = if (request.onlyIfExists)
        request.keys.intersect(response.existing)
      else
        request.keys
      val completed = client.completedRegions.union(Set(request.region))
      val allCompleted = client.pendingRegions.subseteq(completed)
      val values = request.keys.fold(
        client.lockingValues,
        (updatedValues, key) =>
          updatedValues.set(key, response.values.get(key))
      )
      val existing = client.lockingExisting.union(response.existing)
      val returnedValue = request.keys.fold(client.lastRead, (selected, key) =>
        response.values.get(key))
      val actualForUpdateTS = if (request.allowLockWithConflict)
        timestampMax(client.maxLockedWithConflictTS, response.commitTS)
      else
        client.maxLockedWithConflictTS
      val checks = if (request.allowLockWithConflict)
        lockedKeys.fold(client.forUpdateTSChecks, (updatedChecks, key) =>
          updatedChecks.set(key, response.lockedWithConflictTS.get(key)))
      else
        client.forUpdateTSChecks
      val mutations = request.keys.exclude(lockedKeys)
        .fold(client.mutations, (updatedMutations, key) =>
          updatedMutations.set(
            key,
            client.lockingPreviousMutations.get(key)
          ))
      val mutationUpdated = client.with("mutations", mutations)
      val statementLocked =
        client.pessimisticLocked.intersect(client.lockingKeys).union(lockedKeys)
      val keepEstablishedPrimary =
        not(client.lockingEstablishedPrimary) or statementLocked.size() > 0
      val updated = mutationUpdated
        .with("phase", if (allCompleted) ActiveClient else LockingClient)
        .with(
          "pessimisticLocked",
          client.pessimisticLocked.union(lockedKeys)
        )
        .with(
          "hasSharedLocks",
          client.hasSharedLocks or
            (client.lockingShared and lockedKeys.size() > 0)
        )
        .with("maxLockedWithConflictTS", actualForUpdateTS)
        .with("forUpdateTSChecks", checks)
        .with("dirtyKeys", if (client.pipelined)
          client.dirtyKeys.union(lockedKeys)
        else
          client.dirtyKeys)
        .with("lastRead", returnedValue)
        .with("lockingValues", values)
        .with("lockingExisting", existing)
        .with("completedRegions", completed)
        .with("lockingKeys", if (allCompleted) Set() else client.lockingKeys)
        .with(
          "primaryEstablished",
          client.primaryEstablished and
            (not(allCompleted) or keepEstablishedPrimary)
        )
        .with(
          "lockingEstablishedPrimary",
          if (allCompleted) false else client.lockingEstablishedPrimary
        )
        .with("lockingShared", if (allCompleted) false else client.lockingShared)
        .with(
          "lockingTimedOut",
          if (allCompleted) false else client.lockingTimedOut
        )
        .with(
          "primary",
          if (client.primaryEstablished and
            (not(allCompleted) or keepEstablishedPrimary))
            client.primary
          else
            selectedPrimary(mutationUpdated)
        )
      clearOperationRetry(
        settledState.with(
          "clients",
          settledState.clients.set(txn, updated)
        ),
        txn
      )
    } else if (response.outcome == OutcomeWait) {
      val waiting = withRecoveryLockInfo(
        clearRecoveryTracking(client),
        response
      ).with("phase", LockingClient)
      rememberOperationRetry(
        settledState.with(
          "clients",
          settledState.clients.set(txn, waiting)
        ),
        request
      )
    } else if (response.outcome == OutcomeLocked) {
      val resolving = withRecoveryLockInfo(
        clearRecoveryTracking(client),
        response
      ).with("phase", ResolvingClient)
      rememberOperationRetry(
        settledState.with(
          "clients",
          settledState.clients.set(txn, resolving)
        ),
        request
      )
    } else {
      val failed = client
        .with("phase", RollingBackPessimisticClient)
        .with("completedRegions", Set())
        .with("cleaned", Set())
      clearOperationRetry(
        settledState.with(
          "clients",
          settledState.clients.set(txn, failed)
        ),
        txn
      )
    }
  }

  pure def beginPessimisticStatementRollback(
    state: ProtocolState,
    txn: int
  ): ProtocolState = {
    val failed = state.clients.get(txn)
      .with("phase", RollingBackPessimisticClient)
      .with("completedRegions", Set())
      .with("cleaned", Set())
    clearOperationRetry(
      state
        .with("clients", state.clients.set(txn, failed))
        .with("waits", state.waits.filter(wait => wait.waiter != txn))
        .with("engine", removeWaiterEverywhere(state.engine, txn)),
      txn
    )
  }
  pure def finishPessimisticStatementRollback(
    state: ProtocolState,
    txn: int
  ): ProtocolState = {
    val client = state.clients.get(txn)
    val mutations = client.lockingKeys.fold(
      client.mutations,
      (updatedMutations, key) =>
        updatedMutations.set(
          key,
          client.lockingPreviousMutations.get(key)
        )
    )
    val surviving = client.with("mutations", mutations)
    val rollbackAttempts = client.pendingAttempts.filter(attemptId =>
      state.attemptRequests.get(attemptId).kind == PessimisticRollbackRpc)
    val updated = surviving
      .with("phase", ActiveClient)
      .with("cleaned", Set())
      .with("completedRegions", Set())
      .with(
        "hasSharedLocks",
        mutations.keys().exists(key => mutations.get(key).shared)
      )
      .with(
        "primaryEstablished",
        if (client.lockingEstablishedPrimary)
          false
        else
          client.primaryEstablished
      )
      .with(
        "primary",
        if (client.lockingEstablishedPrimary)
          selectedPrimary(surviving)
        else
          client.primary
      )
      .with(
        "pessimisticLocked",
        client.pessimisticLocked.exclude(client.lockingKeys)
      )
      .with("lockingKeys", Set())
      .with("lockingEstablishedPrimary", false)
      .with("lockingShared", false)
      .with("lockingTimedOut", false)
      .with(
        "lockingPreviousMutations",
        client.mutations.keys().mapBy(key => emptyMutation)
      )
      .with("lockingValues", client.lockingValues.keys().mapBy(_ => MissingValue))
      .with("lockingExisting", Set())
      .with(
        "pendingAttempts",
        client.pendingAttempts.exclude(rollbackAttempts)
      )
    state.with("clients", state.clients.set(txn, updated))
  }

  pure def handleStatusResponse(
    config: Config,
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState = {
    val callerTxn = response.request.callerTxn
    val targetTxn = response.request.txn
    val previous = state.clients.get(callerTxn)
    val caller = if (previous.recoveryTargetTxn == targetTxn)
      previous
    else
      clearRecoveryTracking(previous).with("recoveryTargetTxn", targetTxn)
    val primaryMismatch = response.outcome == OutcomePrimaryMismatch
    val lockObserved = if (primaryMismatch)
      caller
        .with("recoveryPrimary", response.lockPrimary)
        .with("recoveryStartTS", response.lockStartTS)
        .with("recoverySecondaries", response.lockSecondaries)
        .with("recoveryLockKind", response.lockKind)
        .with("recoveryForUpdateTS", response.lockForUpdateTS)
        .with("recoveryLockTxnSize", response.lockTxnSize)
        .with("recoveryLockedWithConflict", response.lockLockedWithConflict)
    else
      caller
    val minCommitTS = timestampMax(
      caller.recoveryMinCommitTS,
      response.minCommitTS
    )
    val primaryRolledBack =
      response.status == StatusRolledBack and
        (response.outcome != OutcomePessimisticRolledBack or
          not(response.request.isPessimistic))
    val primaryCommitTS = if (response.status == StatusCommitted)
      timestampMax(caller.recoveryPrimaryCommitTS, response.commitTS)
    else
      caller.recoveryPrimaryCommitTS
    val commitTS = if (response.status == StatusCommitted)
      timestampMax(caller.recoveryCommitTS, response.commitTS)
    else
      caller.recoveryCommitTS
    val commitMismatch =
      response.status == StatusCommitted and
        timestampGT(caller.recoveryCommitTS, zeroTS) and
        caller.recoveryCommitTS != response.commitTS
    val inconsistent = caller.recoveryInconsistent or commitMismatch or
      (primaryRolledBack and
        timestampGT(caller.recoveryCommitTS, zeroTS)) or
      (response.status == StatusCommitted and caller.recoverySawRollback)
    val needsForceSync =
      not(primaryMismatch) and
        caller.recoveryAsyncCommitAllowed and
        response.status == StatusLocked and
        not(response.lockUseAsyncCommit) and
        not(response.request.forceSyncCommit)
    val pendingRead =
      state.operationRetriesPending.contains(callerTxn) and
        state.operationRetryRequests.get(callerTxn).kind == SnapshotReadRpc
    val pendingPessimisticLock =
      state.operationRetriesPending.contains(callerTxn) and
        state.operationRetryRequests.get(callerTxn).kind ==
          PessimisticLockRpc
    val asyncClientExpired =
      response.status == StatusLocked and
        response.lockUseAsyncCommit and
        response.ttl > 0 and
        response.request.startTS.physical + response.ttl <=
          response.request.currentTS.physical
    val terminalWaitFailure =
      pendingPessimisticLock and
        response.status == StatusLocked and
        not(asyncClientExpired) and
        (caller.lockingTimedOut or
          state.operationRetryRequests.get(callerTxn).waitTimeout == 0)
    val readLockBypassed =
      pendingRead and not(needsForceSync) and
        response.status == StatusLocked and
        timestampGT(response.minCommitTS, caller.startTS)
    val observed = lockObserved
      .with("phase", if (readLockBypassed) ActiveClient else ResolvingClient)
      .with(
        "recoveryPrimaryRolledBack",
        caller.recoveryPrimaryRolledBack or primaryRolledBack
      )
      .with("recoveryPrimaryCommitTS", primaryCommitTS)
      .with("recoveryPrimaryChecked", not(primaryMismatch))
      .with(
        "recoveryPessimisticRollback",
        caller.recoveryPessimisticRollback or
          (response.outcome == OutcomePessimisticRolledBack and
            response.request.isPessimistic)
      )
      .with(
        "recoveryAsyncCommitAllowed",
        lockObserved.recoveryAsyncCommitAllowed or
          (primaryMismatch and response.lockUseAsyncCommit) or
          response.status == StatusUncertain or asyncClientExpired
      )
      .with(
        "recoveryForceSyncCommit",
        (caller.recoveryForceSyncCommit and
          not(response.request.forceSyncCommit)) or
          needsForceSync
      )
      .with("recoveryMinCommitTS", minCommitTS)
      .with("recoveryCommitTS", commitTS)
      .with("recoveryInconsistent", inconsistent)
      .with(
        "resolvedLocks",
        if (readLockBypassed)
          caller.resolvedLocks.union(Set(targetTxn))
        else
          caller.resolvedLocks
      )
    val observedState =
      state.with("clients", state.clients.set(callerTxn, observed))
    val progressedState = if (terminalWaitFailure)
      beginPessimisticStatementRollback(observedState, callerTxn)
    else
      observedState
    val observedDecision =
      observedRecoveryDecision(config, progressedState, callerTxn, targetTxn)
    val decisions = if (
      state.decisions.get(targetTxn) == UndecidedDecision and
        observedDecision != UndecidedDecision
    )
      state.decisions.set(targetTxn, observedDecision)
    else
      state.decisions
    progressedState.with("decisions", decisions)
  }

  pure def handleSecondaryStatusResponse(
    config: Config,
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState = {
    val target = response.request.txn
    val previous = state.clients.get(response.request.callerTxn)
    val caller = if (previous.recoveryTargetTxn == target)
      previous
    else
      clearRecoveryTracking(previous).with("recoveryTargetTxn", target)
    val checked = caller.recoveryCheckedRegions.union(Set(response.request.region))
    val minCommitTS = if (response.status == StatusLocked)
      timestampMax(caller.recoveryMinCommitTS, response.minCommitTS)
    else
      caller.recoveryMinCommitTS
    val commitTS = if (response.status == StatusCommitted)
      timestampMax(caller.recoveryCommitTS, response.commitTS)
    else
      caller.recoveryCommitTS
    val sawRollback =
      caller.recoverySawRollback or response.status == StatusRolledBack
    val commitMismatch =
      response.status == StatusCommitted and
        timestampGT(caller.recoveryCommitTS, zeroTS) and
        caller.recoveryCommitTS != response.commitTS
    val inconsistent = caller.recoveryInconsistent or commitMismatch or
      (response.status == StatusCommitted and
        (caller.recoveryPrimaryRolledBack or
          caller.recoverySawRollback)) or
      (response.status == StatusRolledBack and
        (timestampGT(caller.recoveryPrimaryCommitTS, zeroTS) or
          timestampGT(caller.recoveryCommitTS, zeroTS)))
    val observed = caller
      .with("recoveryCheckedRegions", checked)
      .with(
        "recoveryForceSyncCommit",
        caller.recoveryForceSyncCommit or
          response.outcome == OutcomeNonAsyncCommitLock
      )
      .with(
        "recoveryAsyncCommitAllowed",
        caller.recoveryAsyncCommitAllowed and
          response.outcome != OutcomeNonAsyncCommitLock
      )
      .with("recoveryMinCommitTS", minCommitTS)
      .with("recoveryCommitTS", commitTS)
      .with("recoverySawRollback", sawRollback)
      .with("recoveryInconsistent", inconsistent)
    val callerTxn = response.request.callerTxn
    val observedState = state.with(
      "clients",
      state.clients.set(callerTxn, observed)
    )
    val evidenceDecision = if (response.status == StatusCommitted)
      CommittedDecision(response.commitTS)
    else if (response.status == StatusRolledBack)
      RolledBackDecision
    else
      UndecidedDecision
    val decisions = if (
      state.decisions.get(target) == UndecidedDecision and
        evidenceDecision != UndecidedDecision
    )
      state.decisions.set(target, evidenceDecision)
    else
      state.decisions
    observedState.with("decisions", decisions)
  }

  pure def handleResolveResponse(
    config: Config,
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState = {
    val caller = response.request.callerTxn
    val target = response.request.txn
    val previous = state.clients.get(caller)
    val knownKeys = previous.recoverySecondaries
      .union(Set(previous.recoveryPrimary, previous.recoveryLockedKey))
    val resolutionKeys =
      if (response.request.isLite or response.request.isPessimistic)
        knownKeys
      else
        recoveryScanKeys(config, previous)
    val expectedRegions = if (response.request.isLite)
      Set(response.request.region)
    else
      regionsForKeys(config, resolutionKeys)
    val checked = previous.recoveryResolvedRegions
      .union(Set(response.request.region))
    val targetResolved =
      response.outcome == OutcomeOk and expectedRegions.subseteq(checked)
    val targetClient = state.clients.get(target)
    val settledBypassSafe = match state.decisions.get(target) {
      | RolledBackDecision =>
          hasRollback(
            state.engine,
            targetClient.primary,
            targetClient.startTS
          )
      | CommittedDecision(commitTS) =>
          timestampGT(commitTS, previous.startTS) and
            committedWriteFor(
              state.engine,
              targetClient.primary,
              targetClient.startTS
            ).exists(write => write.commitTS == commitTS)
      | UndecidedDecision => false
    }
    val cacheResolved =
      targetResolved and (
        (not(response.request.isLite) and
          not(response.request.isPessimistic)) or
        settledBypassSafe
      )
    val resolving = previous
      .with("recoveryResolvedRegions", checked)
      .with("phase", if (targetResolved) ActiveClient else ResolvingClient)
      .with("resolvedLocks", if (cacheResolved)
        previous.resolvedLocks.union(Set(target))
      else
        previous.resolvedLocks)
    val client = if (targetResolved)
      clearRecoveryTracking(resolving)
    else
      resolving
    state.with("clients", state.clients.set(caller, client))
  }

  pure def handleHeartbeatResponse(
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState = {
    val txn = response.request.callerTxn
    val previous = state.clients.get(txn)
    val counted = previous.with(
      "heartbeatCount",
      previous.heartbeatCount + 1
    )
    val decisionCommitted =
      previous.commitReturned or
        previous.phase == CommittedClient or
        previous.phase == CommittingSecondariesClient
    val failedHeartbeat = counted.with(
      "heartbeatFailures",
      previous.heartbeatFailures + 1
    )
    val client = if (response.outcome == OutcomeOk)
      counted
        .with("ttl", response.ttl)
        .with("heartbeatFailures", 0)
    else if (previous.pipelined and not(decisionCommitted))
      failedHeartbeat
        .with("phase", CleaningClient)
        .with("mustRollback", true)
        .with("completedRegions", Set())
        .with("cleaned", Set())
    else
      failedHeartbeat
    state.with("clients", state.clients.set(txn, client))
  }

  pure def applyResponseByKind(
    config: Config,
    state: ProtocolState,
    response: RpcResponse
  ): ProtocolState =
    if (response.request.kind == PrewriteRpc)
      handlePrewriteResponse(config, state, response)
    else if (response.request.kind == FlushRpc)
      handleFlushResponse(state, response)
    else if (response.request.kind == CommitRpc)
      handleCommitResponse(config, state, response)
    else if (response.request.kind == CleanupRpc or
      response.request.kind == PessimisticRollbackRpc)
      handleCleanupResponse(state, response)
    else if (response.request.kind == SnapshotReadRpc)
      handleReadResponse(state, response)
    else if (response.request.kind == PessimisticLockRpc)
      handlePessimisticLockResponse(state, response)
    else if (response.request.kind == CheckTxnStatusRpc)
      handleStatusResponse(config, state, response)
    else if (response.request.kind == CheckSecondaryLocksRpc)
      handleSecondaryStatusResponse(config, state, response)
    else if (response.request.kind == ResolveLockRpc or
      response.request.kind == ResolveLockLiteRpc or
      response.request.kind == ResolvePessimisticRpc)
      handleResolveResponse(config, state, response)
    else if (response.request.kind == HeartbeatRpc)
      handleHeartbeatResponse(state, response)
    else
      state

  pure def handleResponse(
    config: Config,
    state: ProtocolState,
    envelope: Envelope
  ): ProtocolState = {
    val accepted = markAttemptAccepted(state, envelope)
    val handled = applyResponseByKind(config, accepted, envelope.response)
    record(
      handled,
      rpcEnvelopeEvent(
        RpcHandleEvent,
        envelope,
        envelope.response.outcome
      )
    )
  }

  pure def requestCanRetry(
    config: Config,
    state: ProtocolState,
    attemptId: int
  ): bool = {
    val request = state.attemptRequests.get(attemptId)
    val client = state.clients.get(request.callerTxn)
    client.pendingAttempts.contains(attemptId) and
      state.attemptRetryCounts.get(attemptId) < config.maxRetries and
      not(client.crashed)
  }

  pure def retireAttempt(
    state: ProtocolState,
    attemptId: int
  ): ProtocolState = {
    val request = state.attemptRequests.get(attemptId)
    val txn = request.callerTxn
    val client = state.clients.get(txn)
      .with("pendingAttempts", state.clients.get(txn).pendingAttempts.exclude(Set(attemptId)))
      .with("retries", state.clients.get(txn).retries + 1)
      .with("undetermined", state.clients.get(txn).undetermined or
        (request.kind == CommitRpc and request.keys.contains(request.primary)) or
        (request.kind == PrewriteRpc and (request.tryOnePc or request.useAsyncCommit)))
    state
      .with("acceptedAttempts", state.acceptedAttempts.union(Set(attemptId)))
      .with("clients", state.clients.set(txn, client))
  }

  pure def retryAttempt(
    config: Config,
    state: ProtocolState,
    oldAttemptId: int,
    newAttemptId: int,
    messageId: int
  ): ProtocolState = {
    val request = state.attemptRequests.get(oldAttemptId)
    val retired = retireAttempt(state, oldAttemptId)
    val retried =
      enqueueRequest(config, retired, messageId, newAttemptId, request)
    retried.with(
      "attemptRetryCounts",
      retried.attemptRetryCounts.set(
        newAttemptId,
        state.attemptRetryCounts.get(oldAttemptId) + 1
      )
    )
  }

  pure def abandonAttempt(
    config: Config,
    state: ProtocolState,
    attemptId: int
  ): ProtocolState = {
    val request = state.attemptRequests.get(attemptId)
    val txn = request.callerTxn
    val retired = retireAttempt(state, attemptId)
    val client = retired.clients.get(txn)
    if (request.kind == SnapshotReadRpc) {
      clearOperationRetry(
        retired.with(
          "clients",
          retired.clients.set(txn, client.with("phase", ActiveClient))
        ),
        txn
      )
    } else if (request.kind == PessimisticLockRpc) {
      val noWait = retired
        .with("waits", retired.waits.filter(wait => wait.waiter != txn))
        .with("engine", removeWaiterEverywhere(retired.engine, txn))
      val failed = client
        .with("phase", RollingBackPessimisticClient)
        .with("completedRegions", Set())
        .with("cleaned", Set())
      clearOperationRetry(
        noWait.with("clients", noWait.clients.set(txn, failed)),
        txn
      )
    } else if (request.kind == HeartbeatRpc) {
      val decisionCommitted = match retired.decisions.get(txn) {
      | CommittedDecision(_) => true
      | RolledBackDecision => false
      | UndecidedDecision => false
      }
      val failed = client.with(
        "heartbeatFailures",
        client.heartbeatFailures + 1
      )
      val updated =
        if (client.pipelined and not(decisionCommitted) and
          failed.heartbeatFailures >= config.maxHeartbeatFailures)
          failed
            .with("phase", CleaningClient)
            .with("mustRollback", true)
            .with("completedRegions", Set())
            .with("cleaned", Set())
        else
          failed
      retired.with("clients", retired.clients.set(txn, updated))
    } else if (request.kind == PrewriteRpc and
      not(request.tryOnePc or request.useAsyncCommit) or
      request.kind == FlushRpc) {
      val cleaning = client
        .with("phase", CleaningClient)
        .with("mustRollback", true)
      retired.with("clients", retired.clients.set(txn, cleaning))
    } else if (request.kind == PrewriteRpc or
      (request.kind == CommitRpc and request.keys.contains(request.primary))) {
      retired.with(
        "clients",
        retired.clients.set(txn, client.with("undetermined", true))
      )
    } else {
      retired
    }
  }

  pure def crashCoordinator(state: ProtocolState, txn: int): ProtocolState = {
    val client = state.clients.get(txn).with("crashed", true)
    val crashed = state
      .with("clients", state.clients.set(txn, client))
      .with("waits", state.waits.filter(wait => wait.waiter != txn))
      .with("engine", removeWaiterEverywhere(state.engine, txn))
    record(
      crashed,
      historyEvent(
        CrashEvent,
        txn,
        client.primary,
        MissingValue,
        client.startTS,
        client.commitTS,
        CommitRpc,
        OutcomeRejected
      )
    )
  }

  pure def deadlockExists(state: ProtocolState, wait: WaitRecord): bool = {
    val reachable = state.clients.keys().fold(
      Set(wait.holder),
      (reached, _) =>
        state.waits.fold(reached, (expanded, edge) =>
          if (reached.contains(edge.waiter))
            expanded.union(Set(edge.holder))
          else
            expanded)
    )
    reachable.contains(wait.waiter)
  }

  pure def removeWaiterFromKey(
    engineState: Engine,
    key: int,
    txn: int
  ): Engine = {
    val keyLocks = engineState.locks.get(key)
    val updated = keyLocks.with(
      "waitQueue",
      keyLocks.waitQueue.select(waiter => waiter != txn)
    )
    engineState.with("locks", engineState.locks.set(key, updated))
  }

  pure def removeWaiterEverywhere(engineState: Engine, txn: int): Engine =
    engineState.locks.keys().fold(engineState, (updated, key) =>
      removeWaiterFromKey(updated, key, txn))

  pure def waitHandlingEnabled(
    state: ProtocolState,
    wait: WaitRecord
  ): bool =
    state.clients.get(wait.waiter).phase == LockingClient and
      state.clients.get(wait.waiter).pendingAttempts.size() == 0 and
      state.operationRetriesPending.contains(wait.waiter)

  pure def abortDeadlockedWaiter(
    state: ProtocolState,
    wait: WaitRecord
  ): ProtocolState = {
    val client = state.clients.get(wait.waiter)
      .with("phase", if (state.clients.get(wait.waiter).lockingKeys.size() > 0)
        RollingBackPessimisticClient
      else
        CleaningClient)
      .with(
        "mustRollback",
        state.clients.get(wait.waiter).lockingKeys.size() == 0
      )
    val aborted = clearOperationRetry(
      state
        .with("clients", state.clients.set(wait.waiter, client))
        .with("waits", state.waits.filter(record => record.waiter != wait.waiter))
        .with("engine", removeWaiterEverywhere(state.engine, wait.waiter)),
      wait.waiter
    )
    record(
      aborted,
      historyEvent(
        LockEvent,
        wait.waiter,
        wait.key,
        MissingValue,
        client.startTS,
        zeroTS,
        PessimisticLockRpc,
        OutcomeDeadlock
      )
    )
  }

  pure def timeoutWaiter(
    state: ProtocolState,
    wait: WaitRecord
  ): ProtocolState = {
    val previous = state.clients.get(wait.waiter)
    val client = clearRecoveryTracking(previous)
      .with("phase", ResolvingClient)
      .with("recoveryTargetTxn", wait.holder)
      .with("recoveryLockedKey", wait.key)
      .with("lockingTimedOut", true)
    val timedOut = state
      .with("clients", state.clients.set(wait.waiter, client))
      .with(
        "waits",
        state.waits.filter(record => record.waiter != wait.waiter)
      )
      .with("engine", removeWaiterEverywhere(state.engine, wait.waiter))
    record(
      timedOut,
      historyEvent(
        LockEvent,
        wait.waiter,
        wait.key,
        MissingValue,
        previous.startTS,
        zeroTS,
        PessimisticLockRpc,
        OutcomeTimeout
      )
    )
  }

  pure def waiterCanWake(state: ProtocolState, wait: WaitRecord): bool = {
    val noActiveBlockers = state.waits
      .filter(record =>
        record.waiter == wait.waiter and record.key == wait.key)
      .forall(record =>
        not(hasActiveLock(state.engine, record.key, record.holder)))
    val queue = state.engine.locks.get(wait.key).waitQueue
    noActiveBlockers and
      (not(wait.fair) or (queue.length() > 0 and queue[0] == wait.waiter))
  }

  pure def wakeWaiter(state: ProtocolState, wait: WaitRecord): ProtocolState = {
    val client = state.clients.get(wait.waiter).with("phase", ActiveClient)
    state
      .with("clients", state.clients.set(wait.waiter, client))
      .with(
        "waits",
        state.waits.filter(record => record.waiter != wait.waiter)
      )
      .with("engine", removeWaiterEverywhere(state.engine, wait.waiter))
  }

  pure def checkTxnStatusRequestFor(
    config: Config,
    state: ProtocolState,
    callerTxn: int,
    targetTxn: int,
    lockedKey: int
  ): RpcRequest = {
    val caller = state.clients.get(callerTxn)
    val primary = caller.recoveryPrimary
    val startTS = caller.recoveryStartTS
    val currentTS = if (caller.recoveryForceSyncCommit)
      maxTimestamp(config)
    else {
      physical: state.physicalTime,
      logical: config.maxLogicalTime
    }
    emptyRequest(config)
      .with("kind", CheckTxnStatusRpc)
      .with("txn", targetTxn)
      .with("callerTxn", callerTxn)
      .with("region", config.keyRegions.get(primary))
      .with("keys", Set(primary))
      .with("primary", primary)
      .with("startTS", startTS)
      .with("currentTS", currentTS)
      .with("callerStartTS", caller.startTS)
      .with(
        "isPessimistic",
        caller.recoveryLockKind == PessimisticLockKind
      )
      .with("forceSyncCommit", caller.recoveryForceSyncCommit)
      .with("rollbackIfNotExist", true)
      .with("verifyIsPrimary", true)
  }

  pure def checkSecondaryLocksRequestFor(
    config: Config,
    state: ProtocolState,
    callerTxn: int,
    targetTxn: int,
    region: int
  ): RpcRequest = {
    val caller = state.clients.get(callerTxn)
    emptyRequest(config)
      .with("kind", CheckSecondaryLocksRpc)
      .with("txn", targetTxn)
      .with("callerTxn", callerTxn)
      .with("region", region)
      .with("keys", keysForRegion(
        config,
        recoveryScanKeys(config, caller)
          .exclude(Set(caller.recoveryPrimary)),
        region
      ))
      .with("primary", caller.recoveryPrimary)
      .with("startTS", caller.recoveryStartTS)
      .with("callerStartTS", caller.startTS)
  }

  pure def resolveLockRequestFor(
    config: Config,
    state: ProtocolState,
    callerTxn: int,
    targetTxn: int,
    region: int,
    lite: bool,
    pessimistic: bool
  ): RpcRequest = {
    val caller = state.clients.get(callerTxn)
    val knownKeys = caller.recoverySecondaries
      .union(Set(caller.recoveryPrimary, caller.recoveryLockedKey))
    val recoveryKeys =
      if (lite or pessimistic)
        knownKeys
      else
        recoveryScanKeys(config, caller)
    val targetKeys = keysForRegion(config, recoveryKeys, region)
    val lockForUpdateTS = caller.recoveryForUpdateTS
    val decision =
      observedRecoveryDecision(config, state, callerTxn, targetTxn)
    val commitTS = match decision {
    | CommittedDecision(ts) => ts
    | RolledBackDecision => zeroTS
    | UndecidedDecision => zeroTS
    }
    emptyRequest(config)
      .with("kind", if (pessimistic)
        ResolvePessimisticRpc
      else if (lite)
        ResolveLockLiteRpc
      else
        ResolveLockRpc)
      .with("txn", targetTxn)
      .with("callerTxn", callerTxn)
      .with("region", region)
      .with("keys", targetKeys)
      .with("primary", caller.recoveryPrimary)
      .with("startTS", caller.recoveryStartTS)
      .with("commitTS", commitTS)
      .with("callerStartTS", caller.startTS)
      .with("useAsyncCommit", caller.recoveryAsyncCommitAllowed)
      .with("isLite", lite)
      .with("isPessimistic", pessimistic)
      .with("forUpdateTS", lockForUpdateTS)
  }
}
