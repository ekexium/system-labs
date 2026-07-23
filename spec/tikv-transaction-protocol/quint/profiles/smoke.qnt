module smoke {
  import types.* from "../types"
  import properties.* from "../properties"
  import safety.* from "../safety"

  pure val smokeConfig: Config = {
    txns: Set(1, 2),
    keys: Set(1, 2),
    regions: Set(1, 2),
    attempts: 1.to(8),
    messages: 1.to(12),
    values: Set(10, 20),
    keyRegions: Map((1, 1), (2, 2)),
    defaultTxn: 1,
    defaultKey: 1,
    defaultRegion: 1,
    defaultAttempt: 1,
    defaultMessage: 1,
    defaultValue: 10,
    maxPhysicalTime: 4,
    maxLogicalTime: 4,
    maxTTL: 3,
    asyncSafeWindow: 1,
    maxHeartbeatFailures: 2,
    maxRetries: 2,
    maxAutomaticCopies: 1,
    maxFlushGeneration: 2,
    maxHistory: 40,
    enableLoss: true,
    enableDuplication: true,
    enableCrash: true,
    enableOnePhaseCommit: true,
    enableAsyncCommit: true,
    enablePessimistic: true,
    enablePipelined: true,
    enableAdvancedLocking: true,
    enableLargeTransactions: true
  }

  import core(CONFIG = smokeConfig) as protocol from "../core"

  action init = protocol::init
  action step = protocol::protocolStep

  val coreInvariant = protocol::coreWellFormed
  val atomicDecisionInvariant =
    atomicFinalDecision(smokeConfig, protocol::state)
  val committedReadInvariant =
    committedVersionReads(smokeConfig, protocol::state)
  val lockCompatibilityInvariant =
    pessimisticLockCompatibility(smokeConfig, protocol::state)
  val deduplicationInvariant =
    attemptDeduplication(smokeConfig, protocol::state)
  val timestampInvariant =
    commitTimestampsOrdered(smokeConfig, protocol::state)
  val recoveryInvariant =
    primaryRecoveryConsistency(smokeConfig, protocol::state)
  val rollbackInvariant =
    rollbackProtection(smokeConfig, protocol::state)
  val uniqueWritesInvariant =
    uniqueCommittedWrites(smokeConfig, protocol::state)
  val invariant =
    protocol::coreWellFormed and initialSafety(smokeConfig, protocol::state)
}
