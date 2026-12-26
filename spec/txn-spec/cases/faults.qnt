// Directed schedules combine faults; exhaustive profiles below declare smaller products.
module faultScenarios {
  import faults(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    KEY_DOMAIN = Set(1, 2), PROTOCOL = "async", READ_TIMESTAMP = 3,
    TS_LIMIT = 4, TS_BOUND = 4, MAX_ATTEMPTS = 2, MAX_CRASHES = 2,
    FAULT_ACTORS = Set("coordinator", "resolver", "storage", "tso"),
    ENABLED = Set("prewrite", "commit", "recovery", "read")).* from "../models/faults"
  pure def packet(kind, actor, k, n, flag, epoch, attempt, status) = {
    kind: kind, actor: actor, key: k, ts: n, flag: flag,
    epoch: epoch, attempt: attempt, status: status, secondaries: Set() }
  pure def pw(k, attempt) = packet("prewrite", "coordinator", k, 0, true, 0, attempt, "request")
  pure def ack(k, attempt, n) = response(pw(k, attempt), event("asyncAck", 1, k, n))
  pure def cm(actor, k, n, epoch) = packet("commit", actor, k, n, false, epoch, 0, "request")
  pure def primary(epoch) = packet("primary", "resolver", 1, 0, false, epoch, 0, "request")
  pure def primaryReply(epoch, n) = response(primary(epoch), { ...event("asyncPrimary", 1, 1, n), secondaries: Set(2) })
  pure def secondary(epoch) = packet("secondary", "resolver", 2, 0, false, epoch, 0, "request")
  pure def secondaryReply(epoch, n) = response(secondary(epoch), event("locked", 1, 2, n))
  pure val readReq = packet("read", "coordinator", 1, 3, false, 0, 0, "request")
  pure val readReply = response(readReq, event("value", 1, 1, 0))
  run lostRequestTest = init
    .then(sendPrewrite(1, 0))
    .then(drop(pw(1, 0)))
    .then(sendPrewrite(1, 1))
    .then(applyPrewrite(pw(1, 1)))
    .then(receivePrewrite(ack(1, 1, 2)))
    .expect(prepared(1) and prewriteReceived(1) and safety)
  run persistedReplyLostTest = init
    .then(sendPrewrite(1, 0))
    .then(applyPrewrite(pw(1, 0)))
    .then(drop(ack(1, 0, 2)))
    .expect(prepared(1) and not(prewriteReceived(1)) and f.acknowledged == 0 and safety)
  run retryArrivesFirstTest = init
    .then(sendPrewrite(1, 0))
    .then(sendPrewrite(1, 1))
    .then(applyPrewrite(pw(1, 1)))
    .then(applyPrewrite(pw(1, 0)))
    .then(receivePrewrite(ack(1, 0, 2)))
    .expect(protocol.locks.get(1).min == 2 and prewriteReceived(1) and safety)
  run duplicateCommitTest = init
    .then(sendPrewrite(1, 0))
    .then(applyPrewrite(pw(1, 0)))
    .then(receivePrewrite(ack(1, 0, 2)))
    .then(sendPrewrite(2, 0))
    .then(applyPrewrite(pw(2, 0)))
    .then(receivePrewrite(ack(2, 0, 2)))
    .then(chooseAsync)
    .then(sendCommit("coordinator", 1, 0))
    .then(applyCommit(cm("coordinator", 1, 2, 0)))
    .then(applyCommit(cm("coordinator", 1, 2, 0)))
    .expect(protocol.writes == Set((1, 1, 2)) and safety)
  run clientCrashResolverFinishesTest = init
    .then(sendPrewrite(1, 0))
    .then(applyPrewrite(pw(1, 0)))
    .then(sendPrewrite(2, 0))
    .then(applyPrewrite(pw(2, 0)))
    .then(crash("coordinator"))
    .then(sendPrimary(0, false))
    .then(applyPrimary(primary(0)))
    .then(receivePrimary(primaryReply(0, 2)))
    .then(sendSecondary(2, 0))
    .then(applySecondary(secondary(0)))
    .then(receiveSecondary(secondaryReply(0, 2)))
    .then(recoverAsync)
    .then(sendCommit("resolver", 1, 0))
    .then(applyCommit(cm("resolver", 1, 2, 0)))
    .then(sendCommit("resolver", 2, 0))
    .then(applyCommit(cm("resolver", 2, 2, 0)))
    .expect(protocol.writes.size() == 2 and f.abandoned and f.acknowledged == 0 and safety)
  run prewriteSurvivesStorageCrashTest = init
    .then(sendPrewrite(1, 0))
    .then(applyPrewrite(pw(1, 0)))
    .then(crash("storage"))
    .then(restart("storage"))
    .then(synchronizeStorage)
    .then(ready("storage"))
    .then(receivePrewrite(ack(1, 0, 2)))
    .expect(prepared(1) and prewriteReceived(1) and safety)
  run commitOkSurvivesStorageCrashTest = init
    .then(sendPrewrite(1, 0))
    .then(applyPrewrite(pw(1, 0)))
    .then(receivePrewrite(ack(1, 0, 2)))
    .then(sendPrewrite(2, 0))
    .then(applyPrewrite(pw(2, 0)))
    .then(receivePrewrite(ack(2, 0, 2)))
    .then(chooseAsync)
    .then(acknowledge)
    .then(sendCommit("coordinator", 1, 0))
    .then(applyCommit(cm("coordinator", 1, 2, 0)))
    .then(crash("storage"))
    .then(restart("storage"))
    .then(synchronizeStorage)
    .then(ready("storage"))
    .then(sendCommit("coordinator", 2, 0))
    .then(applyCommit(cm("coordinator", 2, 2, 0)))
    .expect(protocol.writes.size() == 2 and f.acknowledged == 2 and safety)
  run readReplyAcrossStorageRestartTest = init
    .then(openSnapshot)
    .then(sendRead(1, 0))
    .then(publishRead(readReq))
    .then(applyRead(readReq))
    .then(crash("storage"))
    .then(restart("storage"))
    .then(synchronizeStorage)
    .then(ready("storage"))
    .then(sendPrewrite(1, 0))
    .then(applyPrewrite(pw(1, 0)))
    .then(receivePrewrite(ack(1, 0, 4)))
    .then(sendPrewrite(2, 0))
    .then(applyPrewrite(pw(2, 0)))
    .then(receivePrewrite(ack(2, 0, 4)))
    .then(chooseAsync)
    .then(receiveRead(readReply))
    .expect(protocol.decisions == Set((1, 4)) and protocol.reads == Set((1, 0)) and safety)
  run storageWaitsForTimestampSyncTest = init
    .then(crash("storage"))
    .then(restart("storage"))
    .then(ready("storage").fail())
  run timestampSyncWaitsForTsoTest = init
    .then(crash("tso"))
    .then(crash("storage"))
    .then(restart("storage"))
    .then(synchronizeStorage.fail())
  run repeatedCrashDuringRecoveryTest = init
    .then(crash("tso"))
    .then(crash("storage"))
    .then(restart("storage"))
    .then(crash("storage"))
    .then(restart("storage"))
    .then(restart("tso"))
    .then(ready("tso"))
    .then(synchronizeStorage)
    .then(ready("storage"))
    .expect(f.crashes.get("storage") == 2 and serving and safety)
  run resolverRestartLosesEvidenceTest = init
    .then(sendPrewrite(1, 0))
    .then(applyPrewrite(pw(1, 0)))
    .then(sendPrewrite(2, 0))
    .then(applyPrewrite(pw(2, 0)))
    .then(sendPrimary(0, false))
    .then(applyPrimary(primary(0)))
    .then(receivePrimary(primaryReply(0, 2)))
    .then(sendSecondary(2, 0))
    .then(applySecondary(secondary(0)))
    .then(receiveSecondary(secondaryReply(0, 2)))
    .then(crash("resolver"))
    .then(restart("resolver"))
    .then(ready("resolver"))
    .then(recoverAsync.fail())
  run oldResolverReplyCannotCrossRestartTest = init
    .then(sendPrewrite(1, 0))
    .then(applyPrewrite(pw(1, 0)))
    .then(sendPrewrite(2, 0))
    .then(applyPrewrite(pw(2, 0)))
    .then(sendPrimary(0, false))
    .then(applyPrimary(primary(0)))
    .then(receivePrimary(primaryReply(0, 2)))
    .then(sendSecondary(2, 0))
    .then(applySecondary(secondary(0)))
    .then(receiveSecondary(secondaryReply(0, 2)))
    .then(crash("resolver"))
    .then(restart("resolver"))
    .then(ready("resolver"))
    .then(receiveSecondary(secondaryReply(0, 2)).fail())
  run resolverRequeriesAfterRestartTest = init
    .then(sendPrewrite(1, 0))
    .then(applyPrewrite(pw(1, 0)))
    .then(sendPrewrite(2, 0))
    .then(applyPrewrite(pw(2, 0)))
    .then(sendPrimary(0, false))
    .then(applyPrimary(primary(0)))
    .then(receivePrimary(primaryReply(0, 2)))
    .then(sendSecondary(2, 0))
    .then(applySecondary(secondary(0)))
    .then(receiveSecondary(secondaryReply(0, 2)))
    .then(crash("resolver"))
    .then(restart("resolver"))
    .then(ready("resolver"))
    .then(sendPrimary(0, false))
    .then(applyPrimary(primary(1)))
    .then(receivePrimary(primaryReply(1, 2)))
    .then(sendSecondary(2, 0))
    .then(applySecondary(secondary(1)))
    .then(receiveSecondary(secondaryReply(1, 2)))
    .then(recoverAsync)
    .expect(f.resolution == event("commit", 1, 1, 2) and safety)
  run ordinaryReadDuringRecoveryTest = init.then(openSnapshot).then(sendRead(1, 0))
    .then(crash("storage")).then(restart("storage")).then(publishRead(readReq))
    .then(applyRead(readReq)).then(receiveRead(readReply))
    .expect(f.phase.get("storage") == "recovering" and not(f.synced) and protocol.reads == Set((1, 0)) and safety)
  run asyncPrewriteWaitsForSyncTest = init.then(sendPrewrite(1, 0))
    .then(crash("storage")).then(restart("storage")).then(applyPrewrite(pw(1, 0)).fail())
  run lostReadReplyTest = init.then(openSnapshot).then(sendRead(1, 0))
    .then(publishRead(readReq)).then(applyRead(readReq)).then(drop(readReply))
    .expect(protocol.reads == Set() and safety)
}

