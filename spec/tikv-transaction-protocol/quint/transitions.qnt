module transitions {
  import types.* from "./types"
  import network.enqueueResponse from "./network"
  import history.canRecord from "./history"
  import history.canRecordCount from "./history"
  import history.record from "./history"
  import history.rpcEnvelopeEvent from "./history"

  pure def serverExecutionEnabled(
    config: Config,
    state: ProtocolState,
    envelope: Envelope,
    expectedKind: RpcKind
  ): bool =
    state.serverInbox.contains(envelope) and
      envelope.direction == RequestDirection and
      envelope.request.kind == expectedKind and
      canRecord(config, state)

  pure def finishServerExecution(
    state: ProtocolState,
    envelope: Envelope,
    result: ServerResult
  ): ProtocolState = {
    val applied = state
      .with("lastTS", result.lastTS)
      .with("engine", result.engine)
      .with("decisions", result.decisions)
      .with("waits", result.waits)
      .with("resolutions", result.resolutions)
    val replied = enqueueResponse(applied, envelope, result.response)
    record(
      replied,
      rpcEnvelopeEvent(RpcExecuteEvent, envelope, result.response.outcome)
    )
  }

  pure def clientResponseEnabled(
    config: Config,
    state: ProtocolState,
    envelope: Envelope,
    expectedKind: RpcKind
  ): bool =
    state.clientInbox.contains(envelope) and
      envelope.direction == ResponseDirection and
      envelope.response.request.kind == expectedKind and
      state.clients.get(envelope.response.request.callerTxn)
        .pendingAttempts.contains(envelope.attemptId) and
      not(state.clients.get(envelope.response.request.callerTxn).crashed) and
      not(state.acceptedAttempts.contains(envelope.attemptId)) and
      canRecordCount(config, state, 2)

  pure def finishClientResponse(
    handled: ProtocolState,
    envelope: Envelope
  ): ProtocolState =
    record(
      handled,
      rpcEnvelopeEvent(
        RpcHandleEvent,
        envelope,
        envelope.response.outcome
      )
    )
}
