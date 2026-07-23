module formalSupport {
  import types.* from "../types"

  pure val baseConfig: Config = {
    txns: Set(1),
    keys: Set(1),
    regions: Set(1),
    attempts: Set(1),
    messages: Set(1),
    values: Set(10, 20),
    keyRegions: Map((1, 1)),
    defaultTxn: 1,
    defaultKey: 1,
    defaultRegion: 1,
    defaultAttempt: 1,
    defaultMessage: 1,
    defaultValue: 10,
    maxPhysicalTime: 4,
    maxLogicalTime: 6,
    maxTTL: 3,
    asyncSafeWindow: 1,
    maxHeartbeatFailures: 1,
    maxRetries: 1,
    maxAutomaticCopies: 0,
    maxFlushGeneration: 2,
    maxHistory: 8,
    enableLoss: false,
    enableDuplication: false,
    enableCrash: false,
    enableOnePhaseCommit: false,
    enableAsyncCommit: false,
    enablePessimistic: false,
    enablePipelined: false,
    enableAdvancedLocking: false,
    enableLargeTransactions: false
  }

  pure def applyServerResult(
    state: ProtocolState,
    result: ServerResult
  ): ProtocolState =
    state
      .with("lastTS", result.lastTS)
      .with("engine", result.engine)
      .with("decisions", result.decisions)
      .with("waits", result.waits)
      .with("resolutions", result.resolutions)
}