module faultTransport {
  import faults(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    KEY_DOMAIN = Set(1), PROTOCOL = "2pc", READ_TIMESTAMP = 0,
    TS_LIMIT = 4, TS_BOUND = 4, MAX_ATTEMPTS = 1, MAX_CRASHES = 0,
    FAULT_ACTORS = Set(), ENABLED = Set("prewrite", "commit")).* from "../models/faults"
  pure val pw = { kind: "prewrite", actor: "coordinator", epoch: 0, attempt: 0,
    key: 1, ts: 0, flag: false, status: "request", secondaries: Set() }
  pure val cm = { ...pw, kind: "commit", ts: 2 }
  run commitResponseLostTest = init.then(sendPrewrite(1, 0)).then(applyPrewrite(pw))
    .then(receivePrewrite(response(pw, event("syncAck", 1, 1, 0))))
    .then(chooseCommit(2)).then(sendCommit("coordinator", 1, 0)).then(applyCommit(cm))
    .then(drop(response(cm, event("committed", 1, 1, 2))))
    .expect(committed(1) and f.acknowledged == 0 and safety)
  run commitResponseDeliveredTest = init.then(sendPrewrite(1, 0)).then(applyPrewrite(pw))
    .then(receivePrewrite(response(pw, event("syncAck", 1, 1, 0))))
    .then(chooseCommit(2)).then(sendCommit("coordinator", 1, 0)).then(applyCommit(cm))
    .then(receiveCommit(response(cm, event("committed", 1, 1, 2)))).then(acknowledge)
    .expect(f.acknowledged == 2 and safety)
}

