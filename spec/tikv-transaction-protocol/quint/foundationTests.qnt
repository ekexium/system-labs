module foundationTests {
  import types.* from "./types"
  import timestamp.* from "./timestamp"
  import engine.* from "./engine"
  import smoke.smokeConfig from "./profiles/smoke"
  import core(CONFIG = smokeConfig).* from "./core"
  import properties.uniqueTransactionStartTimestamps from "./properties"

  run timestampOrderingTest = {
    val earlier = { physical: 1, logical: 3 }
    val laterLogical = { physical: 1, logical: 4 }
    val laterPhysical = { physical: 2, logical: 0 }
    all {
      assert(timestampLT(earlier, laterLogical)),
      assert(timestampLT(laterLogical, laterPhysical)),
      assert(timestampLTE(earlier, earlier))
    }
  }

  run timestampIssuanceKeepsPhysicalTimeTest = init.then({
    val issued = issueTimestamp(smokeConfig, state)
    all {
      assert(issued.physical == state.physicalTime),
      assert(issued.logical == state.lastTS.logical + 1),
      state' = state
    }
  })

  run ttlUsesPhysicalComponentTest = {
    val lockTS = { physical: 1, logical: 0 }
    all {
      assert(not(ttlExpired(lockTS, 2, { physical: 3, logical: 4 }))),
      assert(ttlExpired(lockTS, 2, { physical: 4, logical: 0 })),
      assert(resolutionMayIgnoreTTL(lockTS, 0, lockTS))
    }
  }

  run initialStateTest = init.then(all {
    assert(coreWellFormed),
    assert(state.engine.writes.size() == 0),
    assert(state.network.size() == 0),
    smokeConfig.keys.forall(key =>
      assert(visibleValue(state.engine, key, state.lastTS) == MissingValue)),
    state' = state
  })

  run physicalTimeAdvanceTest = init
    .then(advancePhysicalTime(1))
    .then(all {
      assert(state.physicalTime == 1),
      assert(state.lastTS == zeroTS),
      assert(coreWellFormed),
      state' = state
    })
  run transactionStartTimestampsAreGloballyUniqueTest = init
    .then(userBeginTransaction(1, false, false, false, false, false, false))
    .then(userBeginTransaction(2, false, false, false, false, false, false))
    .then(all {
      assert(state.clients.get(1).startTS != state.clients.get(2).startTS),
      assert(state.clients.get(1).startTS.physical ==
        state.clients.get(2).startTS.physical),
      assert(uniqueTransactionStartTimestamps(smokeConfig, state)),
      state' = state
    })

}
