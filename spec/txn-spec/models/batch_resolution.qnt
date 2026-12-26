// Batch async-lock resolution after the old coordinator's Commit RPCs are lost.
// Query batches, returned locks, cleanup plans, and learned primary metadata are
// distinct. RULE changes only reuse of an already-determined cached status;
// it does not emulate every historical TTL/status change in client-go PR #1629.
module batchResolution {
  const RULE: str
  const ALLOW_MERGE: bool
  const TERMINAL_KEY: int
  const HANDLER: str
  pure val primary = 1
  pure val secondaries = Set(2, 3)
  pure val target = if (TERMINAL_KEY == 2) 3 else 2
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1, 3), KEYS = Set(1, 2, 3),
    PRIMARY = Map(1 -> 1, 3 -> target), MUTATIONS = Map(1 -> Set(1, 2, 3), 3 -> Set(target)),
    MODE = Map(1 -> "async", 3 -> "2pc"), PESS = Set(3), SAME_REGION = true,
    READ_TS = 0, LIMIT = 4, MAX_TS = 4) as core from "./txn"

  assume scope = Set("recheck", "current", "retain_queries").contains(RULE)
    and secondaries.contains(TERMINAL_KEY) and Set("normal", "ignore_cleanup").contains(HANDLER)
  type Batch = { keys: Set[int], region: int, epoch: int }
  var flow: {
    seed: int, phase: str, issued: bool, stable: bool, epoch: int, expired: bool,
    // Stored only while the primary prewrite lock exists; copied on a real reply.
    storedSecondaries: Set[int], cachedSecondaries: Set[int], primaryMin: int, cacheC: int,
    queryKeys: Set[int], returnedLocks: Set[int], cleanupPlan: Set[int], evidenceC: int,
    todo: Set[Batch], request: Batch, replyKind: str, replyLocks: Set[int], replyC: int,
    // External CommitOK and RPC error observation, not a participant's oracle.
    oldAck: int, lastError: bool,
  }
  pure val noBatch = { keys: Set(), region: 0, epoch: 0 }
  pure def maximum(xs) = xs.fold(0, (a, n) => if (a > n) a else n)
  pure def batch(keySet, epoch) = { keys: keySet,
    region: if (keySet.contains(primary)) 1 else if (epoch == 0) maximum(keySet) else 2,
    epoch: if (keySet.contains(primary)) 0 else epoch }
  pure def groups(keySet, epoch) = {
    val sets = if (epoch == 0) keySet.map(k => Set(k))
      else Set(keySet.intersect(Set(primary)), keySet.intersect(secondaries)).filter(g => g != Set())
    sets.map(g => batch(g, epoch))
  }
  def routeValid = flow.request == batch(flow.request.keys, flow.epoch)
  val store = core::s
  def oldPrepared(k) = core::prepared(1, k)
  def oldCommitted(k) = core::committed(1, k)
  val callerAcquired = flow.phase == "done"

  action init = all {
    // T3 is a future caller, not an already-allocated timestamp. The initial
    // store sees T1's start=1; T3's timestamp is allocated by the last seed step.
    core::s' = { ...core::initialState, clock: 1, maxRead: Set(1, 2, 3).mapBy(_ => 1) },
    flow' = { seed: 0, phase: "setup", issued: false, stable: false, epoch: 0, expired: false,
      storedSecondaries: Set(), cachedSecondaries: Set(), primaryMin: 0, cacheC: 0,
      queryKeys: Set(), returnedLocks: Set(), cleanupPlan: Set(), evidenceC: 0,
      todo: Set(), request: noBatch, replyKind: "none", replyLocks: Set(), replyC: 0,
      oldAck: 0, lastError: false },
  }
  // A legal prefix uses the shared prepare/receipt/async decision actions. All
  // coordinator Commit messages are then lost; TTL expires without heartbeats.
  // The modeled scope starts with this expired transaction, not all TTL rules.
  action seedStep = all {
    flow.seed < 11,
    if (flow.seed < 6) {
      val k = if (flow.seed < 2) 1 else if (flow.seed < 4) 2 else 3
      all {
        if (flow.seed % 2 == 0) core::prewrite(1, k) else core::receivePrewrite(1, k),
        flow' = { ...flow, seed: flow.seed + 1,
          storedSecondaries: if (flow.seed == 0) secondaries else flow.storedSecondaries },
      }
    } else if (flow.seed == 6) all { core::decideAsync(1), flow' = { ...flow, seed: 7 } }
    else if (flow.seed == 7) all {
      core::s.candidate.get(1) > 0, core::s' = core::s,
      flow' = { ...flow, seed: 8, oldAck: core::s.candidate.get(1) },
    } else if (flow.seed == 8) all {
      core::s' = { ...core::s, wire: core::s.wire.filter(m => m.kind != "commit" or m.t != 1) },
      flow' = { ...flow, seed: 9 },
    } else if (flow.seed == 9) all { core::s' = core::s, flow' = { ...flow, seed: 10, expired: true } }
    else all { core::s' = { ...core::s, clock: 3 },
      flow' = { ...flow, seed: 11, issued: true, phase: "caller" } },
  }
  // PessimisticLock(T3,target) actually meets a T1 async Put/prewrite lock.
  // Successful acquire reuses the logical lock-ownership action, not a ghost bit.
  action callerAttempt = all {
    flow.phase == "caller", flow.issued,
    if (core::s.locks.get(target).owner == 0) all {
      core::acquire(3, target, 3), flow' = { ...flow, phase: "done" },
    } else all {
      core::own(1, target), core::s' = core::s, flow' = { ...flow, phase: "status" },
    },
  }
  // Primary metadata is learned before it enters the resolved-status cache.
  // A determined cache hit preserves that original list even after the primary
  // lock disappears. Current code bypasses the secondary queries on this path.
  action getStatus = all {
    flow.phase == "status", flow.expired,
    if (flow.cacheC > 0) all {
      core::s' = core::s,
      if (RULE == "current") {
        val plan = flow.cachedSecondaries.union(Set(primary))
        flow' = { ...flow, phase: "cleanup", queryKeys: Set(), returnedLocks: Set(),
          cleanupPlan: plan, evidenceC: flow.cacheC, todo: groups(plan, flow.epoch), lastError: false }
      } else flow' = { ...flow, phase: "query", queryKeys: flow.cachedSecondaries,
        returnedLocks: Set(), cleanupPlan: Set(), evidenceC: flow.primaryMin,
        todo: groups(flow.cachedSecondaries, flow.epoch), lastError: false },
    } else all {
      core::prepared(1, primary), core::s.locks.get(primary).async,
      core::receivePrimaryEvidence(1, core::primaryEvidence(1)),
      flow' = { ...flow, phase: "query", cachedSecondaries: flow.storedSecondaries,
        primaryMin: core::s.locks.get(primary).min, evidenceC: core::s.locks.get(primary).min,
        queryKeys: flow.storedSecondaries, returnedLocks: Set(), cleanupPlan: Set(),
        todo: groups(flow.storedSecondaries, flow.epoch), lastError: false },
    },
  }
  action sendBatch(parcel) = all {
    Set("query", "cleanup").contains(flow.phase), flow.todo.contains(parcel),
    core::s' = core::s, flow' = { ...flow, todo: flow.todo.exclude(Set(parcel)), request: parcel,
      phase: if (flow.phase == "query") "query_handle" else "cleanup_handle",
      replyKind: "none", replyLocks: Set(), replyC: 0 },
  }
  // Local CheckSecondaryLocks storage contract, commit-only scope: every queried
  // key is this transaction's async prewrite or its committed record. Encountering
  // any committed key replaces the whole result; earlier locks are discarded.
  // No queried lock is committed/removed by this observation.
  def queryReply = {
    val committed = flow.request.keys.filter(k => core::committed(1, k))
    if (committed != Set()) { kind: "committed", locks: Set(),
      ts: maximum(committed.map(k => core::committedTs(1, k))) }
    else { kind: "locks", locks: flow.request.keys,
      ts: maximum(flow.request.keys.map(k => core::s.locks.get(k).min)) }
  }
  def canCommitBatch = flow.cacheC > 1 and flow.request.keys.forall(k =>
    not(core::own(1, k)) or (core::prepared(1, k) and core::s.locks.get(k).min <= flow.cacheC))
  // Atomic Region-batch projection of txn.commitRequest: same owner/min checks,
  // remove only this txn's prewrite locks, add exact-C writes, preserve versions.
  // Missing/foreign locks are untouched; idempotent committed keys need no write.
  def committedBatchState = {
    val changed = flow.request.keys.filter(k => core::prepared(1, k))
    { ...core::s,
      locks: core::s.locks.keys().mapBy(k => if (changed.contains(k)) core::empty else core::s.locks.get(k)),
      writes: core::s.writes.union(changed.map(k => (1, k, flow.cacheC))),
      decisions: if (changed.contains(primary)) core::s.decisions.union(Set((1, flow.cacheC))) else core::s.decisions }
  }
  // Materialize the caller-side projection before assigning imported state;
  // Quint 0.32 otherwise evaluates outer flow references in core's namespace.
  action writeCore(nextState) = core::s' = nextState
  action dispatchWith(failure) = all {
    Set("query_handle", "cleanup_handle").contains(flow.phase), not(flow.stable) or not(failure),
    if (flow.phase == "query_handle") {
      val reply = queryReply
      all { core::s' = core::s,
        flow' = { ...flow, phase: "query_reply",
          replyKind: if (not(routeValid)) "region_error" else if (failure) "rpc_error" else reply.kind,
          replyLocks: if (routeValid and not(failure)) reply.locks else Set(),
          replyC: if (routeValid and not(failure)) reply.ts else 0 } }
    } else {
      val applied = routeValid and not(failure) and HANDLER != "ignore_cleanup" and canCommitBatch
      all { writeCore(if (applied) committedBatchState else core::s),
        flow' = { ...flow, phase: "cleanup_reply", replyLocks: Set(), replyC: 0,
          storedSecondaries: if (applied and flow.request.keys.contains(primary)) Set() else flow.storedSecondaries,
          replyKind: if (not(routeValid)) "region_error" else if (applied) "ok" else "rpc_error" } }
    },
  }
  action dispatch = {
    nondet failure = (if (flow.stable) Set(false) else Set(false, true)).oneOf()
    dispatchWith(failure)
  }
  action receiveBatch = all {
    Set("query_reply", "cleanup_reply").contains(flow.phase), core::s' = core::s,
    if (flow.replyKind == "region_error")
      // Regroup only this RPC's original keys, never merge it with other pending RPCs.
      flow' = { ...flow, phase: if (flow.phase == "query_reply") "query" else "cleanup",
        todo: flow.todo.union(groups(flow.request.keys, flow.epoch)), replyKind: "none" }
    else if (flow.replyKind == "rpc_error")
      // Remaining failed/cancelled RPCs have no effect in this fault schedule.
      // The resolver process and its already-determined cache remain alive.
      flow' = { ...flow, phase: "caller", todo: Set(), replyKind: "none", lastError: true }
    else if (flow.phase == "query_reply")
      flow' = { ...flow, phase: "query", returnedLocks: flow.returnedLocks.union(flow.replyLocks),
        cleanupPlan: flow.cleanupPlan.union(if (RULE == "retain_queries") flow.request.keys else flow.replyLocks),
        evidenceC: core::max2(flow.evidenceC, flow.replyC), replyKind: "none" }
    else flow' = { ...flow, phase: "cleanup", replyKind: "none" },
  }
  action finishQuery = {
    val plan = flow.cleanupPlan.union(Set(primary))
    all { flow.phase == "query", flow.todo == Set(), core::s' = core::s,
      flow' = { ...flow, phase: "cleanup", cacheC: flow.evidenceC, cleanupPlan: plan,
        todo: groups(plan, flow.epoch) } }
  }
  action finishCleanup = all { flow.phase == "cleanup", flow.todo == Set(), core::s' = core::s,
    flow' = { ...flow, phase: "caller" } }
  action mergeRegions = all { ALLOW_MERGE, flow.seed == 11, not(flow.stable), flow.epoch == 0,
    core::s' = core::s, flow' = { ...flow, epoch: 1 } }
  action stabilize = all { flow.seed == 11, not(flow.stable), core::s' = core::s,
    flow' = { ...flow, stable: true } }
  action idle = all { core::s' = core::s, flow' = flow }
  action issue = { nondet parcel = flow.todo.oneOf(); sendBatch(parcel) }
  action step = any { seedStep, callerAttempt, getStatus, issue, dispatch, receiveBatch,
    finishQuery, finishCleanup, mergeRegions, stabilize, idle }

  val observedStatusSound = (flow.cacheC > 0).implies(core::s.decisions.contains((1, flow.cacheC))) and
    (flow.oldAck > 0).implies(core::s.decisions.contains((1, flow.oldAck)))
  val callerLockSound = callerAcquired.implies(core::own(3, target)
    and core::s.locks.get(target).phase == "pessimistic")
  val queryResponseSound = (flow.phase == "query_reply" and flow.replyKind == "committed").implies(
    flow.replyLocks == Set() and flow.request.keys.exists(k => core::committedTs(1, k) == flow.replyC)) and
    (flow.phase == "query_reply" and flow.replyKind == "locks").implies(
      flow.replyLocks == flow.request.keys and flow.replyLocks.forall(k => core::prepared(1, k)))
  val safety = core::safety and observedStatusSound and callerLockSound and queryResponseSound
  // Progress is for the encountered key. After that caller succeeds it need not
  // drive cleanup of unrelated keys; core.recoverable still checks their state.
  temporal fair = seedStep.weakFair((core::s, flow)) and callerAttempt.weakFair((core::s, flow)) and
    getStatus.weakFair((core::s, flow)) and issue.weakFair((core::s, flow)) and dispatch.weakFair((core::s, flow)) and
    receiveBatch.weakFair((core::s, flow)) and finishQuery.weakFair((core::s, flow)) and finishCleanup.weakFair((core::s, flow))
  temporal environment = eventually(always(flow.stable))
  temporal cleanupProgress = (environment and fair).implies(flow.issued leadsTo callerAcquired)
  temporal withoutFairness = environment.implies(flow.issued leadsTo callerAcquired)

  run preparedFromOrdinaryActions = init
    .then(seedStep).then(seedStep).then(seedStep).then(seedStep).then(seedStep).then(seedStep)
    .then(seedStep).then(seedStep).then(seedStep).then(seedStep).then(seedStep)
  run partialCleanup = preparedFromOrdinaryActions.then(callerAttempt).then(getStatus)
    .then(sendBatch(batch(Set(2), 0))).then(dispatchWith(false)).then(receiveBatch)
    .then(sendBatch(batch(Set(3), 0))).then(dispatchWith(false)).then(receiveBatch).then(finishQuery)
    .then(sendBatch(batch(Set(TERMINAL_KEY), 0))).then(dispatchWith(false)).then(receiveBatch)
    .then(sendBatch(batch(Set(primary), 0))).then(dispatchWith(true)).then(receiveBatch)
  val partialWitness = flow.phase == "caller" and flow.cacheC == 2 and flow.oldAck == 2 and flow.lastError
    and flow.cachedSecondaries == secondaries and oldCommitted(TERMINAL_KEY)
    and oldPrepared(primary) and oldPrepared(target) and safety
}
