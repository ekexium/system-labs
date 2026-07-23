module timestamp {
  import types.* from "./types"

  pure val zeroTS: Timestamp = { physical: 0, logical: 0 }

  pure def timestampLT(left: Timestamp, right: Timestamp): bool =
    left.physical < right.physical or
      (left.physical == right.physical and left.logical < right.logical)

  pure def timestampLTE(left: Timestamp, right: Timestamp): bool =
    left == right or timestampLT(left, right)

  pure def timestampGT(left: Timestamp, right: Timestamp): bool =
    timestampLT(right, left)

  pure def timestampGTE(left: Timestamp, right: Timestamp): bool =
    timestampLTE(right, left)

  pure def timestampMax(left: Timestamp, right: Timestamp): Timestamp =
    if (timestampLT(left, right)) right else left

  pure def timestampSuccessorAt(ts: Timestamp, physicalTime: int): Timestamp =
    if (ts.physical < physicalTime)
      { physical: physicalTime, logical: 0 }
    else
      { physical: ts.physical, logical: ts.logical + 1 }

  pure def timestampSuccessor(config: Config, ts: Timestamp): Timestamp =
    if (ts.logical < config.maxLogicalTime)
      { physical: ts.physical, logical: ts.logical + 1 }
    else
      { physical: ts.physical + 1, logical: 0 }

  pure def canIssueTimestamp(config: Config, state: ProtocolState): bool =
    state.physicalTime <= config.maxPhysicalTime and
      (state.lastTS.physical < state.physicalTime or
        state.lastTS.logical < config.maxLogicalTime)

  pure def canIssueStartTimestamp(config: Config, state: ProtocolState): bool =
    canIssueTimestamp(config, state) and
      timestampLT(issueTimestamp(config, state), maxTimestamp(config))

  pure def issueTimestamp(config: Config, state: ProtocolState): Timestamp =
    timestampSuccessorAt(state.lastTS, state.physicalTime)

  pure def maxTimestamp(config: Config): Timestamp =
    { physical: config.maxPhysicalTime, logical: config.maxLogicalTime }

  pure def validTimestamp(config: Config, ts: Timestamp): bool =
    ts.physical >= 0 and ts.physical <= config.maxPhysicalTime and
      ts.logical >= 0 and ts.logical <= config.maxLogicalTime

  pure def ttlExpired(lockStartTS: Timestamp, ttl: int, currentTS: Timestamp): bool =
    lockStartTS.physical + ttl < currentTS.physical

  pure def resolutionMayIgnoreTTL(
    lockStartTS: Timestamp,
    ttl: int,
    currentTS: Timestamp
  ): bool =
    ttl == 0 or ttlExpired(lockStartTS, ttl, currentTS)
}
