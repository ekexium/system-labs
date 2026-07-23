module engine {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import constructors.* from "./constructors"

  pure def validConfig(config: Config): bool =
    config.txns.size() > 0 and
      config.keys.size() > 0 and
      config.regions.size() > 0 and
      config.attempts.size() > 0 and
      config.messages.size() > 0 and
      config.keys.forall(key => config.keyRegions.keys().contains(key)) and
      config.keys.forall(key => config.regions.contains(config.keyRegions.get(key))) and
      config.txns.contains(config.defaultTxn) and
      config.keys.contains(config.defaultKey) and
      config.regions.contains(config.defaultRegion) and
      config.attempts.contains(config.defaultAttempt) and
      config.messages.contains(config.defaultMessage) and
      config.values.contains(config.defaultValue) and
      config.maxPhysicalTime > 0 and
      config.maxLogicalTime > 0 and
      config.maxTTL > 0 and
      config.asyncSafeWindow > 0 and
      config.maxHeartbeatFailures > 0 and
      config.maxRetries >= 0 and
      config.maxAutomaticCopies >= 0 and
      config.maxFlushGeneration > 0 and
      config.maxHistory > 0

  pure def keysInRegion(config: Config, batchKeys: Set[int], region: int): bool =
    batchKeys.size() > 0 and
      batchKeys.forall(key =>
        config.keys.contains(key) and config.keyRegions.get(key) == region)

  pure def validRegionBatch(config: Config, request: RpcRequest): bool =
    config.txns.contains(request.txn) and
      config.regions.contains(request.region) and
      keysInRegion(config, request.keys, request.region)

  pure def isDataWrite(write: WriteRecord): bool =
    write.kind == PutWriteKind or write.kind == DeleteWriteKind

  pure def visibleWriteCandidates(
    engineState: Engine,
    key: int,
    readTS: Timestamp
  ): Set[WriteRecord] =
    engineState.writes.filter(write =>
      write.key == key and
        isDataWrite(write) and
        timestampLTE(write.commitTS, readTS))

  pure def visibleVersion(
    engineState: Engine,
    key: int,
    readTS: Timestamp
  ): VisibleVersion =
    visibleWriteCandidates(engineState, key, readTS).fold(
      { found: false, commitTS: zeroTS, value: MissingValue },
      (latest, write) =>
        if (not(latest.found) or timestampLT(latest.commitTS, write.commitTS))
          {
            found: true,
            commitTS: write.commitTS,
            value: if (write.kind == DeleteWriteKind) MissingValue else write.value
          }
        else
          latest
    )

  pure def newestVisibleCommitTS(
    engineState: Engine,
    key: int,
    readTS: Timestamp
  ): Timestamp =
    visibleVersion(engineState, key, readTS).commitTS

  pure def visibleValue(
    engineState: Engine,
    key: int,
    readTS: Timestamp
  ): MaybeValue =
    visibleVersion(engineState, key, readTS).value

  pure def valueExists(engineState: Engine, key: int, readTS: Timestamp): bool =
    match visibleValue(engineState, key, readTS) {
    | MissingValue => false
    | PresentValue(_) => true
    }

  pure def hasRollback(
    engineState: Engine,
    key: int,
    startTS: Timestamp
  ): bool =
    engineState.writes.exists(write =>
      write.key == key and (
        (write.startTS == startTS and write.kind == RollbackWriteKind) or
          (write.commitTS == startTS and write.hasOverlappedRollback)
      ))

  pure def putWriteRecord(
    engineState: Engine,
    write: WriteRecord
  ): Engine = {
    val retained = engineState.writes.filter(current =>
      current.key != write.key or current.commitTS != write.commitTS)
    engineState.with("writes", retained.union(Set(write)))
  }

  pure def committedWriteFor(
    engineState: Engine,
    key: int,
    startTS: Timestamp
  ): Set[WriteRecord] =
    engineState.writes.filter(write =>
      write.key == key and
        write.startTS == startTS and
        write.kind != RollbackWriteKind)

  pure def hasWriteConflict(
    engineState: Engine,
    key: int,
    startTS: Timestamp
  ): bool =
    engineState.writes.exists(write =>
      write.key == key and
        timestampGT(write.commitTS, startTS))

  pure def holderRecord(engineState: Engine, key: int, txn: int): LockRecord =
    engineState.locks.get(key).records.get(txn)

  pure def hasActiveLock(engineState: Engine, key: int, txn: int): bool =
    engineState.locks.get(key).holders.contains(txn) and
      holderRecord(engineState, key, txn).active

  pure def incompatibleHolder(
    engineState: Engine,
    key: int,
    requester: int,
    requestedMode: LockMode
  ): bool =
    engineState.locks.get(key).holders.exists(holder =>
      holder != requester and
        (requestedMode == ExclusiveLockMode or
          holderRecord(engineState, key, holder).mode == ExclusiveLockMode))

  pure def readConflictingHolders(
    engineState: Engine,
    key: int,
    readerTxn: int,
    readTS: Timestamp,
    resolvedLocks: Set[int]
  ): Set[int] =
    engineState.locks.get(key).holders.filter(holder => {
      val lock = holderRecord(engineState, key, holder)
      holder != readerTxn and
        lock.active and
        lock.kind == PrewriteLockKind and
        lock.mutation.operation != LockMutationOp and
        (lock.minCommitTS == zeroTS or
          timestampLTE(lock.minCommitTS, readTS)) and
        timestampLTE(lock.startTS, readTS) and
        not(resolvedLocks.contains(holder))
    })

  pure def removeLock(engineState: Engine, key: int, txn: int): Engine = {
    val keyLocks = engineState.locks.get(key)
    val cleared = emptyLock(key, txn)
    val newKeyLocks = keyLocks
      .with("holders", keyLocks.holders.exclude(Set(txn)))
      .with("records", keyLocks.records.set(txn, cleared))
      .with("waitQueue", keyLocks.waitQueue.select(waiter => waiter != txn))
    engineState.with("locks", engineState.locks.set(key, newKeyLocks))
  }

  pure def putLock(engineState: Engine, lock: LockRecord): Engine = {
    val keyLocks = engineState.locks.get(lock.key)
    val newKeyLocks = keyLocks
      .with("holders", keyLocks.holders.union(Set(lock.txn)))
      .with("records", keyLocks.records.set(lock.txn, lock))
    engineState.with("locks", engineState.locks.set(lock.key, newKeyLocks))
  }

  pure def appendWaiter(engineState: Engine, key: int, txn: int): Engine = {
    val keyLocks = engineState.locks.get(key)
    val queue = if (keyLocks.waitQueue.indices().exists(index => keyLocks.waitQueue[index] == txn))
      keyLocks.waitQueue
    else
      keyLocks.waitQueue.append(txn)
    val newKeyLocks = keyLocks.with("waitQueue", queue)
    engineState.with("locks", engineState.locks.set(key, newKeyLocks))
  }

  pure def engineWellFormed(config: Config, engineState: Engine): bool =
    engineState.locks.keys() == config.keys and
      config.keys.forall(key => {
        val keyLocks = engineState.locks.get(key)
        keyLocks.records.keys() == config.txns and
          keyLocks.holders.forall(txn =>
            config.txns.contains(txn) and
              keyLocks.records.get(txn).active and
              keyLocks.records.get(txn).key == key and
              keyLocks.records.get(txn).txn == txn) and
          keyLocks.waitQueue.indices().forall(index =>
            config.txns.contains(keyLocks.waitQueue[index]))
      }) and
      engineState.writes.forall(write =>
        config.keys.contains(write.key) and
          validTimestamp(config, write.startTS) and
          validTimestamp(config, write.commitTS))
}
