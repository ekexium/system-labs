// Known-answer coverage for no-lock operations composed with commit/recovery.
// One immutable baseline key is either absent or already committed before T.
// Each key is a separate atomic batch. Recovery queries abstract an expired
// primary lease; no physical duration or general TTL protocol is modeled.
module checkOperationFlow {
  const ALLOW: bool
  const PRESENT: bool
  const EXTRA_WRITE: bool
  const OUTCOME: bool
  const PROTOCOL: str
  pure val operationDomain = if (EXTRA_WRITE) Set(1, 2, 3) else Set(1, 2)
  import faults(OP_TYPES = Map((1, 2) -> "checkNotExists"),
    INITIAL_PRESENT = if (PRESENT) Set(2) else Set(), ALLOW_CHECK_ASYNC = ALLOW,
    KEY_DOMAIN = operationDomain, PROTOCOL = PROTOCOL, READ_TIMESTAMP = 0,
    TS_LIMIT = 3, TS_BOUND = 3, MAX_ATTEMPTS = 1, MAX_CRASHES = 1,
    FAULT_ACTORS = Set("coordinator"),
    ENABLED = Set("prewrite", "commit", "recovery", "cleanup").union(if (OUTCOME) Set("outcome") else Set())) as m from "../models/faults"
  action init = m::init
  // Search all schedules in this finite profile, rather than encode the issue
  // ordering. Keep existing transport, durable storage and recovery operations.
  action step = m::step
  val safety = m::safety
  val failureAtomic = m::failureAtomic
  val clientStorageConsistent = m::clientStorageConsistent
  val clientResultsConsistent = m::clientResultsConsistent
  val checkCommitValid = m::checkCommitValid
  val hasFailure = m::protocol.clientResults.get(1).aborted
  val committed = m::committed(1)
  def pw(k) = m::request("prewrite", "coordinator", k, 0, m::protocol.mode.get(1) == "async", 0)
  def one = m::request("onePC", "coordinator", 1, 0, false, 0)
  action send(k) = m::sendPrewrite(k, 0)
  action apply(k) = m::applyPrewrite(pw(k))
  action receive(k, kind, ts) = m::receivePrewrite(m::response(pw(k), m::event(kind, 1, k, ts)))
  action returnError = m::returnFailure
  action choose(n) = m::chooseCommit(n)
  action chooseAsync = m::chooseAsync
  action sendCommit(k) = m::sendCommit("coordinator", k, 0)
  action commit(k, ts) = m::applyCommit(m::request("commit", "coordinator", k, ts, false, 0))
  action sendOne = m::sendOnePC(0)
  action applyOne = m::applyOnePC(one)
  action receiveOne(kind, ts) = m::receiveOnePC(m::response(one, m::event(kind, 1, 1, ts)))
  action crashCoordinator = m::crash("coordinator")
  def primaryQuery = m::request("primary", "resolver", 1, 0, false, 0)
  action sendPrimary = m::sendPrimary(0, false)
  action applyPrimary = m::applyPrimary(primaryQuery)
  action receivePrimary(kind, ts) = m::receivePrimary(m::response(primaryQuery,
    { ...m::event(kind, 1, 1, ts), secondaries: if (kind == "asyncPrimary" and EXTRA_WRITE) Set(3) else Set() }))
  action recover = m::recoverAsync
  val checkUnchanged = not(m::prepared(2)) and not(m::committed(2))
}

