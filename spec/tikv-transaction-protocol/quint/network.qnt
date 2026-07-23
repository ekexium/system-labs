module network {
  import types.* from "./types"
  import constructors.* from "./constructors"
  import history.* from "./history"

  pure def allEnvelopes(state: ProtocolState): Set[Envelope] =
    state.network
      .union(state.serverInbox)
      .union(state.clientInbox)

  pure def occupiedMessageIds(state: ProtocolState): Set[int] =
    allEnvelopes(state).map(envelope => envelope.messageId)

  pure def messageIdFree(config: Config, state: ProtocolState, messageId: int): bool =
    config.messages.contains(messageId) and
      not(occupiedMessageIds(state).contains(messageId))

  pure def attemptFree(config: Config, state: ProtocolState, attemptId: int): bool =
    config.attempts.contains(attemptId) and
      not(state.usedAttempts.contains(attemptId))

  pure def requestEnvelope(
    config: Config,
    messageId: int,
    attemptId: int,
    request: RpcRequest
  ): Envelope = {
    messageId: messageId,
    attemptId: attemptId,
    copyIndex: 0,
    automaticCopy: false,
    direction: RequestDirection,
    request: request,
    response: emptyResponse(config)
  }

  pure def responseEnvelope(requestMessage: Envelope, response: RpcResponse): Envelope =
    requestMessage
      .with("direction", ResponseDirection)
      .with("response", response)

  pure def enqueueRequest(
    config: Config,
    state: ProtocolState,
    messageId: int,
    attemptId: int,
    request: RpcRequest
  ): ProtocolState = {
    val envelope = requestEnvelope(config, messageId, attemptId, request)
    val client = state.clients.get(request.callerTxn)
      .with("pendingAttempts", state.clients.get(request.callerTxn).pendingAttempts.union(Set(attemptId)))
    val sent = state
      .with("network", state.network.union(Set(envelope)))
      .with("usedAttempts", state.usedAttempts.union(Set(attemptId)))
      .with("attemptRequests", state.attemptRequests.set(attemptId, request))
      .with("clients", state.clients.set(request.callerTxn, client))
    record(sent, rpcEvent(RpcSendEvent, request, OutcomeOk))
  }

  pure def deliverRequest(state: ProtocolState, envelope: Envelope): ProtocolState =
    state
      .with("network", state.network.exclude(Set(envelope)))
      .with("serverInbox", state.serverInbox.union(Set(envelope)))

  pure def deliverResponse(state: ProtocolState, envelope: Envelope): ProtocolState =
    state
      .with("network", state.network.exclude(Set(envelope)))
      .with("clientInbox", state.clientInbox.union(Set(envelope)))

  pure def loseEnvelope(state: ProtocolState, envelope: Envelope): ProtocolState =
    state.with("network", state.network.exclude(Set(envelope)))

  pure def copySlotFree(
    state: ProtocolState,
    envelope: Envelope,
    copyIndex: int
  ): bool =
    not(allEnvelopes(state).exists(other =>
      other.attemptId == envelope.attemptId and
        other.direction == envelope.direction and
        other.copyIndex == copyIndex))

  pure def canDuplicate(
    config: Config,
    state: ProtocolState,
    envelope: Envelope,
    messageId: int,
    copyIndex: int
  ): bool =
    config.enableDuplication and
      state.network.contains(envelope) and
      messageIdFree(config, state, messageId) and
      copyIndex > 0 and
      copyIndex <= config.maxAutomaticCopies and
      copySlotFree(state, envelope, copyIndex)

  pure def duplicateEnvelope(
    state: ProtocolState,
    envelope: Envelope,
    messageId: int,
    copyIndex: int
  ): ProtocolState = {
    val copy = envelope
      .with("messageId", messageId)
      .with("copyIndex", copyIndex)
      .with("automaticCopy", true)
    state.with("network", state.network.union(Set(copy)))
  }

  pure def enqueueResponse(
    state: ProtocolState,
    requestMessage: Envelope,
    response: RpcResponse
  ): ProtocolState = {
    val responseMessage = responseEnvelope(requestMessage, response)
    state
      .with("serverInbox", state.serverInbox.exclude(Set(requestMessage)))
      .with("network", state.network.union(Set(responseMessage)))
  }

  pure def removeClientEnvelope(state: ProtocolState, envelope: Envelope): ProtocolState =
    state.with("clientInbox", state.clientInbox.exclude(Set(envelope)))

  pure def markAttemptAccepted(
    state: ProtocolState,
    envelope: Envelope
  ): ProtocolState = {
    val txn = envelope.response.request.callerTxn
    val client = state.clients.get(txn)
      .with("pendingAttempts", state.clients.get(txn).pendingAttempts.exclude(Set(envelope.attemptId)))
    state
      .with("clientInbox", state.clientInbox.exclude(Set(envelope)))
      .with("acceptedAttempts", state.acceptedAttempts.union(Set(envelope.attemptId)))
      .with("clients", state.clients.set(txn, client))
  }

  pure def ignoreAcceptedResponse(
    state: ProtocolState,
    envelope: Envelope
  ): ProtocolState =
    state.with("clientInbox", state.clientInbox.exclude(Set(envelope)))

  pure def envelopeIdsUnique(state: ProtocolState): bool = {
    val envelopes = allEnvelopes(state)
    envelopes.map(envelope => envelope.messageId).size() == envelopes.size()
  }

  pure def copyIndexesUnique(state: ProtocolState): bool =
    allEnvelopes(state).forall(left =>
      allEnvelopes(state).forall(right =>
        left == right or
          left.attemptId != right.attemptId or
          left.direction != right.direction or
          left.copyIndex != right.copyIndex))

  pure def networkWellFormed(config: Config, state: ProtocolState): bool =
    envelopeIdsUnique(state) and
      copyIndexesUnique(state) and
      allEnvelopes(state).forall(envelope =>
        config.messages.contains(envelope.messageId) and
          state.usedAttempts.contains(envelope.attemptId) and
          envelope.copyIndex >= 0 and
          envelope.copyIndex <= config.maxAutomaticCopies) and
      state.serverInbox.forall(envelope => envelope.direction == RequestDirection) and
      state.clientInbox.forall(envelope => envelope.direction == ResponseDirection) and
      state.acceptedAttempts.subseteq(state.usedAttempts)
}
