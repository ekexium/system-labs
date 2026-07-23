module mvcc {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import constructors.* from "./constructors"
  import engine.* from "./engine"

  pure def responseWith(
    config: Config,
    request: RpcRequest,
    outcome: RpcOutcome
  ): RpcResponse =
    emptyResponse(config)
      .with("request", request)
      .with("outcome", outcome)

  pure def unchangedResult(
    config: Config,
    state: ProtocolState,
    request: RpcRequest,
    outcome: RpcOutcome
  ): ServerResult = {
    engine: state.engine,
    lastTS: state.lastTS,
    decisions: state.decisions,
    waits: state.waits,
    response: responseWith(config, request, outcome),
    resolutions: state.resolutions
  }

  pure def resultWith(
    state: ProtocolState,
    engineState: Engine,
    decisions: int -> Decision,
    response: RpcResponse,
    resolutions: Set[ResolutionRecord]
  ): ServerResult = {
    engine: engineState,
    lastTS: state.lastTS,
    decisions: decisions,
    waits: state.waits,
    response: response,
    resolutions: resolutions
  }

  pure def mutationWritesRecord(mutation: MutationSpec): bool =
    mutation.operation != NoMutationOp and
      mutation.operation != CheckNotExistsMutationOp

  pure def mutationWriteKind(mutation: MutationSpec): WriteKind =
    if (mutation.operation == PutMutationOp or mutation.operation == InsertMutationOp)
      PutWriteKind
    else if (mutation.operation == DeleteMutationOp)
      DeleteWriteKind
    else
      LockWriteKind

  pure def writeFromMutation(
    key: int,
    startTS: Timestamp,
    commitTS: Timestamp,
    mutation: MutationSpec
  ): WriteRecord = {
    key: key,
    startTS: startTS,
    commitTS: commitTS,
    kind: mutationWriteKind(mutation),
    value: if (mutation.operation == DeleteMutationOp or mutation.operation == LockMutationOp)
      MissingValue
    else
      mutation.value,
    rollbackProtected: false,
    hasOverlappedRollback: false
  }

  pure def rollbackWrite(
    key: int,
    startTS: Timestamp,
    protected: bool
  ): WriteRecord = {
    key: key,
    startTS: startTS,
    commitTS: startTS,
    kind: RollbackWriteKind,
    value: MissingValue,
    rollbackProtected: protected,
    hasOverlappedRollback: false
  }

  pure def mutationReadTS(request: RpcRequest): Timestamp =
    if (request.isPessimistic) request.forUpdateTS else request.startTS

  pure def mutationValuePresent(
    engineState: Engine,
    request: RpcRequest,
    key: int
  ): bool = {
    val prior = holderRecord(engineState, key, request.txn)
    if (request.kind == FlushRpc and
      prior.active and
      prior.kind == PrewriteLockKind and
      prior.generation > 0 and
      prior.generation < request.generation)
      prior.mutation.operation == PutMutationOp or
        prior.mutation.operation == InsertMutationOp
    else
      valueExists(engineState, key, mutationReadTS(request))
  }

  pure def mutationConstraintFails(
    engineState: Engine,
    request: RpcRequest,
    key: int
  ): bool = {
    val mutation = request.mutations.get(key)
    val valuePresent = mutationValuePresent(engineState, request, key)
    (mutation.operation == InsertMutationOp and valuePresent) or
      (mutation.operation == CheckNotExistsMutationOp and valuePresent)
  }

  pure def mutationAssertionFails(
    engineState: Engine,
    request: RpcRequest,
    key: int
  ): bool = {
    val prior = holderRecord(engineState, key, request.txn)
    val alreadyChecked =
      request.kind == FlushRpc and
        prior.active and
        prior.kind == PrewriteLockKind and
        prior.generation > 0 and
        prior.generation < request.generation
    val mutation = request.mutations.get(key)
    val valuePresent = valueExists(engineState, key, mutationReadTS(request))
    not(alreadyChecked) and (
      (mutation.assertion == AssertExists and not(valuePresent)) or
        (mutation.assertion == AssertNotExists and valuePresent)
    )
  }

  pure def requestedKeyLockMode(
    request: RpcRequest,
    key: int
  ): LockMode =
    if (request.kind == PrewriteRpc or request.kind == FlushRpc) {
      if (request.mutations.get(key).shared)
        SharedLockMode
      else
        ExclusiveLockMode
    } else {
      request.lockMode
    }

  pure def prewriteLockConflict(engineState: Engine, request: RpcRequest): bool =
    request.keys.exists(key =>
      incompatibleHolder(
        engineState,
        key,
        request.txn,
        requestedKeyLockMode(request, key)
      ))

  pure def lockConflictMatches(
    engineState: Engine,
    request: RpcRequest,
    key: int,
    candidate: int
  ): bool =
    candidate != request.txn and
      hasActiveLock(engineState, key, candidate) and {
        val lock = holderRecord(engineState, key, candidate)
        requestedKeyLockMode(request, key) == ExclusiveLockMode or
          lock.mode == ExclusiveLockMode
      }

  pure def conflictingTxn(
    config: Config,
    engineState: Engine,
    request: RpcRequest
  ): int =
    config.txns.fold(config.defaultTxn, (selected, candidate) => {
      val candidateConflicts = request.keys.exists(key =>
        lockConflictMatches(engineState, request, key, candidate))
      val selectedConflicts = request.keys.exists(key =>
        lockConflictMatches(engineState, request, key, selected))
      if (candidateConflicts and
        (not(selectedConflicts) or candidate < selected))
        candidate
      else
        selected
    })

  pure def conflictingKey(
    config: Config,
    engineState: Engine,
    request: RpcRequest,
    conflictingTxn: int
  ): int =
    config.keys.fold(config.defaultKey, (selected, candidate) => {
      val candidateConflicts =
        request.keys.contains(candidate) and
          lockConflictMatches(
            engineState,
            request,
            candidate,
            conflictingTxn
          )
      val selectedConflicts =
        request.keys.contains(selected) and
          lockConflictMatches(
            engineState,
            request,
            selected,
            conflictingTxn
          )
      if (candidateConflicts and
        (not(selectedConflicts) or candidate < selected))
        candidate
      else
        selected
    })

  pure def transactionKnownCommitted(
    engineState: Engine,
    startTS: Timestamp
  ): bool =
    engineState.committedStatusCache.exists(entry => entry.startTS == startTS)

  pure def cacheCommittedStatus(
    engineState: Engine,
    startTS: Timestamp,
    commitTS: Timestamp
  ): Engine = {
    val retained = engineState.committedStatusCache.filter(entry =>
      entry.startTS != startTS)
    engineState.with(
      "committedStatusCache",
      retained.union(Set({ startTS: startTS, commitTS: commitTS }))
    )
  }

  pure def prewriteSkipsConstraintCheck(
    engineState: Engine,
    request: RpcRequest,
    mutation: MutationSpec
  ): bool =
    request.isPessimistic and (
      mutation.pessimisticAction == DoPessimisticCheck or
        (mutation.pessimisticAction == SkipPessimisticCheck and
          not(request.isRetryRequest or
            transactionKnownCommitted(engineState, request.startTS)))
    )

  pure def prewritePessimisticLockMissing(
    engineState: Engine,
    request: RpcRequest
  ): bool =
    request.keys.exists(key => {
      val mutation = request.mutations.get(key)
      mutation.pessimisticAction == DoPessimisticCheck and
        (not(hasActiveLock(engineState, key, request.txn)) or
          (holderRecord(engineState, key, request.txn).kind !=
              PessimisticLockKind and
            holderRecord(engineState, key, request.txn).kind !=
              PrewriteLockKind) or
          holderRecord(engineState, key, request.txn).mode !=
            (if (mutation.shared) SharedLockMode else ExclusiveLockMode) or
          (request.expectedForUpdateTS.get(key) != zeroTS and
            holderRecord(engineState, key, request.txn).forUpdateTS !=
              request.expectedForUpdateTS.get(key)))
    })

  pure def prewriteRolledBack(engineState: Engine, request: RpcRequest): bool =
    request.keys.exists(key => hasRollback(engineState, key, request.startTS))

  pure def prewriteWriteConflict(engineState: Engine, request: RpcRequest): bool =
    request.keys.exists(key => {
      val mutation = request.mutations.get(key)
      not(prewriteSkipsConstraintCheck(engineState, request, mutation)) and
        not(hasActiveLock(engineState, key, request.txn)) and
        hasWriteConflict(engineState, key, mutationReadTS(request))
    })

  pure def duplicatePrewriteMinCommitTS(
    engineState: Engine,
    request: RpcRequest
  ): Timestamp = {
    val writingKeys = request.keys.filter(key =>
      mutationWritesRecord(request.mutations.get(key)))
    if (writingKeys.size() > 0 and writingKeys.forall(key =>
      hasActiveLock(engineState, key, request.txn) and
        holderRecord(engineState, key, request.txn).kind == PrewriteLockKind))
      writingKeys.fold(zeroTS, (latest, key) =>
        timestampMax(
          latest,
          holderRecord(engineState, key, request.txn).minCommitTS
        ))
    else
      zeroTS
  }

  pure def requestWritesRecord(request: RpcRequest): bool =
    request.keys.exists(key =>
      mutationWritesRecord(request.mutations.get(key)))

  pure def effectiveMinCommitTS(
    state: ProtocolState,
    request: RpcRequest
  ): Timestamp = {
    val observed = timestampMax(
      state.lastTS,
      timestampMax(request.startTS, request.forUpdateTS)
    )
    val serverBound =
      timestampSuccessorAt(observed, state.physicalTime)
    val calculated = timestampMax(
      request.minCommitTS,
      timestampMax(request.commitTS, serverBound)
    )
    val duplicateMin =
      duplicatePrewriteMinCommitTS(state.engine, request)
    if ((request.useAsyncCommit or request.tryOnePc) and
      not(requestWritesRecord(request)))
      zeroTS
    else if (request.useAsyncCommit or request.tryOnePc)
      if (duplicateMin == zeroTS) calculated else duplicateMin
    else
      request.minCommitTS
  }

  pure def prewriteCommittedTS(
    state: ProtocolState,
    request: RpcRequest
  ): Timestamp = {
    val writingKeys = request.keys.filter(key =>
      mutationWritesRecord(request.mutations.get(key)))
    val fromWrites = if (writingKeys.size() > 0 and
      writingKeys.forall(key =>
        committedWriteFor(state.engine, key, request.startTS).size() > 0))
      writingKeys.fold(zeroTS, (latest, key) =>
        timestampMax(
          latest,
          committedTSFor(state.engine, key, request.startTS)
        ))
    else
      zeroTS
    fromWrites
  }

  pure def prewriteOutcome(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): RpcOutcome =
    if (not(validRegionBatch(config, request)))
      OutcomeRejected
    else if (request.tryOnePc and
      timestampGT(prewriteCommittedTS(state, request), zeroTS))
      OutcomeOnePcCommitted
    else if (prewriteRolledBack(state.engine, request))
      OutcomeAlreadyRolledBack
    else if (prewritePessimisticLockMissing(state.engine, request))
      OutcomePessimisticLockNotFound
    else if (prewriteLockConflict(state.engine, request))
      OutcomeLocked
    else if (prewriteWriteConflict(state.engine, request))
      OutcomeWriteConflict
    else if (request.keys.exists(key =>
      mutationAssertionFails(state.engine, request, key)))
      OutcomeAssertionFailed
    else if (request.keys.exists(key =>
      not(prewriteSkipsConstraintCheck(
        state.engine,
        request,
        request.mutations.get(key)
      )) and
        mutationConstraintFails(state.engine, request, key)))
      OutcomeConstraintFailed
    else if ((request.useAsyncCommit or request.tryOnePc) and
      not(requestWritesRecord(request)))
      OutcomeOk
    else if ((request.useAsyncCommit or request.tryOnePc) and
      not(validTimestamp(config, effectiveMinCommitTS(state, request))))
      OutcomeCommitTsTooLarge
    else if ((request.useAsyncCommit or request.tryOnePc) and
      request.maxCommitTS != zeroTS and
      timestampGT(effectiveMinCommitTS(state, request), request.maxCommitTS))
      OutcomeCommitTsTooLarge
    else if (request.tryOnePc and not(config.enableOnePhaseCommit))
      OutcomeRejected
    else if (request.useAsyncCommit and not(config.enableAsyncCommit))
      OutcomeRejected
    else if (request.tryOnePc)
      OutcomeOnePcCommitted
    else if (request.useAsyncCommit)
      OutcomeAsyncPrewritten
    else
      OutcomeOk

  pure def makePrewriteLock(request: RpcRequest, key: int): LockRecord = {
    val mutation = request.mutations.get(key)
    {
      active: true,
      key: key,
      txn: request.txn,
      primary: request.primary,
      startTS: request.startTS,
      ttl: request.ttl,
      kind: PrewriteLockKind,
      mode: requestedKeyLockMode(request, key),
      mutation: mutation,
      forUpdateTS: request.forUpdateTS,
      minCommitTS: request.minCommitTS,
      maxCommitTS: request.maxCommitTS,
      useAsyncCommit: request.useAsyncCommit,
      secondaries: if (request.useAsyncCommit)
        request.mutations.keys().filter(other =>
          other != request.primary and
            mutationWritesRecord(request.mutations.get(other)))
      else
        Set(),
      generation: request.generation,
      txnSize: request.txnSize,
      lockedWithConflict: false,
      rollbackTS: Set()
    }
  }

  pure def applyPrewriteLocks(engineState: Engine, request: RpcRequest): Engine =
    request.keys.fold(engineState, (updated, key) => {
      val mutation = request.mutations.get(key)
      if (mutationWritesRecord(mutation)) {
        val proposed = makePrewriteLock(request, key)
        val lock = if (hasActiveLock(updated, key, request.txn)) {
          val current = holderRecord(updated, key, request.txn)
          if (current.kind == PrewriteLockKind)
            current
          else
            proposed
              .with(
                "forUpdateTS",
                timestampMax(proposed.forUpdateTS, current.forUpdateTS)
              )
              .with("ttl", if (current.ttl > proposed.ttl)
                current.ttl
              else
                proposed.ttl)
              .with(
                "minCommitTS",
                timestampMax(proposed.minCommitTS, current.minCommitTS)
              )
              .with("lockedWithConflict", current.lockedWithConflict)
              .with("rollbackTS", current.rollbackTS)
        } else {
          proposed
        }
        putLock(updated, lock)
      } else {
        updated
      }
    })

  pure def applyFallbackPrewriteLocks(
    engineState: Engine,
    request: RpcRequest
  ): Engine = {
    val fallbackRequest = request
      .with("useAsyncCommit", false)
      .with("tryOnePc", false)
      .with("minCommitTS", zeroTS)
      .with("maxCommitTS", zeroTS)
    val prewritten = applyPrewriteLocks(engineState, fallbackRequest)
    request.keys.fold(prewritten, (updated, key) =>
      if (mutationWritesRecord(request.mutations.get(key)) and
        hasActiveLock(updated, key, request.txn)) {
        val lock = holderRecord(updated, key, request.txn)
          .with("useAsyncCommit", false)
          .with("secondaries", Set())
          .with("minCommitTS", zeroTS)
          .with("maxCommitTS", zeroTS)
        putLock(updated, lock)
      } else {
        updated
      })
  }

  pure def applyOnePhaseCommit(engineState: Engine, request: RpcRequest): Engine = {
    val committed = request.keys.fold(engineState, (current, key) => {
      val mutation = request.mutations.get(key)
      val updated = if (mutationWritesRecord(mutation))
        putWriteRecord(
          current,
          writeFromMutation(
            key,
            request.startTS,
            request.commitTS,
            mutation
          )
        )
      else
        current
      if (hasActiveLock(updated, key, request.txn))
        removeLock(updated, key, request.txn)
      else
        updated
    })
    cacheCommittedStatus(
      committed,
      request.startTS,
      request.commitTS
    )
  }

  pure def responseWithLockInfo(
    response: RpcResponse,
    lock: LockRecord
  ): RpcResponse =
    response
      .with("lockUseAsyncCommit", lock.useAsyncCommit)
      .with("minCommitTS", lock.minCommitTS)
      .with("lockPrimary", lock.primary)
      .with("lockStartTS", lock.startTS)
      .with("lockSecondaries", lock.secondaries)
      .with("lockKind", lock.kind)
      .with("lockForUpdateTS", lock.forUpdateTS)
      .with("lockTxnSize", lock.txnSize)
      .with("lockLockedWithConflict", lock.lockedWithConflict)

  pure def lockedConflictResult(
    config: Config,
    state: ProtocolState,
    request: RpcRequest,
    outcome: RpcOutcome
  ): ServerResult = {
    val lockTxn = conflictingTxn(config, state.engine, request)
    val lockKey = conflictingKey(config, state.engine, request, lockTxn)
    val lock = holderRecord(state.engine, lockKey, lockTxn)
    val response = responseWithLockInfo(
      responseWith(config, request, outcome)
        .with("lockTxn", lockTxn)
        .with("lockKey", lockKey),
      lock
    )
    resultWith(state, state.engine, state.decisions, response, state.resolutions)
  }

  pure def executePrewrite(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult = {
    val outcome = prewriteOutcome(config, state, request)
    val minCommitTS = effectiveMinCommitTS(state, request)
    val effectiveRequest = request.with("minCommitTS", minCommitTS)
    if (outcome == OutcomeOnePcCommitted) {
      val previousCommitTS = prewriteCommittedTS(state, request)
      val commitTS = if (timestampGT(previousCommitTS, zeroTS))
        previousCommitTS
      else
        minCommitTS
      val committedRequest = effectiveRequest.with("commitTS", commitTS)
      val updated = applyOnePhaseCommit(state.engine, committedRequest)
      val decisions =
        state.decisions.set(request.txn, CommittedDecision(commitTS))
      val response = responseWith(config, request, outcome)
        .with("commitTS", commitTS)
        .with("minCommitTS", commitTS)
        .with("status", StatusCommitted)
      resultWith(state, updated, decisions, response, state.resolutions)
        .with("lastTS", timestampMax(state.lastTS, commitTS))
    } else if (outcome == OutcomeCommitTsTooLarge) {
      val updated = applyFallbackPrewriteLocks(state.engine, request)
      val response = responseWith(config, request, OutcomeOk)
        .with("minCommitTS", zeroTS)
        .with("status", StatusLocked)
      resultWith(state, updated, state.decisions, response, state.resolutions)
    } else if (outcome == OutcomeOk or outcome == OutcomeAsyncPrewritten) {
      val updated = applyPrewriteLocks(state.engine, effectiveRequest)
      val response = responseWith(config, request, outcome)
        .with("minCommitTS", minCommitTS)
        .with("status", StatusLocked)
      resultWith(state, updated, state.decisions, response, state.resolutions)
        .with("lastTS", if (outcome == OutcomeAsyncPrewritten)
          timestampMax(state.lastTS, minCommitTS)
        else
          state.lastTS)
    } else if (outcome == OutcomeLocked) {
      lockedConflictResult(config, state, request, outcome)
    } else {
      unchangedResult(config, state, request, outcome)
    }
  }

  pure def supersededPipelinedConstraintFails(
    engineState: Engine,
    request: RpcRequest,
    key: int
  ): bool = {
    val current = holderRecord(engineState, key, request.txn)
    val nextMutation = request.mutations.get(key)
    current.active and
      current.kind == PrewriteLockKind and
      current.generation > 0 and
      current.generation < request.generation and
      (current.mutation.operation == PutMutationOp or
        current.mutation.operation == InsertMutationOp) and
      (nextMutation.operation == InsertMutationOp or
        nextMutation.operation == CheckNotExistsMutationOp)
  }

  pure def flushOutcome(
    config: Config,
    engineState: Engine,
    request: RpcRequest
  ): RpcOutcome =
    if (not(config.enablePipelined) or
      not(validRegionBatch(config, request)) or
      request.generation <= 0)
      OutcomeRejected
    else if (request.keys.exists(key =>
      supersededPipelinedConstraintFails(engineState, request, key)))
      OutcomeConstraintFailed
    else if (prewriteLockConflict(engineState, request))
      OutcomeLocked
    else if (prewriteRolledBack(engineState, request))
      OutcomeAlreadyRolledBack
    else if (prewriteWriteConflict(engineState, request))
      OutcomeWriteConflict
    else if (request.keys.exists(key =>
      mutationAssertionFails(engineState, request, key)))
      OutcomeAssertionFailed
    else if (request.keys.exists(key =>
      mutationConstraintFails(engineState, request, key)))
      OutcomeConstraintFailed
    else
      OutcomeOk

  pure def applyFlushLock(
    engineState: Engine,
    request: RpcRequest,
    key: int
  ): Engine = {
    val mutation = request.mutations.get(key)
    val current = holderRecord(engineState, key, request.txn)
    val supersedesPipelinedWrite =
      current.active and
        current.kind == PrewriteLockKind and
        current.generation > 0
    if (not(mutationWritesRecord(mutation)) and
      not(supersedesPipelinedWrite)) {
      engineState
    } else if (current.generation > request.generation) {
      engineState
    } else if (not(mutationWritesRecord(mutation))) {
      val retained = current
        .with("generation", request.generation)
        .with("ttl", if (current.ttl > request.ttl)
          current.ttl
        else
          request.ttl)
        .with(
          "minCommitTS",
          timestampMax(current.minCommitTS, request.minCommitTS)
        )
      putLock(engineState, retained)
    } else {
      val proposed = makePrewriteLock(request, key)
        .with("ttl", if (current.active and current.ttl > request.ttl)
          current.ttl
        else
          request.ttl)
        .with("minCommitTS", if (current.active)
          timestampMax(current.minCommitTS, request.minCommitTS)
        else
          request.minCommitTS)
      putLock(engineState, proposed)
    }
  }

  pure def applyFlushLocks(engineState: Engine, request: RpcRequest): Engine =
    request.keys.fold(engineState, (updated, key) =>
      applyFlushLock(updated, request, key))

  pure def executeFlush(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult = {
    val outcome = flushOutcome(config, state.engine, request)
    if (outcome == OutcomeOk) {
      val updated = applyFlushLocks(state.engine, request)
      val response = responseWith(config, request, OutcomeOk)
        .with("minCommitTS", request.minCommitTS)
        .with("status", StatusLocked)
      resultWith(state, updated, state.decisions, response, state.resolutions)
    } else if (outcome == OutcomeLocked) {
      lockedConflictResult(config, state, request, outcome)
    } else {
      unchangedResult(config, state, request, outcome)
    }
  }

  pure def committedTSFor(
    engineState: Engine,
    key: int,
    startTS: Timestamp
  ): Timestamp =
    committedWriteFor(engineState, key, startTS)
      .fold(zeroTS, (latest, write) => timestampMax(latest, write.commitTS))

  pure def commitAlreadyCommitted(
    engineState: Engine,
    request: RpcRequest
  ): bool =
    request.keys.forall(key =>
      committedWriteFor(engineState, key, request.startTS).size() > 0)

  pure def existingCommitTS(
    engineState: Engine,
    request: RpcRequest
  ): Timestamp =
    request.keys.fold(zeroTS, (latest, key) =>
      timestampMax(
        latest,
        committedTSFor(engineState, key, request.startTS)
      ))

  pure def commitLockMissing(engineState: Engine, request: RpcRequest): bool =
    request.keys.exists(key =>
      not(hasActiveLock(engineState, key, request.txn)) and
        committedWriteFor(engineState, key, request.startTS).size() == 0)

  pure def commitRolledBack(engineState: Engine, request: RpcRequest): bool =
    request.keys.exists(key => hasRollback(engineState, key, request.startTS))

  pure def commitTsExpired(engineState: Engine, request: RpcRequest): bool =
    request.keys.exists(key =>
      hasActiveLock(engineState, key, request.txn) and
        timestampLT(request.commitTS, holderRecord(engineState, key, request.txn).minCommitTS))

  pure def commitOutcome(
    config: Config,
    engineState: Engine,
    request: RpcRequest
  ): RpcOutcome =
    if (not(validRegionBatch(config, request)))
      OutcomeRejected
    else if (commitAlreadyCommitted(engineState, request))
      OutcomeAlreadyCommitted
    else if (timestampLTE(request.commitTS, request.startTS))
      OutcomeRejected
    else if (commitRolledBack(engineState, request))
      OutcomeAlreadyRolledBack
    else if (commitTsExpired(engineState, request))
      OutcomeCommitTsExpired
    else if (commitLockMissing(engineState, request))
      OutcomeTxnNotFound
    else
      OutcomeOk

  pure def commitOne(
    engineState: Engine,
    key: int,
    txn: int,
    commitTS: Timestamp
  ): Engine =
    if (not(hasActiveLock(engineState, key, txn))) {
      engineState
    } else {
      val lock = holderRecord(engineState, key, txn)
      val unlocked = removeLock(engineState, key, txn)
      if (lock.kind == PessimisticLockKind) {
        unlocked
      } else {
        val write = writeFromMutation(key, lock.startTS, commitTS, lock.mutation)
          .with(
            "hasOverlappedRollback",
            lock.rollbackTS.contains(commitTS)
          )
        cacheCommittedStatus(
          putWriteRecord(unlocked, write),
          lock.startTS,
          commitTS
        )
      }
    }

  pure def applyCommit(engineState: Engine, request: RpcRequest): Engine =
    request.keys.fold(engineState, (updated, key) =>
      commitOne(updated, key, request.txn, request.commitTS))

  pure def commitRequiredMinCommitTS(
    engineState: Engine,
    request: RpcRequest
  ): Timestamp =
    request.keys.fold(zeroTS, (required, key) =>
      if (hasActiveLock(engineState, key, request.txn))
        timestampMax(
          required,
          holderRecord(engineState, key, request.txn).minCommitTS
        )
      else
        required)

  pure def executeCommit(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult = {
    val outcome = commitOutcome(config, state.engine, request)
    if (outcome == OutcomeOk) {
      val updated = applyCommit(state.engine, request)
      val decides = request.keys.contains(request.primary)
      val decisions = if (decides)
        state.decisions.set(
          request.txn,
          CommittedDecision(request.commitTS)
        )
      else
        state.decisions
      val response = responseWith(config, request, outcome)
        .with("commitTS", request.commitTS)
        .with("status", StatusCommitted)
        .with("released", request.keys)
      resultWith(state, updated, decisions, response, state.resolutions)
    } else if (outcome == OutcomeAlreadyCommitted) {
      val commitTS = existingCommitTS(state.engine, request)
      val decisions = state.decisions.set(
        request.txn,
        CommittedDecision(commitTS)
      )
      val response = responseWith(config, request, outcome)
        .with("commitTS", commitTS)
        .with("status", StatusCommitted)
      resultWith(
        state,
        state.engine,
        decisions,
        response,
        state.resolutions
      )
    } else if (outcome == OutcomeAlreadyRolledBack) {
      val response = responseWith(config, request, outcome)
        .with("status", StatusRolledBack)
      resultWith(
        state,
        state.engine,
        state.decisions.set(request.txn, RolledBackDecision),
        response,
        state.resolutions
      )
    } else if (outcome == OutcomeCommitTsExpired) {
      val response = responseWith(config, request, outcome)
        .with(
          "minCommitTS",
          commitRequiredMinCommitTS(state.engine, request)
        )
      resultWith(
        state,
        state.engine,
        state.decisions,
        response,
        state.resolutions
      )
    } else {
      unchangedResult(config, state, request, outcome)
    }
  }

  pure def cleanupCommitted(engineState: Engine, request: RpcRequest): bool =
    request.keys.exists(key =>
      committedWriteFor(engineState, key, request.startTS).size() > 0)

  pure def cleanupCommittedTS(
    engineState: Engine,
    request: RpcRequest
  ): Timestamp =
    request.keys.fold(zeroTS, (latest, key) =>
      timestampMax(latest, committedTSFor(engineState, key, request.startTS)))

  pure def cleanupLockAlive(engineState: Engine, request: RpcRequest): bool =
    request.currentTS != zeroTS and
      request.keys.exists(key =>
        hasActiveLock(engineState, key, request.txn) and
          not(ttlExpired(
            holderRecord(engineState, key, request.txn).startTS,
            holderRecord(engineState, key, request.txn).ttl,
            request.currentTS
          )))

  pure def collapsePreviousRollback(
    engineState: Engine,
    key: int,
    startTS: Timestamp
  ): Engine = {
    val latestCommitTS = engineState.writes.fold(zeroTS, (latest, write) =>
      if (write.key == key and
        timestampLT(write.commitTS, startTS) and
        timestampGT(write.commitTS, latest))
        write.commitTS
      else
        latest)
    val collapsible = engineState.writes.exists(write =>
      write.key == key and
        write.commitTS == latestCommitTS and
        write.kind == RollbackWriteKind and
        not(write.rollbackProtected))
    if (latestCommitTS != zeroTS and collapsible)
      engineState.with(
        "writes",
        engineState.writes.filter(write =>
          write.key != key or write.commitTS != latestCommitTS)
      )
    else
      engineState
  }

  pure def markRollbackOnMismatchingLocks(
    engineState: Engine,
    key: int,
    startTS: Timestamp,
    protected: bool
  ): Engine =
    engineState.locks.get(key).holders.fold(engineState, (updated, holder) => {
      val lock = holderRecord(updated, key, holder)
      if (protected and
        lock.startTS != startTS and
        lock.useAsyncCommit and
        timestampGTE(startTS, lock.minCommitTS))
        putLock(
          updated,
          lock.with("rollbackTS", lock.rollbackTS.union(Set(startTS)))
        )
      else
        updated
    })

  pure def recordRollback(
    engineState: Engine,
    key: int,
    startTS: Timestamp,
    protected: bool
  ): Engine = {
    val overlapping = engineState.writes.filter(write =>
      write.key == key and
        write.commitTS == startTS and
        write.kind != RollbackWriteKind)
    if (hasRollback(engineState, key, startTS))
      engineState
    else if (overlapping.size() > 0) {
      if (protected) {
        val prior = overlapping.fold(
          rollbackWrite(key, startTS, false),
          (_, write) => write
        )
        putWriteRecord(
          engineState,
          prior.with("hasOverlappedRollback", true)
        )
      } else {
        engineState
      }
    } else {
      putWriteRecord(
        engineState,
        rollbackWrite(key, startTS, protected)
      )
    }
  }

  pure def cleanupOne(
    engineState: Engine,
    key: int,
    txn: int,
    startTS: Timestamp,
    protectRollback: bool,
    collapseRollback: bool
  ): Engine = {
    val lockPresent = hasActiveLock(engineState, key, txn)
    val lock = holderRecord(engineState, key, txn)
    val protected = protectRollback or
      (lockPresent and (key == lock.primary or lock.generation > 0))
    val unlocked = if (lockPresent)
      removeLock(engineState, key, txn)
    else
      engineState
    val recorded = recordRollback(unlocked, key, startTS, protected)
    val collapsed = if (collapseRollback)
      collapsePreviousRollback(recorded, key, startTS)
    else
      recorded
    markRollbackOnMismatchingLocks(collapsed, key, startTS, protected)
  }

  pure def applyCleanup(engineState: Engine, request: RpcRequest): Engine =
    request.keys.fold(engineState, (updated, key) =>
      cleanupOne(
        updated,
        key,
        request.txn,
        request.startTS,
        request.protectRollback,
        not(request.protectRollback)
      ))

  pure def executeCleanup(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult =
    if (not(validRegionBatch(config, request))) {
      unchangedResult(config, state, request, OutcomeRejected)
    } else if (cleanupCommitted(state.engine, request)) {
      val commitTS = cleanupCommittedTS(state.engine, request)
      val decisions = state.decisions.set(
        request.txn,
        CommittedDecision(commitTS)
      )
      val response = responseWith(
        config,
        request,
        OutcomeAlreadyCommitted
      )
        .with("status", StatusCommitted)
        .with("commitTS", commitTS)
      resultWith(
        state,
        state.engine,
        decisions,
        response,
        state.resolutions
      )
    } else if (cleanupLockAlive(state.engine, request)) {
      unchangedResult(config, state, request, OutcomeLocked)
    } else {
      val updated = applyCleanup(state.engine, request)
      val decisions = state.decisions.set(
        request.txn,
        RolledBackDecision
      )
      val response = responseWith(config, request, OutcomeTtlExpired)
        .with("status", StatusRolledBack)
        .with("released", request.keys)
      resultWith(
        state,
        updated,
        decisions,
        response,
        state.resolutions
      )
    }

  pure def latestDataCommitTS(
    config: Config,
    engineState: Engine,
    key: int
  ): Timestamp =
    engineState.writes
      .filter(write => write.key == key)
      .fold(zeroTS, (latest, write) =>
        timestampMax(latest, write.commitTS))

  pure def pessimisticWriteConflict(
    config: Config,
    engineState: Engine,
    request: RpcRequest
  ): bool =
    request.keys.exists(key =>
      timestampGT(latestDataCommitTS(config, engineState, key), request.forUpdateTS) and
        not(request.allowLockWithConflict))

  pure def pessimisticConstraintFails(
    engineState: Engine,
    request: RpcRequest
  ): bool =
    request.keys.exists(key =>
      request.mutations.get(key).constraint == ImmediateConstraint and
        mutationConstraintFails(engineState, request, key))

  pure def pessimisticOutcome(
    config: Config,
    engineState: Engine,
    request: RpcRequest
  ): RpcOutcome =
    if (not(config.enablePessimistic) or not(validRegionBatch(config, request)))
      OutcomeRejected
    else if (request.keys.exists(key =>
      hasRollback(engineState, key, request.startTS)))
      OutcomeAlreadyRolledBack
    else if (request.keys.exists(key =>
      hasActiveLock(engineState, key, request.txn) and
        holderRecord(engineState, key, request.txn).kind !=
          PessimisticLockKind))
      OutcomePessimisticLockNotFound
    else if (request.keys.exists(key =>
      incompatibleHolder(engineState, key, request.txn, request.lockMode)))
      if (request.waitTimeout > 0) OutcomeWait else OutcomeLocked
    else if (pessimisticWriteConflict(config, engineState, request))
      OutcomeWriteConflict
    else if (request.keys.exists(key =>
      mutationAssertionFails(engineState, request, key)))
      OutcomeAssertionFailed
    else if (pessimisticConstraintFails(engineState, request))
      OutcomeConstraintFailed
    else
      OutcomeOk

  pure def pessimisticLockReadTS(
    config: Config,
    engineState: Engine,
    request: RpcRequest,
    key: int
  ): Timestamp =
    if (request.allowLockWithConflict)
      timestampMax(request.forUpdateTS, latestDataCommitTS(config, engineState, key))
    else
      request.forUpdateTS

  pure def pessimisticLockFor(
    config: Config,
    engineState: Engine,
    request: RpcRequest,
    key: int
  ): LockRecord = {
    val current = holderRecord(engineState, key, request.txn)
    val actualForUpdateTS =
      pessimisticLockReadTS(config, engineState, request, key)
    {
      active: true,
      key: key,
      txn: request.txn,
      primary: request.primary,
      startTS: request.startTS,
      ttl: if (current.active and current.ttl > request.ttl) current.ttl else request.ttl,
      kind: PessimisticLockKind,
      mode: if (current.active and current.mode == ExclusiveLockMode)
        ExclusiveLockMode
      else
        request.lockMode,
      mutation: request.mutations.get(key),
      forUpdateTS: if (current.active)
        timestampMax(current.forUpdateTS, actualForUpdateTS)
      else
        actualForUpdateTS,
      minCommitTS: if (current.active)
        timestampMax(current.minCommitTS, request.minCommitTS)
      else
        request.minCommitTS,
      maxCommitTS: request.maxCommitTS,
      useAsyncCommit: false,
      secondaries: Set(),
      generation: request.generation,
      txnSize: request.txnSize,
      lockedWithConflict: (current.active and current.lockedWithConflict) or
        timestampGT(
          latestDataCommitTS(config, engineState, key),
          request.forUpdateTS
        ),
      rollbackTS: if (current.active) current.rollbackTS else Set()
    }
  }

  pure def applyPessimisticLock(
    config: Config,
    engineState: Engine,
    request: RpcRequest
  ): Engine =
    request.keys.fold(engineState, (updated, key) => {
      val valuePresent = valueExists(
        updated,
        key,
        pessimisticLockReadTS(config, updated, request, key)
      )
      if (request.onlyIfExists and not(valuePresent))
        updated
      else
        putLock(updated, pessimisticLockFor(config, updated, request, key))
    })

  pure def valuesForRequest(
    config: Config,
    engineState: Engine,
    request: RpcRequest,
    readTS: Timestamp
  ): int -> MaybeValue =
    config.keys.mapBy(key =>
      if (request.keys.contains(key)) visibleValue(engineState, key, readTS)
      else MissingValue)

  pure def existingForRequest(
    engineState: Engine,
    request: RpcRequest,
    readTS: Timestamp
  ): Set[int] =
    request.keys.filter(key => valueExists(engineState, key, readTS))

  pure def pessimisticWaits(
    state: ProtocolState,
    request: RpcRequest
  ): Set[WaitRecord] =
    request.keys.fold(state.waits, (waits, key) =>
      state.engine.locks.get(key).holders.fold(waits, (records, holder) =>
        if (holder != request.txn)
          records.union(Set({
            waiter: request.txn,
            holder: holder,
            key: key,
            deadline: state.physicalTime + request.waitTimeout,
            fair: request.fairLocking
          }))
        else
          records))

  pure def pessimisticWaitEngine(
    engineState: Engine,
    request: RpcRequest
  ): Engine =
    request.keys.fold(engineState, (updated, key) =>
      if (updated.locks.get(key).holders.exists(holder =>
        holder != request.txn))
        appendWaiter(updated, key, request.txn)
      else
        updated)

  pure def executePessimisticLock(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult = {
    val outcome = pessimisticOutcome(config, state.engine, request)
    if (outcome == OutcomeOk) {
      val updated = applyPessimisticLock(config, state.engine, request)
      val actualReadTS = if (request.allowLockWithConflict)
        request.keys.fold(request.forUpdateTS, (latest, key) =>
          timestampMax(latest, latestDataCommitTS(config, state.engine, key)))
      else
        request.forUpdateTS
      val returnValue = request.returnValues or request.allowLockWithConflict
      val returnExistence =
        request.checkExistence or request.allowLockWithConflict or
          request.onlyIfExists
      val values = if (returnValue)
        valuesForRequest(config, state.engine, request, actualReadTS)
      else
        config.keys.mapBy(_ => MissingValue)
      val existing = if (returnExistence)
        existingForRequest(state.engine, request, actualReadTS)
      else
        Set()
      val lockedWithConflictTS = config.keys.mapBy(key =>
        if (request.keys.contains(key))
          pessimisticLockReadTS(config, state.engine, request, key)
        else
          zeroTS)
      val response = responseWith(config, request, outcome)
        .with("commitTS", if (request.allowLockWithConflict)
          actualReadTS
        else
          zeroTS)
        .with("values", values)
        .with("existing", existing)
        .with("lockedWithConflictTS", lockedWithConflictTS)
      resultWith(state, updated, state.decisions, response, state.resolutions)
    } else if (outcome == OutcomeWait) {
      val response = responseWith(config, request, outcome)
      resultWith(
        state,
        pessimisticWaitEngine(state.engine, request),
        state.decisions,
        response,
        state.resolutions
      )
        .with("waits", pessimisticWaits(state, request))
    } else if (outcome == OutcomeLocked) {
      lockedConflictResult(config, state, request, outcome)
    } else {
      unchangedResult(config, state, request, outcome)
    }
  }

  pure def applyPessimisticRollback(
    engineState: Engine,
    request: RpcRequest
  ): Engine =
    request.keys.fold(engineState, (updated, key) =>
      if (hasActiveLock(updated, key, request.txn) and
        holderRecord(updated, key, request.txn).kind == PessimisticLockKind and
        timestampLTE(holderRecord(updated, key, request.txn).forUpdateTS, request.forUpdateTS))
        removeLock(updated, key, request.txn)
      else
        updated)

  pure def executePessimisticRollback(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult =
    if (not(validRegionBatch(config, request))) {
      unchangedResult(config, state, request, OutcomeRejected)
    } else {
      val updated = applyPessimisticRollback(state.engine, request)
      val response = responseWith(config, request, OutcomePessimisticRolledBack)
        .with("released", request.keys)
      resultWith(state, updated, state.decisions, response, state.resolutions)
    }

  pure def readHasConflict(engineState: Engine, request: RpcRequest): bool =
    request.keys.exists(key =>
      readConflictingHolders(
        engineState,
        key,
        request.txn,
        request.readTS,
        request.resolvedLocks
      ).size() > 0)

  pure def readConflictingTxn(
    config: Config,
    engineState: Engine,
    request: RpcRequest
  ): int =
    config.txns.fold(config.defaultTxn, (selected, candidate) => {
      val candidateConflicts = request.keys.exists(key =>
        readConflictingHolders(
          engineState,
          key,
          request.txn,
          request.readTS,
          request.resolvedLocks
        ).contains(candidate))
      val selectedConflicts = request.keys.exists(key =>
        readConflictingHolders(
          engineState,
          key,
          request.txn,
          request.readTS,
          request.resolvedLocks
        ).contains(selected))
      if (candidateConflicts and
        (not(selectedConflicts) or candidate < selected))
        candidate
      else
        selected
    })

  pure def readConflictingKey(
    config: Config,
    engineState: Engine,
    request: RpcRequest,
    lockTxn: int
  ): int =
    config.keys.fold(config.defaultKey, (selected, candidate) => {
      val candidateConflicts =
        request.keys.contains(candidate) and
          readConflictingHolders(
            engineState,
            candidate,
            request.txn,
            request.readTS,
            request.resolvedLocks
          ).contains(lockTxn)
      val selectedConflicts =
        request.keys.contains(selected) and
          readConflictingHolders(
            engineState,
            selected,
            request.txn,
            request.readTS,
            request.resolvedLocks
          ).contains(lockTxn)
      if (candidateConflicts and
        (not(selectedConflicts) or
          (request.readShape == ReverseScanShape and candidate > selected) or
          (request.readShape != ReverseScanShape and candidate < selected)))
        candidate
      else
        selected
    })

  pure def executeSnapshotRead(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult =
    if (not(validRegionBatch(config, request))) {
      unchangedResult(config, state, request, OutcomeRejected)
    } else if (readHasConflict(state.engine, request)) {
      val lockTxn = readConflictingTxn(config, state.engine, request)
      val response = responseWith(config, request, OutcomeLocked)
        .with("lockTxn", lockTxn)
        .with(
          "lockKey",
          readConflictingKey(config, state.engine, request, lockTxn)
        )
      resultWith(state, state.engine, state.decisions, response, state.resolutions)
    } else {
      val values = valuesForRequest(config, state.engine, request, request.readTS)
      val response = responseWith(config, request, OutcomeOk)
        .with("values", values)
        .with("existing", existingForRequest(state.engine, request, request.readTS))
        .with(
          "commitTS",
          newestVisibleCommitTS(state.engine, request.primary, request.readTS)
        )
        .with("readValue", values.get(request.primary))
      resultWith(state, state.engine, state.decisions, response, state.resolutions)
    }

  pure def primaryCommittedTS(engineState: Engine, request: RpcRequest): Timestamp =
    committedTSFor(engineState, request.primary, request.startTS)

  pure def statusLock(engineState: Engine, request: RpcRequest): LockRecord =
    holderRecord(engineState, request.primary, request.txn)

  pure def updatePrimaryMinCommitTS(
    config: Config,
    engineState: Engine,
    request: RpcRequest
  ): Engine = {
    val lock = statusLock(engineState, request)
    val pushed = lock.with(
      "minCommitTS",
      timestampMax(
        lock.minCommitTS,
        timestampMax(
          request.currentTS,
          timestampSuccessor(config, request.callerStartTS)
        )
      )
    )
    putLock(engineState, pushed)
  }

  pure def executeCheckTxnStatus(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult = {
    val commitTS = primaryCommittedTS(state.engine, request)
    val rolledBack =
      hasRollback(state.engine, request.primary, request.startTS)
    val locked = hasActiveLock(state.engine, request.primary, request.txn)
    val primaryMatches = not(locked) or
      not(request.verifyIsPrimary) or
      statusLock(state.engine, request).primary == request.primary
    val staleForcedLock = locked and
      primaryMatches and
      statusLock(state.engine, request).kind == PessimisticLockKind and
      statusLock(state.engine, request).lockedWithConflict and
      (timestampGT(commitTS, zeroTS) or rolledBack)
    val storageStatusVisible = not(locked) or staleForcedLock
    val checkedEngine = if (staleForcedLock)
      removeLock(state.engine, request.primary, request.txn)
    else
      state.engine
    if (storageStatusVisible and timestampGT(commitTS, zeroTS)) {
      val response = responseWith(config, request, OutcomeAlreadyCommitted)
        .with("status", StatusCommitted)
        .with("commitTS", commitTS)
        .with(
          "released",
          if (staleForcedLock) Set(request.primary) else Set()
        )
      resultWith(
        state,
        checkedEngine,
        state.decisions.set(request.txn, CommittedDecision(commitTS)),
        response,
        state.resolutions
      )
    } else if (storageStatusVisible and rolledBack) {
      val response = responseWith(config, request, OutcomeAlreadyRolledBack)
        .with("status", StatusRolledBack)
        .with(
          "released",
          if (staleForcedLock) Set(request.primary) else Set()
        )
      resultWith(
        state,
        checkedEngine,
        state.decisions.set(request.txn, RolledBackDecision),
        response,
        state.resolutions
      )
    } else if (locked and
      request.verifyIsPrimary and
      statusLock(state.engine, request).primary != request.primary) {
      val lock = statusLock(state.engine, request)
      if (lock.kind == PessimisticLockKind and not(request.isPessimistic)) {
        val unlocked = removeLock(
          state.engine,
          request.primary,
          request.txn
        )
        if (request.rollbackIfNotExist) {
          val updated = cleanupOne(
            unlocked,
            request.primary,
            request.txn,
            request.startTS,
            true,
            false
          )
          val response = responseWith(config, request, OutcomeTxnNotFound)
            .with("status", StatusRolledBack)
            .with("released", Set(request.primary))
          resultWith(
            state,
            updated,
            state.decisions.set(request.txn, RolledBackDecision),
            response,
            state.resolutions
          )
        } else {
          val response = responseWith(config, request, OutcomeTxnNotFound)
            .with("released", Set(request.primary))
          resultWith(
            state,
            unlocked,
            state.decisions,
            response,
            state.resolutions
          )
        }
      } else {
        val response = responseWithLockInfo(
          responseWith(config, request, OutcomePrimaryMismatch)
            .with("status", StatusLocked),
          lock
        )
        resultWith(
          state,
          state.engine,
          state.decisions,
          response,
          state.resolutions
        )
      }
    } else if (locked and request.isPessimistic and
      statusLock(state.engine, request).kind == PessimisticLockKind and
      resolutionMayIgnoreTTL(
        statusLock(state.engine, request).startTS,
        statusLock(state.engine, request).ttl,
        request.currentTS
      )) {
      val updated = removeLock(
        state.engine,
        request.primary,
        request.txn
      )
      val response = responseWith(
        config,
        request,
        OutcomePessimisticRolledBack
      )
        .with("status", StatusRolledBack)
        .with("released", Set(request.primary))
      resultWith(
        state,
        updated,
        state.decisions,
        response,
        state.resolutions
      )
    } else if (locked and
      statusLock(state.engine, request).useAsyncCommit and
      not(request.forceSyncCommit) and
      resolutionMayIgnoreTTL(
        statusLock(state.engine, request).startTS,
        statusLock(state.engine, request).ttl,
        request.currentTS
      )) {
      val lock = statusLock(state.engine, request)
      val response = responseWithLockInfo(
        responseWith(config, request, OutcomeTtlExpired)
          .with("status", StatusUncertain),
        lock
      )
      resultWith(state, state.engine, state.decisions, response, state.resolutions)
    } else if (locked and
      statusLock(state.engine, request).useAsyncCommit and
      not(request.forceSyncCommit)) {
      val lock = statusLock(state.engine, request)
      val response = responseWithLockInfo(
        responseWith(config, request, OutcomeTtlAlive)
          .with("status", StatusLocked)
          .with("ttl", lock.ttl),
        lock
      )
      resultWith(state, state.engine, state.decisions, response, state.resolutions)
    } else if (locked and
      (request.forceSyncCommit or resolutionMayIgnoreTTL(
        statusLock(state.engine, request).startTS,
        statusLock(state.engine, request).ttl,
        request.currentTS
      ))) {
      val updated = cleanupOne(
        state.engine,
        request.primary,
        request.txn,
        request.startTS,
        false,
        true
      )
      val decisions = state.decisions.set(request.txn, RolledBackDecision)
      val response = responseWith(config, request, OutcomeTtlExpired)
        .with("status", StatusRolledBack)
        .with("released", Set(request.primary))
      resultWith(state, updated, decisions, response, state.resolutions)
    } else if (locked) {
      val lockBeforePush = statusLock(state.engine, request)
      val shouldPush = lockBeforePush.minCommitTS != zeroTS and
        timestampGTE(request.callerStartTS, lockBeforePush.minCommitTS) and
        not(request.forceSyncCommit)
      val updated = if (shouldPush)
        updatePrimaryMinCommitTS(config, state.engine, request)
      else
        state.engine
      val lock = statusLock(updated, request)
      val response = responseWithLockInfo(
        responseWith(config, request, OutcomeTtlAlive)
          .with("status", StatusLocked)
          .with("ttl", lock.ttl),
        lock
      )
      resultWith(state, updated, state.decisions, response, state.resolutions)
    } else if (request.rollbackIfNotExist) {
      val updated = cleanupOne(
        state.engine,
        request.primary,
        request.txn,
        request.startTS,
        true,
        false
      )
      val decisions = state.decisions.set(request.txn, RolledBackDecision)
      val response = responseWith(config, request, OutcomeTxnNotFound)
        .with("status", StatusRolledBack)
      resultWith(state, updated, decisions, response, state.resolutions)
    } else {
      unchangedResult(config, state, request, OutcomeTxnNotFound)
    }
  }

  pure def secondaryCommitTS(engineState: Engine, request: RpcRequest): Timestamp =
    request.keys.fold(zeroTS, (latest, key) =>
      timestampMax(latest, committedTSFor(engineState, key, request.startTS)))

  pure def secondaryMinCommitTS(engineState: Engine, request: RpcRequest): Timestamp =
    request.keys.fold(zeroTS, (latest, key) =>
      if (hasActiveLock(engineState, key, request.txn))
        timestampMax(latest, holderRecord(engineState, key, request.txn).minCommitTS)
      else
        latest)

  pure def executeCheckSecondaryLocks(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult = {
    val commitTS = secondaryCommitTS(state.engine, request)
    val allLocked = request.keys.forall(key =>
      hasActiveLock(state.engine, key, request.txn) and
        holderRecord(state.engine, key, request.txn).kind ==
          PrewriteLockKind and
        holderRecord(state.engine, key, request.txn).useAsyncCommit)
    val hasNonAsyncLock = request.keys.exists(key =>
      hasActiveLock(state.engine, key, request.txn) and
        holderRecord(state.engine, key, request.txn).kind ==
          PrewriteLockKind and
        not(holderRecord(state.engine, key, request.txn).useAsyncCommit))
    if (timestampGT(commitTS, zeroTS)) {
      val response = responseWith(config, request, OutcomeAlreadyCommitted)
        .with("status", StatusCommitted)
        .with("commitTS", commitTS)
      resultWith(
        state,
        state.engine,
        state.decisions,
        response,
        state.resolutions
      )
    } else if (hasNonAsyncLock) {
      val response = responseWith(
        config,
        request,
        OutcomeNonAsyncCommitLock
      )
        .with("status", StatusUncertain)
      resultWith(state, state.engine, state.decisions, response, state.resolutions)
    } else if (allLocked) {
      val response = responseWith(config, request, OutcomeTtlAlive)
        .with("status", StatusLocked)
        .with("minCommitTS", secondaryMinCommitTS(state.engine, request))
      resultWith(state, state.engine, state.decisions, response, state.resolutions)
    } else {
      val updated = request.keys.fold(state.engine, (engineState, key) =>
        cleanupOne(
          engineState,
          key,
          request.txn,
          request.startTS,
          true,
          true
        ))
      val response = responseWith(config, request, OutcomeAlreadyRolledBack)
        .with("status", StatusRolledBack)
        .with("released", request.keys)
      resultWith(
        state,
        updated,
        state.decisions,
        response,
        state.resolutions
      )
    }
  }

  pure def resolutionKind(request: RpcRequest): ResolutionKind =
    if (request.kind == ResolveLockLiteRpc)
      LiteResolution
    else if (request.kind == ResolvePessimisticRpc)
      PessimisticResolution
    else if (request.useAsyncCommit)
      AsyncResolution
    else
      OrdinaryResolution

  pure def resolutionDecision(
    state: ProtocolState,
    request: RpcRequest
  ): Decision =
    if (request.kind == ResolvePessimisticRpc)
      UndecidedDecision
    else if (timestampGT(request.commitTS, zeroTS))
      CommittedDecision(request.commitTS)
    else
      RolledBackDecision

  pure def resolveStoredCommitTS(
    engineState: Engine,
    request: RpcRequest
  ): Timestamp =
    request.keys.fold(zeroTS, (latest, key) =>
      timestampMax(latest, committedTSFor(
        engineState,
        key,
        request.startTS
      )))

  pure def settledResolutionDecision(
    state: ProtocolState,
    request: RpcRequest,
    requested: Decision
  ): Decision = {
    val storedCommitTS = resolveStoredCommitTS(state.engine, request)
    val hasStoredRollback = request.keys.exists(key =>
      hasRollback(state.engine, key, request.startTS))
    if (timestampGT(storedCommitTS, zeroTS))
      CommittedDecision(storedCommitTS)
    else if (hasStoredRollback)
      RolledBackDecision
    else
      requested
  }

  pure def resolveOne(
    engineState: Engine,
    request: RpcRequest,
    key: int,
    decision: Decision
  ): Engine =
    if (hasActiveLock(engineState, key, request.txn) and
      holderRecord(engineState, key, request.txn).kind ==
        PessimisticLockKind) {
      engineState
    } else {
      match decision {
      | CommittedDecision(commitTS) =>
          commitOne(engineState, key, request.txn, commitTS)
      | RolledBackDecision =>
          cleanupOne(
            engineState,
            key,
            request.txn,
            request.startTS,
            false,
            true
          )
      | UndecidedDecision => engineState
      }
    }

  pure def pessimisticResolveMatches(
    engineState: Engine,
    request: RpcRequest,
    key: int
  ): bool =
    hasActiveLock(engineState, key, request.txn) and
      holderRecord(engineState, key, request.txn).kind ==
        PessimisticLockKind and
      timestampLTE(
        holderRecord(engineState, key, request.txn).forUpdateTS,
        request.forUpdateTS
      )

  pure def executeResolveLock(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult =
    if (not(validRegionBatch(config, request))) {
      unchangedResult(config, state, request, OutcomeRejected)
    } else {
      val requested = resolutionDecision(state, request)
      val decision = if (request.kind == ResolvePessimisticRpc)
        requested
      else
        settledResolutionDecision(state, request, requested)
      val conflicts = request.kind != ResolvePessimisticRpc and
        decision != requested
      val decisions =
        if (request.kind != ResolvePessimisticRpc and
          decision != UndecidedDecision)
          state.decisions.set(request.txn, decision)
        else
          state.decisions
      if (conflicts) {
        match decision {
        | CommittedDecision(commitTS) => {
            val response = responseWith(
              config,
              request,
              OutcomeAlreadyCommitted
            )
              .with("status", StatusCommitted)
              .with("commitTS", commitTS)
            resultWith(
              state,
              state.engine,
              decisions,
              response,
              state.resolutions
            )
          }
        | RolledBackDecision => {
            val response = responseWith(
              config,
              request,
              OutcomeAlreadyRolledBack
            ).with("status", StatusRolledBack)
            resultWith(
              state,
              state.engine,
              decisions,
              response,
              state.resolutions
            )
          }
        | UndecidedDecision =>
            unchangedResult(config, state, request, OutcomeRejected)
        }
      } else {
        val resolutionKeys = if (request.kind == ResolvePessimisticRpc)
          request.keys.filter(key =>
            pessimisticResolveMatches(state.engine, request, key))
        else
          request.keys
        val updated = resolutionKeys.fold(state.engine, (current, key) =>
          if (request.kind == ResolvePessimisticRpc)
            removeLock(current, key, request.txn)
          else
            resolveOne(current, request, key, decision))
        val kind = resolutionKind(request)
        val resolutions = resolutionKeys.fold(
          state.resolutions,
          (records, key) =>
          records.union(Set({
            resolver: request.callerTxn,
            targetTxn: request.txn,
            key: key,
            kind: kind,
            decision: decision
          })))
        val response = responseWith(config, request, OutcomeOk)
          .with("released", resolutionKeys)
        resultWith(state, updated, decisions, response, resolutions)
      }
    }

  pure def executeHeartbeat(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult =
    if (not(hasActiveLock(state.engine, request.primary, request.txn))) {
      unchangedResult(config, state, request, OutcomeTxnNotFound)
    } else {
      val lock = statusLock(state.engine, request)
      val ttl = if (lock.ttl > request.ttl) lock.ttl else request.ttl
      val updated = putLock(state.engine, lock.with("ttl", ttl))
      val response = responseWith(config, request, OutcomeOk)
        .with("ttl", ttl)
        .with("status", StatusLocked)
      resultWith(state, updated, state.decisions, response, state.resolutions)
    }

  pure def executeRequest(
    config: Config,
    state: ProtocolState,
    request: RpcRequest
  ): ServerResult =
    if (request.kind == SnapshotReadRpc)
      executeSnapshotRead(config, state, request)
    else if (request.kind == PrewriteRpc)
      executePrewrite(config, state, request)
    else if (request.kind == FlushRpc)
      executeFlush(config, state, request)
    else if (request.kind == CommitRpc)
      executeCommit(config, state, request)
    else if (request.kind == CleanupRpc)
      executeCleanup(config, state, request)
    else if (request.kind == PessimisticLockRpc)
      executePessimisticLock(config, state, request)
    else if (request.kind == PessimisticRollbackRpc)
      executePessimisticRollback(config, state, request)
    else if (request.kind == CheckTxnStatusRpc)
      executeCheckTxnStatus(config, state, request)
    else if (request.kind == CheckSecondaryLocksRpc)
      executeCheckSecondaryLocks(config, state, request)
    else if (request.kind == ResolveLockRpc or
      request.kind == ResolveLockLiteRpc or
      request.kind == ResolvePessimisticRpc)
      executeResolveLock(config, state, request)
    else if (request.kind == HeartbeatRpc)
      executeHeartbeat(config, state, request)
    else
      unchangedResult(config, state, request, OutcomeRejected)
}