module checkCurrent {
  import checkOperationFlow(ALLOW = true, PRESENT = true, EXTRA_WRITE = false, OUTCOME = true, PROTOCOL = "async").* from "./check_not_exists"
  // This witness additionally checks that the external error survives a crash.
  // The independent TLC checks search freely and do not depend on this order.
  run failureSurvivesCrashTest = init.then(send(1)).then(apply(1)).then(receive(1, "asyncAck", 2))
    .then(send(2)).then(apply(2)).then(receive(2, "alreadyExists", 0)).then(returnError)
    .then(crashCoordinator).then(sendPrimary).then(applyPrimary).then(receivePrimary("asyncPrimary", 2))
    .then(recover).expect(hasFailure and not(failureAtomic) and not(clientStorageConsistent) and not(checkCommitValid))
}
module checkCurrentUnknown {
  import checkOperationFlow(ALLOW = true, PRESENT = true, EXTRA_WRITE = false, OUTCOME = false, PROTOCOL = "async").* from "./check_not_exists"
}
module checkCurrentSecondary {
  import checkOperationFlow(ALLOW = true, PRESENT = true, EXTRA_WRITE = true, OUTCOME = true, PROTOCOL = "async").* from "./check_not_exists"
}
module checkCandidate {
  import checkOperationFlow(ALLOW = false, PRESENT = true, EXTRA_WRITE = false, OUTCOME = true, PROTOCOL = "async").* from "./check_not_exists"
  run rejectsExistingKeyTest = init.then(send(1)).then(apply(1)).then(receive(1, "syncAck", 0))
    .then(send(2)).then(apply(2)).then(receive(2, "alreadyExists", 0)).then(returnError)
    .expect(safety and hasFailure and not(committed) and checkUnchanged)
  run failureAfterCrashRollsBackTest = init.then(send(1)).then(apply(1)).then(receive(1, "syncAck", 0))
    .then(send(2)).then(apply(2)).then(receive(2, "alreadyExists", 0)).then(returnError)
    .then(crashCoordinator).then(sendPrimary).then(applyPrimary).then(receivePrimary("aborted", 0))
    .expect(safety and hasFailure and not(committed) and checkUnchanged)
}
module checkCandidateSecondary {
  import checkOperationFlow(ALLOW = false, PRESENT = true, EXTRA_WRITE = true, OUTCOME = true, PROTOCOL = "async").* from "./check_not_exists"
}
module checkCandidateValid {
  import checkOperationFlow(ALLOW = false, PRESENT = false, EXTRA_WRITE = false, OUTCOME = true, PROTOCOL = "async").* from "./check_not_exists"
  run validCheckCommitsTest = init.then(send(1)).then(apply(1)).then(receive(1, "syncAck", 0))
    .then(send(2)).then(apply(2)).then(receive(2, "syncAck", 0))
    .then(choose(2)).then(sendCommit(1)).then(commit(1, 2))
    .expect(safety and committed and checkUnchanged)
}
module checkCurrentValid {
  import checkOperationFlow(ALLOW = true, PRESENT = false, EXTRA_WRITE = false, OUTCOME = true, PROTOCOL = "async").* from "./check_not_exists"
  run validCheckAsyncCommitsTest = init.then(send(1)).then(apply(1)).then(receive(1, "asyncAck", 2))
    .then(send(2)).then(apply(2)).then(receive(2, "asyncAck", 2))
    .then(chooseAsync).then(sendCommit(1)).then(commit(1, 2))
    .expect(safety and committed and checkUnchanged)
}
module checkOnePC {
  import checkOperationFlow(ALLOW = false, PRESENT = true, EXTRA_WRITE = false, OUTCOME = true, PROTOCOL = "one").* from "./check_not_exists"
  run onePCRejectsAtomicallyTest = init.then(sendOne).then(applyOne)
    .then(receiveOne("alreadyExists", 0)).then(returnError)
    .expect(safety and hasFailure and not(committed) and checkUnchanged)
}
module checkOnePCValid {
  import checkOperationFlow(ALLOW = false, PRESENT = false, EXTRA_WRITE = false, OUTCOME = true, PROTOCOL = "one").* from "./check_not_exists"
  run onePCCommitsOnlyDataTest = init.then(sendOne).then(applyOne)
    .then(receiveOne("oneCommitted", 2)).expect(safety and committed and checkUnchanged)
}

module checkSplitOnePC {
  import txn(OP_TYPES = Map((1, 2) -> "checkNotExists"), INITIAL_PRESENT = Set(2), ALLOW_CHECK_ASYNC = false,
    TXNS = Set(1), KEYS = Set(1, 2), PRIMARY = Map(1 -> 1), MUTATIONS = Map(1 -> Set(1, 2)),
    MODE = Map(1 -> "one"), PESS = Set(), SAME_REGION = false, READ_TS = 0, LIMIT = 3, MAX_TS = 3).* from "../models/txn"
  run splitDoesNotReenableAsyncTest = init.then(splitFallback(1)).then(prewrite(1, 1))
    .then(prewrite(1, 2)).then(receivePrewrite(1, 2)).then(returnFailure(1))
    .expect(safety and s.mode.get(1) == "2pc" and not(s.locks.get(1).async))
}
