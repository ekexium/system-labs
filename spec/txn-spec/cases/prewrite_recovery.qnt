// Integration checks for the proposed durable terminal-state check.
// The only current/candidate switch is CHECK_DURABLE. Both run the same txn
// storage operation, requests, crash/restart transitions, and safety properties.
// Ordinary first-prewrite eligibility remains unchanged. "skip" selects only
// the source-grounded post-commit initial-request distinction under investigation.
module prewriteFaultProduct {
  const CHECK_DURABLE: bool
  import faults(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    KEY_DOMAIN = Set(1), PROTOCOL = "async", READ_TIMESTAMP = 3,
    TS_LIMIT = 4, TS_BOUND = 4, MAX_ATTEMPTS = 1, MAX_CRASHES = 1,
    FAULT_ACTORS = Set("storage"), ENABLED = Set("prewrite", "commit", "read")) as m from "../models/faults"
  action init = m::init
  action step = m::stepWithPrewritePolicy(CHECK_DURABLE, "skip")
  val safety = m::safety
  pure val pw = { kind: "prewrite", actor: "coordinator", epoch: 0, attempt: 0,
    key: 1, ts: 0, flag: true, status: "request", secondaries: Set() }
  pure val ack = m::response(pw, m::event("asyncAck", 1, 1, 2))
  pure val cm = { ...pw, kind: "commit", ts: 2, flag: false }
  action late = m::applyPrewritePolicy(pw, CHECK_DURABLE, false, m::f.cached, "skip")
  pure val readReq = { ...pw, kind: "read", ts: 3, flag: false }
  run commitRestartLate = init
    .then(m::sendPrewrite(1, 0)).then(late).then(m::receivePrewrite(ack))
    .then(m::chooseAsync).then(m::acknowledge).then(m::sendCommit("coordinator", 1, 0))
    .then(m::applyCommit(cm)).then(m::openSnapshot)
    .then(m::crash("storage")).then(m::restart("storage"))
    .then(m::synchronizeStorage).then(m::ready("storage")).then(late)
  run commitRestartLateRead = commitRestartLate.then(late)
    .then(m::sendRead(1, 0)).then(m::publishRead(readReq)).then(m::applyRead(readReq))
    .then(m::receiveRead(m::response(readReq, m::event("value", 1, 1, 1))))
  val currentWitness = not(safety) and m::f.acknowledged == 2 and not(m::f.cached)
    and m::protocol.writes == Set((1, 1, 2)) and m::protocol.locks.get(1).min == 4
  val candidateWitness = safety and m::f.acknowledged == 2 and not(m::f.cached)
    and m::protocol.locks.get(1).owner == 0 and m::protocol.reads == Set((1, 1))
}

module prewriteFaultCurrent {
  import prewriteFaultProduct(CHECK_DURABLE = false).* from "./prewrite_recovery"
  run actualCommitRestartLateInitialViolatesTest = commitRestartLate.expect(currentWitness)
}

module prewriteFaultCandidate {
  import prewriteFaultProduct(CHECK_DURABLE = true).* from "./prewrite_recovery"
  run actualCommitRestartLateInitialSafeTest = commitRestartLateRead.expect(candidateWitness)
}

