// Local post-commit obligation beneath txn.qnt's ideal storage commands.
// TiKV 3c8e5f454ff54d2e4765be3e079ec9481b0eb690 source anchors:
// commands/prewrite.rs:508-535 cache hit upgrades even an initial request to retry;
// :568-578 refuses async prewrite until max_ts synchronization; :675-691 checks
// the durable commit record after constraint errors or CommitTsTooLarge.
// actions/prewrite.rs:182-198 checks existing locks before write constraints;
// :574-623 checks newer versions; :896-908 selects constraints by key policy and
// retry bit; :940-969 computes the min_commit_ts and tests the request upper bound.
// actions/common.rs:70-97 returns the existing commit_ts and clears staged writes.
// Paths above are relative to src/storage/txn/. No GC, assertions, shared locks,
// other transactions, or client reachability proof is included in this contract.
module prewritePostCommit {
  const CHECK_DURABLE: bool
  // The fixture is an already committed Put (start_ts = for_update_ts = 1,
  // commit_ts = 2). It imports durable commit from the transaction model instead
  // of implementing another coordinator. The record and any written lock survive
  // crash; cached status, max_ts, and readiness are volatile. reply is observation
  // history, not participant knowledge. Zero lockMin means no physical lock.
  var s: { committed: int, cached: bool, running: bool, synced: bool,
    maxTs: int, lockMin: int, reply: int }
  action init = s' = { committed: 2, cached: true, running: true, synced: true,
    maxTs: 1, lockMin: 0, reply: 0 }
  action crash = all { s.running,
    s' = { ...s, running: false, cached: false, synced: false, maxTs: 0 } }
  action restart = all { not(s.running), s' = { ...s, running: true } }
  // Stop duration is any number of stutters; safety requires no recovery bound.
  action waitStopped = all { not(s.running), s' = s }
  action syncMaxTs(n) = all { s.running, not(s.synced), Set(2, 3, 4).contains(n),
    s' = { ...s, synced: true, maxTs: n } }

  // A delivery keeps the original retry flag and per-key pessimistic policy.
  // Repeated deliveries represent duplicates; arbitrary selection/delay/omission
  // covers reordered/dropped delivery locally. Full actor/network state belongs
  // in faults.qnt. Two bounds distinguish the actual masking branch: 2 is narrow,
  // 5 is wide enough for every synchronized timestamp in this finite instance.
  action prewrite(retry, policy, bound) = {
    val checked = retry or s.cached or policy == "constraint"
    val nextMin = s.maxTs + 1
    // DESIGN CANDIDATE, NOT CURRENT IMPLEMENTATION: the durable decision takes
    // priority even over an existing lock. This local fixture has only its own
    // txn's lock; txn.qnt additionally preserves any foreign owner's lock.
    val knownCommitted = CHECK_DURABLE and s.committed > 0
    all {
      s.running, Set("skip", "constraint").contains(policy), Set(2, 5).contains(bound),
      if (not(s.synced)) s' = { ...s, reply: -1 } // MaxTimestampNotSynced
      else if (knownCommitted) s' = { ...s, lockMin: 0, reply: s.committed }
      else if (s.lockMin > 0) s' = { ...s, reply: s.lockMin }
      else if (checked or nextMin > bound)
        s' = { ...s, reply: s.committed }
      else s' = { ...s, lockMin: nextMin, reply: nextMin },
    }
  }
  action step = {
    nondet retry = Set(false, true).oneOf()
    nondet policy = Set("skip", "constraint").oneOf()
    nondet bound = Set(2, 5).oneOf()
    nondet ts = Set(2, 3, 4).oneOf()
    any { crash, restart, waitStopped, syncMaxTs(ts), prewrite(retry, policy, bound) }
  }
  // The first property is the exact local obligation behind locksRespectDecisions.
  // The second exposes a stronger observed consequence: the new lock may reject
  // the already committed timestamp. These do not assert a user-visible SI bug.
  val noResurrectedLock = s.committed == 0 or s.lockMin == 0
  val lockAcceptsCommit = s.lockMin == 0 or s.lockMin <= s.committed
  val stableReply = s.reply <= 0 or s.reply == s.committed
  val safety = noResurrectedLock and lockAcceptsCommit and stableReply
}

// The current-rule profile MUST produce an invariant counterexample. Its expected
// violation is an implementation-contract gap, never a passing implementation.
module prewriteCurrent {
  import prewritePostCommit(CHECK_DURABLE = false).* from "./prewrite_contract"
  run initialAfterRestartViolatesTest = init.then(crash).then(waitStopped).then(restart)
    .then(syncMaxTs(3)).then(prewrite(false, "skip", 5))
    .expect(not(noResurrectedLock) and not(lockAcceptsCommit) and s.lockMin == 4)
  run retryAfterRestartControlTest = init.then(crash).then(restart).then(syncMaxTs(3))
    .then(prewrite(true, "skip", 5)).expect(safety and s.reply == 2)
  run constraintAfterRestartControlTest = init.then(crash).then(restart).then(syncMaxTs(3))
    .then(prewrite(false, "constraint", 5)).expect(safety and s.reply == 2)
  run cacheHitControlTest = init.then(prewrite(false, "skip", 5))
    .expect(safety and s.cached and s.reply == 2)
  run narrowBoundMasksGapTest = init.then(crash).then(restart).then(syncMaxTs(3))
    .then(prewrite(false, "skip", 2)).expect(safety and s.reply == 2)
  run unsyncedRestartControlTest = init.then(crash).then(restart)
    .then(prewrite(false, "skip", 5)).expect(safety and s.reply == -1)
  // Once the resurrected lock exists, retry=true sees that lock first and does
  // not repair it. Distinguishes prevention from a hypothetical repair mechanism.
  run retryDoesNotRepairExistingLockTest = init.then(crash).then(restart).then(syncMaxTs(3))
    .then(prewrite(false, "skip", 5)).then(prewrite(true, "skip", 5))
    .expect(not(safety) and s.reply == 4 and s.lockMin == 4)
  run resurrectedLockSurvivesCrashTest = init.then(crash).then(restart).then(syncMaxTs(3))
    .then(prewrite(false, "skip", 5)).then(crash).then(restart).then(syncMaxTs(4))
    .expect(s.committed == 2 and s.lockMin == 4 and not(lockAcceptsCommit))
}

// This profile checks a proposed local check, not a deployed or source-patched fix.
// SAME init, input domain, crash/restart steps, and properties as prewriteCurrent.
module prewriteCandidate {
  import prewritePostCommit(CHECK_DURABLE = true).* from "./prewrite_contract"
  run initialAfterRestartCandidateTest = init.then(crash).then(waitStopped).then(restart)
    .then(syncMaxTs(3)).then(prewrite(false, "skip", 5))
    .expect(safety and s.reply == 2)
  run candidateRepeatedDeliveryTest = init.then(crash).then(restart).then(syncMaxTs(3))
    .then(prewrite(false, "skip", 5)).then(prewrite(false, "skip", 5))
    .then(prewrite(true, "skip", 5)).expect(safety and s.reply == 2)
  run candidateRepeatedCrashTest = init.then(crash).then(restart).then(syncMaxTs(2))
    .then(prewrite(false, "skip", 5)).then(crash).then(restart).then(syncMaxTs(4))
    .then(prewrite(false, "skip", 5)).expect(safety and s.reply == 2)
}

// Upgrade/repair scenario: init is ALREADY outside the original invariant.
// We check the response postcondition and durable-record preservation, not
// pretend that noResurrectedLock held before the repair was processed.
module prewriteCandidateRepair {
  import prewritePostCommit(CHECK_DURABLE = true) as repair from "./prewrite_contract"
  action init = repair::s' = { committed: 2, cached: false, running: true,
    synced: true, maxTs: 3, lockMin: 4, reply: 0 }
  action step = repair::step
  val responseRepairsLock = repair::s.reply <= 0 or
    (repair::s.lockMin == 0 and repair::s.reply == repair::s.committed)
  val durableRecordPreserved = repair::s.committed == 2
  val safety = responseRepairsLock and durableRecordPreserved

  run repairExistingLockTest = init.expect(not(repair::safety))
    .then(repair::prewrite(false, "skip", 5))
    .expect(safety and repair::safety and repair::s.reply == 2)
  run retryRepairsExistingLockTest = init.then(repair::prewrite(true, "skip", 5))
    .expect(safety and repair::safety)
  run repairAfterRestartTest = init.then(repair::crash).then(repair::restart)
    .then(repair::syncMaxTs(4)).then(repair::prewrite(false, "skip", 5))
    .expect(safety and repair::safety)
  run unavailableRepairDoesNotSucceedTest = init.then(repair::crash).then(repair::restart)
    .then(repair::prewrite(false, "skip", 5))
    .expect(safety and repair::s.reply == -1 and repair::s.lockMin == 4)
}
