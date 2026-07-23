module properties {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import engine.* from "./engine"
  import network.* from "./network"
  import safety.* from "./safety"
  import coordinator.localMutationApplies from "./coordinator"
  import coordinator.localMutationValue from "./coordinator"
  import mvcc.mutationWritesRecord from "./mvcc"
  import mvcc.mutationWriteKind from "./mvcc"



  pure def committedVersionReads(
    config: Config,
    state: ProtocolState
  ): bool =
    config.txns.forall(txn => {
      val client = state.clients.get(txn)
      val invocationCount = state.history.select(historyEntry =>
        historyEntry.txn == txn and
          historyEntry.kind == ReadInvokeEvent).length()
      val returnCount = state.history.select(historyEntry =>
        historyEntry.txn == txn and
          historyEntry.kind == ReadReturnEvent).length()
      if (returnCount == 0 or returnCount != invocationCount)
        true
      else
        client.readTargetKeys.forall(key => {
          val mutation = client.mutations.get(key)
          val expectedValue = if (localMutationApplies(mutation))
            localMutationValue(mutation)
          else
            visibleValue(state.engine, key, client.startTS)
          config.keys.contains(key) and
            client.lastReadValues.get(key) == expectedValue
        }) and
          client.lastRead == client.lastReadValues.get(client.lastReadKey) and
          if (client.readTargetKeys.contains(client.lastReadKey) and
            not(localMutationApplies(
              client.mutations.get(client.lastReadKey)
            )))
            newestVisibleCommitTS(
              state.engine,
              client.lastReadKey,
              client.startTS
            ) == client.lastReadCommitTS
          else
            true
    })

  pure def pessimisticLockCompatibility(
    config: Config,
    state: ProtocolState
  ): bool =
    config.keys.forall(key => {
      val keyLocks = state.engine.locks.get(key)
      if (keyLocks.holders.size() <= 1)
        true
      else
        keyLocks.holders.forall(txn =>
          keyLocks.records.get(txn).active and
            keyLocks.records.get(txn).kind == PessimisticLockKind and
            keyLocks.records.get(txn).mode == SharedLockMode)
    })

  pure def attemptDeduplication(
    config: Config,
    state: ProtocolState
  ): bool =
    state.acceptedAttempts.subseteq(state.usedAttempts) and
      config.txns.forall(txn =>
        state.clients.get(txn).pendingAttempts.subseteq(state.usedAttempts) and
          state.clients.get(txn).pendingAttempts
            .intersect(state.acceptedAttempts).size() == 0) and
      allEnvelopes(state).forall(envelope =>
        state.usedAttempts.contains(envelope.attemptId) and
          envelope.request == state.attemptRequests.get(envelope.attemptId)) and
      state.usedAttempts.forall(attemptId => {
        val request = state.attemptRequests.get(attemptId)
        config.txns.contains(request.txn) and
          config.txns.contains(request.callerTxn) and
          config.regions.contains(request.region)
      })


  pure def resolvedLockBypassSafe(
    config: Config,
    state: ProtocolState,
    resolver: int,
    target: int
  ): bool = {
    val resolverClient = state.clients.get(resolver)
    val targetClient = state.clients.get(target)
    val fullyResolved = config.keys.forall(key =>
      not(hasActiveLock(state.engine, key, target)))
    match state.decisions.get(target) {
      | RolledBackDecision =>
          fullyResolved or
            hasRollback(
              state.engine,
              targetClient.primary,
              targetClient.startTS
            )
      | CommittedDecision(commitTS) =>
          fullyResolved or (
            timestampGT(commitTS, resolverClient.startTS) and
              committedWriteFor(
                state.engine,
                targetClient.primary,
                targetClient.startTS
              ).exists(write => write.commitTS == commitTS)
          )
      | UndecidedDecision =>
          hasActiveLock(
            state.engine,
            targetClient.primary,
            target
          ) and
            timestampGT(
              holderRecord(
                state.engine,
                targetClient.primary,
                target
              ).minCommitTS,
              resolverClient.startTS
            )
    }
  }

  pure def primaryRecoveryConsistency(
    config: Config,
    state: ProtocolState
  ): bool =
    state.resolutions.forall(resolution =>
      (if (resolution.kind == PessimisticResolution)
        resolution.decision == UndecidedDecision
      else
        resolution.decision != UndecidedDecision and
          state.decisions.get(resolution.targetTxn) ==
            resolution.decision) and
        (not(state.clients.get(resolution.resolver)
          .resolvedLocks.contains(resolution.targetTxn)) or
          not(hasActiveLock(
            state.engine,
            resolution.key,
            resolution.targetTxn
          )))) and
      config.txns.forall(txn => {
        val client = state.clients.get(txn)
        val primaryWrites = state.engine.writes.filter(writeRecord =>
          writeRecord.key == client.primary and
            writeRecord.startTS == client.startTS)
        primaryWrites.forall(writeRecord =>
          if (writeRecord.kind == RollbackWriteKind)
            state.decisions.get(txn) == RolledBackDecision
          else
            state.decisions.get(txn) ==
              CommittedDecision(writeRecord.commitTS))
      }) and
      config.txns.forall(resolver =>
        state.clients.get(resolver).resolvedLocks.forall(target =>
          resolvedLockBypassSafe(config, state, resolver, target)))

  pure def rollbackProtection(
    config: Config,
    state: ProtocolState
  ): bool =
    config.txns.forall(txn => {
      val startTS = state.clients.get(txn).startTS
      val rollbackWrites = rollbackTransactionWrites(state, startTS)
      rollbackWrites.forall(rollbackWrite =>
        not(hasActiveLock(state.engine, rollbackWrite.key, txn)) and
          committedTransactionWrites(state, startTS).forall(writeRecord =>
            writeRecord.key != rollbackWrite.key))
    })

  pure def uniqueCommittedWrites(
    config: Config,
    state: ProtocolState
  ): bool =
    config.txns.forall(txn => {
      val startTS = state.clients.get(txn).startTS
      config.keys.forall(key =>
        committedTransactionWrites(state, startTS)
          .filter(writeRecord => writeRecord.key == key).size() <= 1)
    })

  pure def storageWriteKeysUnique(
    config: Config,
    state: ProtocolState
  ): bool =
    state.engine.writes.forall(write =>
      state.engine.writes.filter(other =>
        other.key == write.key and
          other.commitTS == write.commitTS).size() == 1)

  pure def noRecreatedCommittedLock(
    config: Config,
    state: ProtocolState
  ): bool =
    config.keys.forall(key =>
      state.engine.locks.get(key).holders.forall(txn => {
        val lock = holderRecord(state.engine, key, txn)
        committedWriteFor(state.engine, key, lock.startTS).size() == 0
      }))

  pure def committedWritesMatchIntent(
    config: Config,
    state: ProtocolState
  ): bool =
    state.engine.writes.forall(write => {
      val modeledTransaction = state.history.select(event =>
        event.kind == BeginEvent and
          event.startTS == write.startTS).length() > 0
      val acceptedMutationRequests = state.history.select(event =>
        event.kind == RpcExecuteEvent and
          event.startTS == write.startTS and
          (event.rpcKind == PrewriteRpc or event.rpcKind == FlushRpc) and
          (event.outcome == OutcomeOk or
            event.outcome == OutcomeAsyncPrewritten or
            event.outcome == OutcomeOnePcCommitted))
      write.kind == RollbackWriteKind or
        not(modeledTransaction) or
        acceptedMutationRequests.select(event => {
          val request = state.attemptRequests.get(event.attemptId)
          val mutation = request.mutations.get(write.key)
          request.keys.contains(write.key) and
            mutationWritesRecord(mutation) and
            mutationWriteKind(mutation) == write.kind and
            write.value ==
              if (mutation.operation == DeleteMutationOp or
                mutation.operation == LockMutationOp)
                MissingValue
              else
                mutation.value
        }).length() > 0
    })

  pure def acceptedMutationExecution(event: HistoryEvent): bool =
    event.kind == RpcExecuteEvent and
      (event.rpcKind == PrewriteRpc or event.rpcKind == FlushRpc) and
      (event.outcome == OutcomeOk or
        event.outcome == OutcomeAsyncPrewritten or
        event.outcome == OutcomeOnePcCommitted)

  pure def committedDecisionCoversAcceptedMutations(
    config: Config,
    state: ProtocolState
  ): bool =
    config.txns.forall(txn =>
      match state.decisions.get(txn) {
      | CommittedDecision(_) =>
          config.keys.forall(key => {
            val executions: List[HistoryEvent] = state.history.select(event =>
              acceptedMutationExecution(event) and
                event.txn == txn and
                state.attemptRequests.get(event.attemptId).keys.contains(key))
            val requiresWrite = executions.select(event => {
              val request = state.attemptRequests.get(event.attemptId)
              val superseded = executions.select(other =>
                state.attemptRequests.get(other.attemptId).generation >
                  request.generation).length() > 0
              not(superseded) and
                mutationWritesRecord(request.mutations.get(key))
            }).length() > 0
            not(requiresWrite) or
              committedWriteFor(
                state.engine,
                key,
                state.clients.get(txn).startTS
              ).size() > 0 or
              (hasActiveLock(state.engine, key, txn) and
                holderRecord(state.engine, key, txn).startTS ==
                  state.clients.get(txn).startTS)
          })
      | RolledBackDecision => true
      | UndecidedDecision => true
      })

  pure def rollbackEncodingConsistent(
    config: Config,
    state: ProtocolState
  ): bool =
    state.engine.writes.forall(write =>
      if (write.kind == RollbackWriteKind)
        write.commitTS == write.startTS and
          not(write.hasOverlappedRollback)
      else
        not(write.rollbackProtected)) and
      config.keys.forall(key =>
        state.engine.locks.get(key).holders.forall(txn =>
          holderRecord(state.engine, key, txn).rollbackTS.forall(ts =>
            validTimestamp(config, ts))))

  pure def committedStatusCacheConsistent(
    config: Config,
    state: ProtocolState
  ): bool =
    state.engine.committedStatusCache.forall(entry =>
      validTimestamp(config, entry.startTS) and
        validTimestamp(config, entry.commitTS) and
        timestampGT(entry.commitTS, entry.startTS) and
        state.engine.committedStatusCache.filter(other =>
          other.startTS == entry.startTS).size() == 1 and
        state.engine.writes.exists(write =>
          write.startTS == entry.startTS and
            write.commitTS == entry.commitTS and
            write.kind != RollbackWriteKind))

  pure def lockMetadataConsistent(
    config: Config,
    state: ProtocolState
  ): bool =
    config.keys.forall(key =>
      state.engine.locks.get(key).holders.forall(txn => {
        val lock = holderRecord(state.engine, key, txn)
        config.keys.contains(lock.primary) and
          validTimestamp(config, lock.startTS) and
          lock.txnSize >= 0 and
          lock.secondaries.subseteq(config.keys) and
          not(lock.secondaries.contains(lock.primary)) and
          (lock.useAsyncCommit or lock.secondaries.size() == 0) and
          (lock.kind != PessimisticLockKind or
            (not(lock.useAsyncCommit) and lock.secondaries.size() == 0))
      }))

  pure def uniqueTransactionStartTimestamps(
    config: Config,
    state: ProtocolState
  ): bool = {
    val begins: List[HistoryEvent] = state.history.select(event =>
      event.kind == BeginEvent)
    val historyUnique = begins.indices().forall(left =>
      begins.indices().forall(right =>
        left == right or begins[left].startTS != begins[right].startTS))
    val activeClientsUnique = config.txns.forall(txn =>
      config.txns.forall(other =>
        txn == other or
          state.clients.get(txn).phase == IdleClient or
          state.clients.get(other).phase == IdleClient or
          state.clients.get(txn).startTS != state.clients.get(other).startTS))
    historyUnique and activeClientsUnique
  }

  pure def initialSafety(config: Config, state: ProtocolState): bool =
    atomicFinalDecision(config, state) and
      committedVersionReads(config, state) and
      pessimisticLockCompatibility(config, state) and
      attemptDeduplication(config, state) and
      commitTimestampsOrdered(config, state) and
      primaryRecoveryConsistency(config, state) and
      rollbackProtection(config, state) and
      uniqueCommittedWrites(config, state) and
      uniqueTransactionStartTimestamps(config, state) and
      storageWriteKeysUnique(config, state) and
      noRecreatedCommittedLock(config, state) and
      committedWritesMatchIntent(config, state) and
      committedDecisionCoversAcceptedMutations(config, state) and
      rollbackEncodingConsistent(config, state) and
      committedStatusCacheConsistent(config, state) and
      lockMetadataConsistent(config, state)
}