// The prefix uses ordinary requests to reach acknowledged async commit with
// primary materialized and secondary still locked. It retains each original
// initial request while its retry has already completed. The suffix freely
// interleaves their duplicate delivery/loss, one storage crash,
// normal commit/recovery RPCs, and both key reads at the post-success snapshot.
// One attempt per suffix operation retains loss/duplicate/reorder distinctions
// without multiplying unrelated retry packet subsets. No state is synthesized.
module prewritePartialProduct {
  const CHECK_DURABLE: bool
  const ENABLE_RECOVERY: bool
  import faults(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    KEY_DOMAIN = Set(1, 2), PROTOCOL = "async", READ_TIMESTAMP = 3,
    TS_LIMIT = 4, TS_BOUND = 4, MAX_ATTEMPTS = 2, MAX_CRASHES = 1,
    FAULT_ACTORS = Set("storage"), ENABLED = Set("commit", "recovery", "read", "prewrite")) as m from "../models/faults"
  var prefix: int
  pure def pw(k, attempt) = { kind: "prewrite", actor: "coordinator", epoch: 0, attempt: attempt,
    key: k, ts: 0, flag: true, status: "request", secondaries: Set() }
  pure def ack(k, attempt) = m::response(pw(k, attempt), m::event("asyncAck", 1, k, 2))
  pure def cm(actor, k) = { ...pw(k, 0), kind: "commit", actor: actor, ts: 2, flag: false }
  action deliverPrewrite(packet) = m::applyPrewritePolicy(packet, CHECK_DURABLE,
    packet.attempt > 0, m::f.cached, "skip")
  action init = all { m::init, prefix' = 0 }
  action preparePrefix = {
    val k = if (prefix < 6) 1 else 2
    val phase = prefix % 6
    all {
      if (phase == 0) m::sendPrewrite(k, 0)
      else if (phase == 1) m::sendPrewrite(k, 1)
      else if (phase == 2) deliverPrewrite(pw(k, 1))
      else if (phase == 3) m::receivePrewrite(ack(k, 1))
      else if (phase == 4) m::drop(pw(k, 1))
      else m::drop(ack(k, 1)),
      prefix' = prefix + 1,
    }
  }
  action commitPrefix = all {
    if (prefix == 12) m::chooseAsync
    else if (prefix == 13) m::acknowledge
    else if (prefix == 14) m::sendCommit("coordinator", 1, 0)
    else if (prefix == 15) m::applyCommit(cm("coordinator", 1))
    else if (prefix == 16) m::drop(cm("coordinator", 1))
    else m::drop(m::response(cm("coordinator", 1), m::event("committed", 1, 1, 2))),
    prefix' = prefix + 1,
  }
  action suffix = any {
    { nondet k = Set(1, 2).oneOf()
      any { all { ENABLE_RECOVERY, m::sendSecondary(k, 0) },
        all { ENABLE_RECOVERY, m::sendRollback(k, 0) }, m::sendRead(k, 0) } },
    { nondet actor = Set("coordinator", "resolver").oneOf()
      nondet k = Set(1, 2).oneOf()
      all { ENABLE_RECOVERY or actor == "coordinator", m::sendCommit(actor, k, 0) } },
    all { ENABLE_RECOVERY, m::sendPrimary(0, false) },
    all { ENABLE_RECOVERY, m::sendPrimary(0, true) },
    { nondet actor = Set("storage").oneOf()
      any { m::crash(actor), m::restart(actor), m::ready(actor) } },
    all { ENABLE_RECOVERY, m::recoverAsync }, m::synchronizeStorage, m::openSnapshot,
    { nondet packet = m::f.net.oneOf()
      any { m::processMessagePolicy(packet, CHECK_DURABLE, "skip"), m::drop(packet) } },
  }
  action step = if (prefix < 12) preparePrefix else if (prefix < 18) commitPrefix
    else if (not(ENABLE_RECOVERY) and prefix == 18)
      all { m::sendCommit("coordinator", 2, 0), prefix' = 19 }
    else all { suffix, prefix' = prefix }
  val safety = m::safety
  // Directed scenarios below continue from the same reachable prefix as TLC.
  action later(behavior) = all { behavior, prefix' = prefix }
  run partialCommit = init
    .then(step).then(step).then(step).then(step).then(step).then(step)
    .then(step).then(step).then(step).then(step).then(step).then(step)
    .then(step).then(step).then(step).then(step).then(step).then(step)
    .expect(safety and prefix == 18 and m::f.acknowledged == 2 and m::committed(1)
      and m::prepared(2) and m::f.net == Set(pw(1, 0), pw(2, 0)))
  run partialRestartLate = partialCommit
    .then(later(m::openSnapshot)).then(later(m::crash("storage")))
    .then(later(m::restart("storage"))).then(later(m::synchronizeStorage))
    .then(later(m::ready("storage"))).then(later(deliverPrewrite(pw(1, 0))))
  val currentWitness = not(safety) and m::f.acknowledged == 2 and m::prepared(2)
    and m::protocol.locks.get(1).min == 4
  pure def readReq(k) = { ...pw(k, 0), kind: "read", ts: 3, flag: false }
  pure val primary = { ...pw(1, 0), kind: "primary", actor: "resolver", flag: false }
  run partialResolveAndRead = partialRestartLate
    .then(later(m::sendRead(2, 0))).then(later(m::publishRead(readReq(2))))
    .expect(not(m::readable(2)))
    .then(later(m::sendPrimary(0, false))).then(later(m::applyPrimary(primary)))
    .then(later(m::receivePrimary(m::response(primary, m::event("committed", 1, 1, 2)))))
    .then(later(m::sendCommit("resolver", 2, 0))).then(later(m::applyCommit(cm("resolver", 2))))
    .then(later(deliverPrewrite(pw(2, 0)))).then(later(m::applyRead(readReq(2))))
    .then(later(m::receiveRead(m::response(readReq(2), m::event("value", 1, 2, 1)))))
    .then(later(m::sendRead(1, 0))).then(later(m::publishRead(readReq(1))))
    .then(later(m::applyRead(readReq(1))))
    .then(later(m::receiveRead(m::response(readReq(1), m::event("value", 1, 1, 1)))))
  val candidateWitness = safety and m::f.acknowledged == 2
    and m::protocol.writes == Set((1, 1, 2), (1, 2, 2))
    and m::protocol.reads == Set((1, 1), (2, 1))
    and Set(1, 2).forall(k => m::protocol.locks.get(k).owner == 0)
  // The narrower delivery profile also sends the secondary commit in the
  // reachable prefix. Its suffix has no resolver dispatch: it explores every
  // delivery/loss order of the already authorized commit and old initial
  // prewrites, read RPCs, and storage restart. The broader profile remains above.
  run pendingSecondary = partialCommit.then(step)
    .expect(prefix == 19 and m::f.net.contains(cm("coordinator", 2)))
  run pendingRestartLate = pendingSecondary
    .then(later(m::openSnapshot)).then(later(m::crash("storage")))
    .then(later(m::restart("storage"))).then(later(m::synchronizeStorage))
    .then(later(m::ready("storage"))).then(later(deliverPrewrite(pw(1, 0))))
  run pendingDeliverAndRead = pendingRestartLate
    .then(later(m::sendRead(2, 0))).then(later(m::publishRead(readReq(2))))
    .expect(not(m::readable(2)))
    .then(later(m::applyCommit(cm("coordinator", 2))))
    .then(later(deliverPrewrite(pw(2, 0)))).then(later(m::applyRead(readReq(2))))
    .then(later(m::receiveRead(m::response(readReq(2), m::event("value", 1, 2, 1)))))
    .then(later(m::sendRead(1, 0))).then(later(m::publishRead(readReq(1))))
    .then(later(m::applyRead(readReq(1))))
    .then(later(m::receiveRead(m::response(readReq(1), m::event("value", 1, 1, 1)))))

}

module prewritePartialCurrent {
  import prewritePartialProduct(CHECK_DURABLE = false, ENABLE_RECOVERY = true).* from "./prewrite_recovery"
  run partialCommitRestartOldInitialViolatesTest = partialRestartLate.expect(currentWitness)
}

module prewritePartialCandidate {
  import prewritePartialProduct(CHECK_DURABLE = true, ENABLE_RECOVERY = true).* from "./prewrite_recovery"
  run prefixUsesRetryAndPreservesInitialTest = partialCommit
  run partialCommitRestartResolutionAndReadSafeTest = partialResolveAndRead.expect(candidateWitness)
}

// Routine paired gate: the pending-secondary delivery product described above.
module prewriteDeliveryCurrent {
  import prewritePartialProduct(CHECK_DURABLE = false, ENABLE_RECOVERY = false).* from "./prewrite_recovery"
  run pendingCommitRestartInitialViolatesTest = pendingRestartLate.expect(currentWitness)
}

module prewriteDeliveryCandidate {
  import prewritePartialProduct(CHECK_DURABLE = true, ENABLE_RECOVERY = false).* from "./prewrite_recovery"
  run pendingCommitRestartAtomicReadSafeTest = pendingDeliverAndRead.expect(candidateWitness)
}