module faultStorage {
  import faults(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    KEY_DOMAIN = Set(1), PROTOCOL = "async", READ_TIMESTAMP = 3,
    TS_LIMIT = 4, TS_BOUND = 4, MAX_ATTEMPTS = 1, MAX_CRASHES = 1,
    FAULT_ACTORS = Set("storage"), ENABLED = Set("prewrite", "commit", "read")).* from "../models/faults"
}

module faultRecoveryBroad {
  import faults(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    KEY_DOMAIN = Set(1, 2), PROTOCOL = "async", READ_TIMESTAMP = 0,
    TS_LIMIT = 4, TS_BOUND = 4, MAX_ATTEMPTS = 1, MAX_CRASHES = 1,
    FAULT_ACTORS = Set("resolver"), ENABLED = Set("prewrite", "commit", "recovery")).* from "../models/faults"
}

module faultOnePC {
  import faults(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    KEY_DOMAIN = Set(1, 2), PROTOCOL = "one", READ_TIMESTAMP = 0,
    TS_LIMIT = 4, TS_BOUND = 4, MAX_ATTEMPTS = 2, MAX_CRASHES = 1,
    FAULT_ACTORS = Set("storage"), ENABLED = Set("prewrite", "commit")).* from "../models/faults"
  pure val one = { kind: "onePC", actor: "coordinator", epoch: 0, attempt: 0,
    key: 1, ts: 0, flag: false, status: "request", secondaries: Set() }
  run lostOnePCReplyRetryAfterCrashTest = init.then(sendOnePC(0)).then(applyOnePC(one))
    .then(drop(response(one, event("oneCommitted", 1, 1, 2))))
    .then(crash("storage")).then(restart("storage")).then(synchronizeStorage).then(ready("storage"))
    .then(sendOnePC(1)).then(applyOnePC({ ...one, attempt: 1 }))
    .then(receiveOnePC(response({ ...one, attempt: 1 }, event("oneCommitted", 1, 1, 2))))
    .expect(protocol.writes == Set((1, 1, 2), (1, 2, 2)) and f.acknowledged == 2 and safety)
}

