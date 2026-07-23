module checkFaultsFormal {
  import types.* from "../types"
  import constructors.initialState from "../constructors"
  import constructors.emptyRequest from "../constructors"
  import network.enqueueRequest from "../network"
  import network.duplicateEnvelope from "../network"
  import network.loseEnvelope from "../network"
  import network.deliverRequest from "../network"
  import network.networkWellFormed from "../network"
  import formalSupport.baseConfig from "./formalSupport"

  pure val config = baseConfig
    .with("messages", Set(1, 2))
    .with("maxAutomaticCopies", 1)
    .with("enableLoss", true)
    .with("enableDuplication", true)

  pure val request = emptyRequest(config)
    .with("kind", SnapshotReadRpc)
    .with("txn", 1)
    .with("callerTxn", 1)
    .with("region", 1)
    .with("keys", Set(1))
    .with("primary", 1)
    .with("startTS", { physical: 0, logical: 1 })
    .with("readTS", { physical: 0, logical: 1 })

  var state: ProtocolState
  var scenario: int
  var done: bool

  action init = {
    nondet selected = 0.to(2).oneOf()
    val initial = initialState(config)
    all {
      state' = enqueueRequest(config, initial, 1, 1, request),
      scenario' = selected,
      done' = false
    }
  }

  action step = {
    nondet envelope = state.network.oneOf()
    all {
      not(done),
      state' = if (scenario == 0)
        duplicateEnvelope(state, envelope, 2, 1)
      else if (scenario == 1)
        loseEnvelope(state, envelope)
      else
        deliverRequest(state, envelope),
      scenario' = scenario,
      done' = true
    }
  }

  val invariant =
    networkWellFormed(config, state) and
      (not(done) or
        (if (scenario == 0)
          state.network.size() == 2 and
            state.network.exists(envelope => envelope.automaticCopy)
        else if (scenario == 1)
          state.network.size() == 0 and state.serverInbox.size() == 0
        else
          state.network.size() == 0 and state.serverInbox.size() == 1))
}
