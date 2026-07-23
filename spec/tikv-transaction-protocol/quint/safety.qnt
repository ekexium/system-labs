module safety {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import client.transactionKeys from "./client"

  pure def transactionWrites(
    state: ProtocolState,
    startTS: Timestamp
  ): Set[WriteRecord] =
    state.engine.writes.filter(writeRecord => writeRecord.startTS == startTS)

  pure def committedTransactionWrites(
    state: ProtocolState,
    startTS: Timestamp
  ): Set[WriteRecord] =
    transactionWrites(state, startTS)
      .filter(writeRecord => writeRecord.kind != RollbackWriteKind)

  pure def rollbackTransactionWrites(
    state: ProtocolState,
    startTS: Timestamp
  ): Set[WriteRecord] =
    transactionWrites(state, startTS)
      .filter(writeRecord => writeRecord.kind == RollbackWriteKind)

  pure def atomicFinalDecision(config: Config, state: ProtocolState): bool =
    config.txns.forall(txn => {
      val client = state.clients.get(txn)
      val commitReturns: List[HistoryEvent] = state.history.select(historyEntry =>
        historyEntry.txn == txn and historyEntry.kind == CommitReturnEvent)
      val abortReturns: List[HistoryEvent] = state.history.select(historyEntry =>
        historyEntry.txn == txn and historyEntry.kind == AbortReturnEvent)
      val committedWrites = committedTransactionWrites(state, client.startTS)
      val rollbackWrites = rollbackTransactionWrites(state, client.startTS)
      (commitReturns.length() == 0 or abortReturns.length() == 0) and
        match state.decisions.get(txn) {
          | CommittedDecision(commitTS) =>
              abortReturns.length() == 0 and
                rollbackWrites.size() == 0 and
                commitReturns.indices().forall(index =>
                  commitReturns[index].commitTS == commitTS) and
                committedWrites.forall(writeRecord =>
                  writeRecord.commitTS == commitTS) and
                client.phase != AbortedClient
          | RolledBackDecision =>
              commitReturns.length() == 0 and
                committedWrites.size() == 0 and
                client.phase != CommittedClient and
                not(client.commitReturned)
          | UndecidedDecision =>
              commitReturns.length() == 0 and
                abortReturns.length() == 0 and
                committedWrites.size() == 0 and
                client.phase != CommittedClient and
                client.phase != AbortedClient
        }
    })

  pure def commitTimestampsOrdered(
    config: Config,
    state: ProtocolState
  ): bool =
    config.txns.forall(txn => {
      val client = state.clients.get(txn)
      val decisionOrdered = match state.decisions.get(txn) {
        | CommittedDecision(commitTS) =>
            (commitTS == zeroTS and
              transactionKeys(client).size() == 0 and
              committedTransactionWrites(state, client.startTS).size() == 0) or
              (timestampGT(commitTS, client.startTS) and
                validTimestamp(config, commitTS))
        | RolledBackDecision => true
        | UndecidedDecision => true
      }
      decisionOrdered and
        committedTransactionWrites(state, client.startTS)
          .forall(writeRecord =>
            timestampGT(writeRecord.commitTS, writeRecord.startTS) and
              validTimestamp(config, writeRecord.commitTS))
    }) and
      config.keys.forall(key => {
        val keyLocks = state.engine.locks.get(key)
        keyLocks.holders.forall(txn => {
          val lock = keyLocks.records.get(txn)
          lock.minCommitTS == zeroTS or
            (timestampGT(lock.minCommitTS, lock.startTS) and
              (lock.maxCommitTS == zeroTS or
                timestampLTE(lock.minCommitTS, lock.maxCommitTS)))
        })
      })
}
