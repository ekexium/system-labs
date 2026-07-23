module witnesses {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import network.* from "./network"

  pure def committedWitness(config: Config, state: ProtocolState): bool =
    config.txns.exists(txn =>
      match state.decisions.get(txn) {
        | CommittedDecision(_) => true
        | RolledBackDecision => false
        | UndecidedDecision => false
      })

  pure def rolledBackWitness(config: Config, state: ProtocolState): bool =
    config.txns.exists(txn => state.decisions.get(txn) == RolledBackDecision)

  pure def onePhaseCommitWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeOnePcCommitted)

  pure def asyncCommitWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeAsyncPrewritten)

  pure def fallbackWitness(config: Config, state: ProtocolState): bool =
    config.txns.exists(txn => state.clients.get(txn).fallback != NoFallback)

  pure def writeConflictWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeWriteConflict)

  pure def assertionFailureWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeAssertionFailed)

  pure def constraintFailureWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeConstraintFailed)

  pure def commitTsFailureWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeCommitTsTooLarge or
        state.history[index].outcome == OutcomeCommitTsExpired)

  pure def pessimisticWaitWitness(state: ProtocolState): bool =
    state.waits.size() > 0 or
      state.history.indices().exists(index =>
        state.history[index].outcome == OutcomeWait)

  pure def deadlockWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeDeadlock)

  pure def timeoutWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeTimeout)

  pure def pipelinedFlushWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].kind == RpcExecuteEvent and
        state.history[index].rpcKind == FlushRpc and
        state.history[index].outcome == OutcomeOk)

  pure def heartbeatWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].kind == RpcExecuteEvent and
        state.history[index].rpcKind == HeartbeatRpc and
        state.history[index].outcome == OutcomeOk)

  pure def ttlExpirationWitness(state: ProtocolState): bool =
    state.history.indices().exists(index =>
      state.history[index].outcome == OutcomeTtlExpired)

  pure def retryWitness(config: Config, state: ProtocolState): bool =
    config.txns.exists(txn => state.clients.get(txn).retries > 0)

  pure def duplicateMessageWitness(state: ProtocolState): bool =
    allEnvelopes(state).exists(envelope => envelope.automaticCopy)

  pure def duplicateExecutionWitness(state: ProtocolState): bool =
    state.history.indices().exists(copyIndex => {
      val copy = state.history[copyIndex]
      copy.kind == RpcExecuteEvent and
        copy.automaticCopy and
        state.history.indices().exists(originalIndex => {
          val original = state.history[originalIndex]
          original.kind == RpcExecuteEvent and
            not(original.automaticCopy) and
            original.attemptId == copy.attemptId and
            original.txn == copy.txn and
            original.rpcKind == copy.rpcKind
        })
    })

  pure def crashWitness(config: Config, state: ProtocolState): bool =
    config.txns.exists(txn => state.clients.get(txn).crashed)

  pure def recoveryWitness(config: Config, state: ProtocolState): bool =
    state.resolutions.size() > 0 or
      config.txns.exists(txn => state.clients.get(txn).resolvedLocks.size() > 0)

  pure def pointReadWitness(config: Config, state: ProtocolState): bool =
    config.txns.exists(txn =>
      state.clients.get(txn).lastReadShape == PointReadShape and
        state.history.indices().exists(index =>
          state.history[index].txn == txn and
            state.history[index].kind == ReadReturnEvent))

  pure def batchReadWitness(config: Config, state: ProtocolState): bool =
    config.txns.exists(txn =>
      state.clients.get(txn).lastReadShape == BatchReadShape and
        state.history.indices().exists(index =>
          state.history[index].txn == txn and
            state.history[index].kind == ReadReturnEvent))

  pure def forwardScanWitness(config: Config, state: ProtocolState): bool =
    config.txns.exists(txn =>
      state.clients.get(txn).lastReadShape == ForwardScanShape and
        state.history.indices().exists(index =>
          state.history[index].txn == txn and
            state.history[index].kind == ReadReturnEvent))

  pure def reverseScanWitness(config: Config, state: ProtocolState): bool =
    config.txns.exists(txn =>
      state.clients.get(txn).lastReadShape == ReverseScanShape and
        state.history.indices().exists(index =>
          state.history[index].txn == txn and
            state.history[index].kind == ReadReturnEvent))

  pure def largeTransactionWitness(config: Config, state: ProtocolState): bool =
    config.txns.exists(txn => state.clients.get(txn).large)

  pure def sharedLockWitness(config: Config, state: ProtocolState): bool =
    config.keys.exists(key =>
      state.engine.locks.get(key).holders.size() > 1 and
        state.engine.locks.get(key).holders.forall(txn =>
          state.engine.locks.get(key).records.get(txn).mode == SharedLockMode))

  pure def fairWaitWitness(state: ProtocolState): bool =
    state.waits.exists(waitRecord => waitRecord.fair)

  pure def committedLockResolutionWitness(state: ProtocolState): bool =
    state.resolutions.exists(resolution =>
      match resolution.decision {
        | CommittedDecision(_) => true
        | RolledBackDecision => false
        | UndecidedDecision => false
      })

  pure def rolledBackLockResolutionWitness(state: ProtocolState): bool =
    state.resolutions.exists(resolution =>
      resolution.decision == RolledBackDecision)
}
