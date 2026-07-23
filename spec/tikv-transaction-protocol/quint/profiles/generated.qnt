module generated {
  import types.* from "../types"
  import coordinator.* from "../coordinator"
  import workloads.* from "../workloads"
  import properties.* from "../properties"
  import safety.* from "../safety"
  import witnesses.* from "../witnesses"
  import smoke.smokeConfig from "./smoke"

  pure val generatedConfig: Config = smokeConfig
    .with("txns", Set(1))
    .with("attempts", 1.to(5))
    .with("messages", 1.to(4))
    .with("values", Set(10))
    .with("maxRetries", 1)
    .with("maxAutomaticCopies", 0)
    .with("maxHistory", 30)
    .with("enableLoss", false)
    .with("enableDuplication", false)
    .with("enableCrash", false)

  import core(CONFIG = generatedConfig) as protocol from "../core"

  action installGeneratedWorkload = {
    nondet key = generatedConfig.keys.oneOf()
    nondet mutation = mutationDomain(generatedConfig).oneOf()
    nondet requestedMode = requestedModes.oneOf()
    nondet includeRead = Set(true, false).oneOf()
    nondet rollback = Set(true, false).oneOf()
    protocol::installTransactionWorkload(
      1,
      generatedWorkload(
        generatedConfig,
        key,
        mutation,
        requestedMode,
        false,
        false,
        false,
        false,
        false,
        false,
        includeRead,
        rollback
      )
    )
  }

  action init = protocol::init.then(installGeneratedWorkload)
  action generatedStep = any {
    nondet envelope = protocol::state.network.oneOf()
    any {
      protocol::networkDeliverRequest(envelope),
      protocol::networkDeliverResponse(envelope)
    },

    nondet envelope = protocol::state.serverInbox.oneOf()
    protocol::serverExecuteMessage(envelope),

    nondet messageId = generatedConfig.messages.oneOf()
    nondet attemptId = generatedConfig.attempts.oneOf()
    protocol::executeNextWorkItem(1, messageId, attemptId),

    nondet region = generatedConfig.regions.oneOf()
    nondet messageId = generatedConfig.messages.oneOf()
    nondet attemptId = generatedConfig.attempts.oneOf()
    protocol::clientSendPrewrite(1, region, messageId, attemptId),

    nondet region = generatedConfig.regions.oneOf()
    nondet messageId = generatedConfig.messages.oneOf()
    nondet attemptId = generatedConfig.attempts.oneOf()
    protocol::clientSendCommit(1, region, messageId, attemptId),

    nondet region = generatedConfig.regions.oneOf()
    nondet messageId = generatedConfig.messages.oneOf()
    nondet attemptId = generatedConfig.attempts.oneOf()
    protocol::clientSendCleanup(1, region, messageId, attemptId),

    nondet envelope = protocol::state.clientInbox.oneOf()
    protocol::clientHandleResponse(envelope)
  }

  action step = generatedStep

  val coreInvariant = protocol::coreWellFormed
  val atomicDecisionInvariant =
    atomicFinalDecision(generatedConfig, protocol::state)
  val committedReadInvariant =
    committedVersionReads(generatedConfig, protocol::state)
  val lockCompatibilityInvariant =
    pessimisticLockCompatibility(generatedConfig, protocol::state)
  val deduplicationInvariant =
    attemptDeduplication(generatedConfig, protocol::state)
  val timestampInvariant =
    commitTimestampsOrdered(generatedConfig, protocol::state)
  val recoveryInvariant =
    primaryRecoveryConsistency(generatedConfig, protocol::state)
  val rollbackInvariant =
    rollbackProtection(generatedConfig, protocol::state)
  val uniqueWritesInvariant =
    uniqueCommittedWrites(generatedConfig, protocol::state)
  val invariant =
    protocol::coreWellFormed and
      initialSafety(generatedConfig, protocol::state)

  val committedReached =
    committedWitness(generatedConfig, protocol::state)
  val rolledBackReached =
    rolledBackWitness(generatedConfig, protocol::state)
  val onePhaseCommitReached = onePhaseCommitWitness(protocol::state)
  val asyncCommitReached = asyncCommitWitness(protocol::state)
  val fallbackReached = fallbackWitness(generatedConfig, protocol::state)
  val writeConflictReached = writeConflictWitness(protocol::state)
  val assertionFailureReached = assertionFailureWitness(protocol::state)
  val constraintFailureReached = constraintFailureWitness(protocol::state)
  val pointReadReached = pointReadWitness(generatedConfig, protocol::state)
}