module faultOneFallback {
  import faults(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    KEY_DOMAIN = Set(1, 2), PROTOCOL = "one", READ_TIMESTAMP = 0,
    TS_LIMIT = 1, TS_BOUND = 4, MAX_ATTEMPTS = 1, MAX_CRASHES = 0,
    FAULT_ACTORS = Set(), ENABLED = Set("prewrite", "commit")).* from "../models/faults"
  pure val one = { kind: "onePC", actor: "coordinator", epoch: 0, attempt: 0,
    key: 1, ts: 0, flag: false, status: "request", secondaries: Set() }
  run fallbackReplyRequiredTest = init.then(sendOnePC(0)).then(applyOnePC(one))
    .expect(not(allPrewritesReceived) and safety).then(chooseCommit(2).fail())
  run fallbackReplyDeliveredTest = init.then(sendOnePC(0)).then(applyOnePC(one))
    .then(receiveOnePC(response(one, event("oneFallback", 1, 1, 0)))).then(chooseCommit(2))
    .expect(allPrewritesReceived and protocol.candidate.get(1) == 2 and safety)
}

// This recovery profile starts from a reachable prefix: both prewrites are
// persisted and their messages lost. It excludes unrelated preparation packet
// subsets while exhaustively exploring subsequent recovery and resolver restart.
module faultRecovery {
  import faults(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    KEY_DOMAIN = Set(1, 2), PROTOCOL = "async", READ_TIMESTAMP = 0,
    TS_LIMIT = 4, TS_BOUND = 4, MAX_ATTEMPTS = 1, MAX_CRASHES = 1,
    FAULT_ACTORS = Set("resolver"), ENABLED = Set("prewrite", "commit", "recovery")) as model from "../models/faults"
  var prefix: int
  action init = all { model::init, prefix' = 0 }
  action step = if (prefix < 8) {
    val k = if (prefix < 4) 1 else 2
    val request = { kind: "prewrite", actor: "coordinator", epoch: 0, attempt: 0,
      key: k, ts: 0, flag: true, status: "request", secondaries: Set() }
    all {
      if (prefix == 0 or prefix == 4) model::sendPrewrite(k, 0)
      else if (prefix == 1 or prefix == 5) model::applyPrewrite(request)
      else if (prefix == 2 or prefix == 6) model::drop(request)
      else model::drop(model::response(request, model::event("asyncAck", 1, k, 2))),
      prefix' = prefix + 1,
    }
  } else all { model::step, prefix' = prefix }
  val safety = model::safety
}
