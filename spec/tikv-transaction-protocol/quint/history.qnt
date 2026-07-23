module history {
  import types.* from "./types"
  import timestamp.* from "./timestamp"

  pure def historyEvent(
    kind: HistoryKind,
    txn: int,
    key: int,
    value: MaybeValue,
    startTS: Timestamp,
    commitTS: Timestamp,
    rpcKind: RpcKind,
    outcome: RpcOutcome
  ): HistoryEvent = {
    kind: kind,
    txn: txn,
    key: key,
    value: value,
    startTS: startTS,
    commitTS: commitTS,
    rpcKind: rpcKind,
    outcome: outcome,
    attemptId: 0,
    automaticCopy: false
  }

  pure def canRecordCount(
    config: Config,
    state: ProtocolState,
    count: int
  ): bool =
    count >= 0 and state.history.length() + count <= config.maxHistory

  pure def canRecord(config: Config, state: ProtocolState): bool =
    canRecordCount(config, state, 1)

  pure def record(state: ProtocolState, event: HistoryEvent): ProtocolState =
    state.with("history", state.history.append(event))

  pure def rpcEvent(
    kind: HistoryKind,
    request: RpcRequest,
    outcome: RpcOutcome
  ): HistoryEvent =
    historyEvent(
      kind,
      request.txn,
      request.primary,
      MissingValue,
      request.startTS,
      request.commitTS,
      request.kind,
      outcome
    )

  pure def rpcEnvelopeEvent(
    kind: HistoryKind,
    envelope: Envelope,
    outcome: RpcOutcome
  ): HistoryEvent =
    rpcEvent(kind, envelope.request, outcome)
      .with("attemptId", envelope.attemptId)
      .with("automaticCopy", envelope.automaticCopy)

  pure def beginEvent(txn: int, startTS: Timestamp, key: int): HistoryEvent =
    historyEvent(
      BeginEvent,
      txn,
      key,
      MissingValue,
      startTS,
      zeroTS,
      SnapshotReadRpc,
      OutcomeOk
    )
}
