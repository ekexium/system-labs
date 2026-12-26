// Asynchronous transport and process lifetime around the txn state machine.
// One transaction, one logical durable storage service, and bounded attempts.
// A delivered request remains available for duplicate delivery until dropped.
module faults {
  const KEY_DOMAIN: Set[int]
  const PROTOCOL: str
  const READ_TIMESTAMP: int
  const TS_LIMIT: int
  const TS_BOUND: int
  const MAX_ATTEMPTS: int
  const MAX_CRASHES: int
  const FAULT_ACTORS: Set[str]
  const ENABLED: Set[str]
  const OP_TYPES: (int, int) -> str
  const INITIAL_PRESENT: Set[int]
  const ALLOW_CHECK_ASYNC: bool

  import txn(OP_TYPES = OP_TYPES, INITIAL_PRESENT = INITIAL_PRESENT, ALLOW_CHECK_ASYNC = ALLOW_CHECK_ASYNC,
    TXNS = Set(1), KEYS = KEY_DOMAIN, PRIMARY = Map(1 -> 1),
    MUTATIONS = Map(1 -> KEY_DOMAIN), MODE = Map(1 -> PROTOCOL), PESS = Set(),
    SAME_REGION = true, READ_TS = READ_TIMESTAMP, LIMIT = TS_LIMIT,
    MAX_TS = TS_BOUND) as core from "./txn"

  type Message = { kind: str, actor: str, epoch: int, attempt: int,
    key: int, ts: int, flag: bool, status: str, secondaries: Set[int] }
  type FaultState = {
    phase: str -> str, epoch: str -> int, crashes: str -> int,
    net: Set[Message], sent: Set[Message], publishedReads: Set[Message],
    abandoned: bool, synced: bool, oneFallback: bool,
    // Volatile memo of this transaction's terminal commit; durable writes are in core.
    cached: bool,
    // Ghost observer, equivalent to forall(validReply, full reply history).
    // Once false, stays false; no protocol guard reads it. Expected timestamps
    // still come from durable pre-state; the first failing transition is in the trace.
    terminalReplyValid: bool,
    expired: int, primaryCommitted: int,
    // External CommitOK history survives the coordinator that returned it.
    acknowledged: int,
    resolution: core::Evidence,
  }
  var f: FaultState
  pure val actors = Set("coordinator", "resolver", "storage", "tso")
  pure val none = core::ev("none", 1, 1, 0)
  assume finiteFaults = MAX_ATTEMPTS > 0 and MAX_CRASHES >= 0 and
    FAULT_ACTORS.subseteq(actors) and KEY_DOMAIN.contains(1)
  def up(actor) = f.phase.get(actor) == "up"
  def serving = up("storage")
  def client = up("coordinator") and not(f.abandoned)
  def request(kind, actor, key, ts, flag, attempt) = {
    kind: kind, actor: actor, epoch: f.epoch.get(actor), attempt: attempt,
    key: key, ts: ts, flag: flag, status: "request", secondaries: Set() }
  pure def response(m: Message, r: core::Evidence): Message = { ...m, status: r.kind, ts: r.ts, secondaries: r.secondaries }
  pure def evidence(m: Message): core::Evidence = { ...core::ev(m.status, 1, m.key, m.ts), secondaries: m.secondaries }
  def sendable(m) = m.attempt >= 0 and m.attempt < MAX_ATTEMPTS and
    not(f.sent.contains(m)) and (m.attempt == 0 or f.sent.exists(old =>
      old.kind == m.kind and old.actor == m.actor and old.epoch == m.epoch and
      old.key == m.key and old.attempt == m.attempt - 1))
  // Ordinary operations can run during recovery. TiKV specifically gates
  // async/1PC prewrite on max_ts synchronization (prewrite.rs check_max_ts_synced).
  def deliverable(m) = f.net.contains(m) and m.status == "request" and f.phase.get("storage") != "down"
  def receivable(m) = f.net.contains(m) and m.status != "request" and
    up(m.actor) and m.epoch == f.epoch.get(m.actor)
  def sent(m) = { ...f, net: f.net.union(Set(m)), sent: f.sent.union(Set(m)) }
  // A dead incarnation never receives another reply. Quotient those irrelevant
  // packet subsets away; old requests remain deliverable and may change storage.
  // Resolver/secondary commit replies and rollback replies have no receiving
  // action in this abstraction. Their only possible transition was drop, so
  // quotient their packet subsets away too; request effects still execute.
  def observedReply(m) = m.kind != "rollback" and (m.kind != "commit" or
    (m.actor == "coordinator" and m.key == 1))
  def replied(m, r) = if (m.epoch == f.epoch.get(m.actor) and observedReply(m))
    { ...f, net: f.net.union(Set(response(m, r))) } else f

  // Read-only views for directed schedules; protocol state remains owned by txn.
  val protocol = core::s
  pure def event(kind, t, k, n) = core::ev(kind, t, k, n)
  def prepared(k) = core::prepared(1, k)
  def committed(k) = core::committed(1, k)
  def readable(k) = core::canRead(k)
  def prewriteReceived(k) = core::replied(1, k)
  val allPrewritesReceived = core::allReplies(1)

  action init = all { core::init,
    f' = { phase: actors.mapBy(_ => "up"), epoch: actors.mapBy(_ => 0),
      crashes: actors.mapBy(_ => 0), net: Set(), sent: Set(), publishedReads: Set(), abandoned: false,
      synced: true, oneFallback: false, cached: false, terminalReplyValid: true, expired: 0, primaryCommitted: 0, acknowledged: 0, resolution: none },
  }
  action sendPrewrite(k, attempt) = {
    val m = request("prewrite", "coordinator", k, 0, core::s.mode.get(1) == "async", attempt)
    all { ENABLED.contains("prewrite"), client, not(core::failed(1)), KEY_DOMAIN.contains(k),
      PROTOCOL != "one" or f.oneFallback,
      not(core::replied(1, k)), sendable(m), core::s' = core::s, f' = sent(m) }
  }
  // Request identity survives delivery, duplication, and process restart. The
  // policy comparator is used only by explicit current-rule/candidate profiles.
  // State and reply come from the same storage operation; a terminal request
  // remains deliverable and returns its original result rather than disappearing.
  action applyPrewritePolicy(m, checkDurable, retry, cached, policy) = {
    val committed = core::committedTs(1, m.key)
    val op = core::prewriteOperationWithPolicy(1, m.key, m.flag, 0,
      retry, cached, policy, checkDurable)
    all { deliverable(m), m.kind == "prewrite", not(m.flag) or f.synced,
      core::s' = op.nextState,
      f' = { ...replied(m, op.reply), terminalReplyValid: f.terminalReplyValid and
        (committed == 0 or (op.reply.kind == (if (m.flag) "asyncAck" else "syncAck") and
          op.reply.ts == (if (m.flag) committed else 0))) },
    }
  }
  action applyPrewrite(m) = applyPrewritePolicy(m, true, m.attempt > 0, f.cached, "constraint")
  action sendOnePC(attempt) = {
    val m = request("onePC", "coordinator", 1, 0, false, attempt)
    all { ENABLED.contains("prewrite"), client, PROTOCOL == "one", not(f.oneFallback), sendable(m),
      core::s' = core::s, f' = sent(m) }
  }
  action applyOnePC(m) = {
    val committed = core::committed(1, 1)
    val prepared = core::dataKeys(1).forall(k => core::prepared(1, k))
    val n = if (committed) core::committedTs(1, 1)
      else core::maximum(core::dataKeys(1).map(k => core::minTs(1, k)))
    val fallback = not(committed) and (prepared or n > TS_LIMIT)
    all { deliverable(m), m.kind == "onePC", f.synced,
      if (not(committed) and not(core::conditionsHold(1))) all {
        core::onePC(1),
        f' = replied(m, core::ev("alreadyExists", 1, 1, 0)),
      } else all {
        if (committed or prepared) core::s' = core::s else core::onePC(1),
        f' = { ...replied(m, core::ev(if (fallback) "oneFallback" else "oneCommitted", 1, 1,
          if (fallback) 0 else n)), cached: f.cached or not(fallback) },
      },
    }
  }
  action receiveOnePC(m) = all {
    receivable(m), m.kind == "onePC", m.actor == "coordinator", client,
    Set("oneCommitted", "oneFallback", "alreadyExists").contains(m.status),
    core::s' = if (m.status == "alreadyExists") { ...core::s, received: core::s.received.union(Set(evidence(m))) } else if (m.status == "oneFallback") { ...core::s,
      received: core::s.received.union(KEY_DOMAIN.map(k => core::ev("syncAck", 1, k, 0))) }
      else core::clientResultState(1, "committed", m.ts),
    f' = if (m.status == "alreadyExists") f
      else if (m.status == "oneFallback") { ...f, oneFallback: true }
      else { ...f, acknowledged: m.ts },
  }
  action receivePrewrite(m) = all {
    receivable(m), m.actor == "coordinator", m.kind == "prewrite", client,
    Set("asyncAck", "syncAck", "alreadyExists").contains(m.status),
    core::s' = { ...core::s, received: core::s.received.union(Set(evidence(m))) }, f' = f,
  }
  // A timeout/status query can leave the caller uncertain; it cannot erase an
  // earlier definitive result. Unknown is a stutter for this safety observer.
  action returnUnknown = all { ENABLED.contains("outcome"), client,
    f.sent.exists(m => m.actor == "coordinator"),
    core::s' = core::clientResultState(1, "unknown", 0), f' = f }
  action returnFailure = all { ENABLED.contains("outcome"), client, core::returnFailure(1), f' = f }
  // The primary part of best-effort coordinator cleanup is sufficient to decide
  // this fault profile. It is distinct from resolver cleanup after an abort.
  action sendCleanup(attempt) = {
    val m = request("rollback", "coordinator", 1, 0, false, attempt)
    all { ENABLED.contains("cleanup"), client, core::failed(1), sendable(m),
      core::s' = core::s, f' = sent(m) }
  }
  action fallback = all { client, core::fallback(1), f' = f }
  action chooseCommit(n) = all {
    ENABLED.contains("commit"), client, up("tso"),
    core::s.candidate.get(1) == 0 or f.expired == core::s.candidate.get(1),
    core::requestCommit(1, n), f' = { ...f, expired: 0 },
  }
  action chooseAsync = all { ENABLED.contains("commit"), client, core::decideAsync(1), f' = f }
  action sendCommit(actor, k, attempt) = {
    val n = if (actor == "coordinator") core::s.candidate.get(1) else f.resolution.ts
    val m = request("commit", actor, k, n, false, attempt)
    all { ENABLED.contains("commit"), core::dataKeys(1).contains(k), n > 0, sendable(m),
      if (actor == "coordinator") client and
        (core::s.mode.get(1) == "async" or k == 1 or f.primaryCommitted == n)
      else actor == "resolver" and up("resolver") and f.resolution.kind == "commit",
      core::s' = core::s, f' = sent(m),
    }
  }
  action applyCommit(m) = all {
    deliverable(m), m.kind == "commit",
    if (core::committedTs(1, m.key) == m.ts) core::s' = core::s
      else core::commitRequest(1, m.key, m.ts),
    f' = { ...replied(m, core::ev("committed", 1, m.key, m.ts)), cached: true },
  }
  action rejectExpired(m) = all {
    deliverable(m), m.kind == "commit", m.key == 1,
    core::rejectExpired(1, m.ts), f' = replied(m, core::ev("expired", 1, 1, m.ts)),
  }
  action receiveCommit(m) = all {
    receivable(m), m.actor == "coordinator", m.kind == "commit", m.key == 1, client,
    m.ts == core::s.candidate.get(1), m.status == "committed" or m.status == "expired",
    core::s' = core::s,
    f' = if (m.status == "committed") { ...f, primaryCommitted: m.ts }
      else { ...f, expired: m.ts },
  }
  action acknowledge = all {
    client, not(core::failed(1)), core::s.candidate.get(1) > 0,
    core::s.mode.get(1) == "async" or f.primaryCommitted == core::s.candidate.get(1),
    core::s' = core::clientResultState(1, "committed", core::s.candidate.get(1)),
    f' = { ...f, acknowledged: core::s.candidate.get(1) },
  }
  action sendPrimary(attempt, force) = {
    val m = request("primary", "resolver", 1, 0, force, attempt)
    all { ENABLED.contains("recovery"), up("resolver"), sendable(m),
      not(force) or KEY_DOMAIN.exists(k => core::s.reports.get((1, k)).kind == "sync"),
      core::s' = core::s, f' = sent(m),
    }
  }
  action applyPrimary(m) = {
    val committed = core::committed(1, 1)
    val locked = core::prepared(1, 1) and core::s.locks.get(1).async and not(m.flag)
    val r = if (committed) core::ev("committed", 1, 1, core::committedTs(1, 1))
      else if (locked) core::primaryEvidence(1)
      else core::ev("aborted", 1, 1, 0)
    all { deliverable(m), m.kind == "primary",
      if (committed) core::queryCommitted(1)
      else if (locked) core::s' = core::s
      else core::abortPrimaryRequest(1, m.flag),
      f' = { ...replied(m, r), cached: f.cached or committed },
    }
  }
  action receivePrimary(m) = all {
    receivable(m), m.kind == "primary", m.actor == "resolver", f.resolution.kind == "none",
    Set("asyncPrimary", "committed", "aborted").contains(m.status),
    core::receivePrimaryEvidence(1, evidence(m)),
    f' = if (m.status == "asyncPrimary") f else { ...f,
      resolution: core::ev(if (m.status == "committed") "commit" else "aborted", 1, 1, m.ts) },
  }
  action sendSecondary(k, attempt) = {
    val m = request("secondary", "resolver", k, 0, false, attempt)
    all { ENABLED.contains("recovery"), up("resolver"), core::s.observedPrimary.get(1).secondaries.contains(k), k != 1,
      core::s.observedPrimary.get(1).kind == "asyncPrimary", f.resolution.kind == "none", sendable(m),
      core::s' = core::s, f' = sent(m),
    }
  }
  action applySecondary(m) = all {
    deliverable(m), m.kind == "secondary", core::checkSecondaryRequest(1, m.key),
    f' = replied(m, core::secondaryEvidence(1, m.key)),
  }
  action receiveSecondary(m) = all {
    receivable(m), m.kind == "secondary", m.actor == "resolver", f.resolution.kind == "none",
    core::s.observedPrimary.get(1).kind == "asyncPrimary",
    core::receiveSecondaryEvidence(1, m.key, evidence(m)), f' = f,
  }
  action recoverAsync = all {
    up("resolver"), core::s.observedPrimary.get(1).kind == "asyncPrimary", f.resolution.kind == "none",
    core::asyncRecoveryReady(1),
    if (core::asyncRecoveryEvidence(1).kind == "commit") core::recoverAsync(1)
      else core::s' = core::s,
    f' = { ...f, resolution: core::asyncRecoveryEvidence(1) },
  }
  action sendRollback(k, attempt) = {
    val m = request("rollback", "resolver", k, 0, false, attempt)
    all { up("resolver"), f.resolution.kind == "aborted", core::dataKeys(1).contains(k), sendable(m),
      core::s' = core::s, f' = sent(m) }
  }
  action applyRollback(m) = all {
    deliverable(m), m.kind == "rollback", core::rollbackRequest(1, m.key),
    f' = replied(m, core::ev("rolledBack", 1, m.key, 0)),
  }
  action drop(m) = all { f.net.contains(m), core::s' = core::s,
    f' = { ...f, net: f.net.exclude(Set(m)) } }

  // Every storage command is already an atomic durable MVCC operation. Crash
  // discards volatile timestamp knowledge, not the transaction's durable state.
  action crash(actor) = all {
    FAULT_ACTORS.contains(actor), f.phase.get(actor) != "down", f.crashes.get(actor) < MAX_CRASHES,
    core::s' = if (actor == "storage") { ...core::s, maxRead: KEY_DOMAIN.mapBy(_ => 0) } // MUTATION: durable storage survives crash
      else if (actor == "coordinator") { ...core::s, received: Set(), candidate: Map(1 -> 0) }
      else if (actor == "resolver") { ...core::s, observedPrimary: Map(1 -> none),
        reports: tuples(Set(1), KEY_DOMAIN).mapBy(tk => core::ev("none", tk._1, tk._2, 0)) }
      else core::s,
    f' = { ...f, phase: f.phase.set(actor, "down"), epoch: f.epoch.set(actor, f.epoch.get(actor) + 1),
      crashes: f.crashes.set(actor, f.crashes.get(actor) + 1),
      net: f.net.filter(m => m.status == "request" or m.actor != actor),
      sent: f.sent.filter(m => m.actor != actor),
      abandoned: f.abandoned or actor == "coordinator",
      synced: f.synced and actor != "storage",
      cached: f.cached and actor != "storage",
      publishedReads: if (actor == "storage") Set() else f.publishedReads,
      expired: if (actor == "coordinator") 0 else f.expired,
      primaryCommitted: if (actor == "coordinator") 0 else f.primaryCommitted,
      resolution: if (actor == "resolver") none else f.resolution },
  }
  action restart(actor) = all { f.phase.get(actor) == "down", core::s' = core::s,
    f' = { ...f, phase: f.phase.set(actor, "recovering") } }
  action synchronizeStorage = all {
    f.phase.get("storage") == "recovering", up("tso"),
    core::s' = { ...core::s, maxRead: KEY_DOMAIN.mapBy(k => core::max2(core::s.maxRead.get(k), core::s.clock)) }, // MUTATION: synchronize max timestamp
    f' = { ...f, synced: true },
  }
  action ready(actor) = all {
    f.phase.get(actor) == "recovering", actor != "storage" or f.synced, // MUTATION: restart timestamp synchronization
    core::s' = core::s, f' = { ...f, phase: f.phase.set(actor, "up") },
  }
  action openSnapshot = all { ENABLED.contains("read"), client, up("tso"), core::openSnapshot, f' = f }
  action sendRead(k, attempt) = {
    val m = request("read", "coordinator", k, READ_TIMESTAMP, false, attempt)
    all { ENABLED.contains("read"), client, core::s.snapshot, KEY_DOMAIN.contains(k), sendable(m),
      core::s' = core::s, f' = sent(m) }
  }
  // Publication happens before inspection; contracts.qnt refines the internal
  // lock/timestamp critical section. Only delivered values enter read history.
  action publishRead(m) = all {
    deliverable(m), m.kind == "read", core::announceRead(m.key),
    f' = { ...f, publishedReads: f.publishedReads.union(Set(m)) },
  }
  action applyRead(m) = all {
    deliverable(m), m.kind == "read", f.publishedReads.contains(m), core::canRead(m.key),
    core::s' = core::s, f' = replied(m, core::ev("value", 1, m.key, core::visible(m.key))),
  }
  action receiveRead(m) = all {
    receivable(m), m.kind == "read", m.status == "value", client,
    core::s' = { ...core::s, reads: core::s.reads.union(Set((m.key, m.ts))) }, f' = f,
  }

  // Dispatch using guards already required by every handler. This is the same
  // transition relation without constructing unrelated storage plans per packet.
  action processMessagePolicy(m, checkDurable, policy) =
    if (m.status == "request") {
      if (m.kind == "prewrite") applyPrewritePolicy(m, checkDurable, m.attempt > 0, f.cached, policy)
      else if (m.kind == "onePC") applyOnePC(m)
      else if (m.kind == "commit") any { applyCommit(m), rejectExpired(m) }
      else if (m.kind == "primary") applyPrimary(m)
      else if (m.kind == "secondary") applySecondary(m)
      else if (m.kind == "rollback") applyRollback(m)
      else if (m.kind == "read") any { publishRead(m), applyRead(m) }
      else all { false, core::s' = core::s, f' = f }
    } else {
      if (m.kind == "prewrite") receivePrewrite(m)
      else if (m.kind == "onePC") receiveOnePC(m)
      else if (m.kind == "commit") receiveCommit(m)
      else if (m.kind == "primary") receivePrimary(m)
      else if (m.kind == "secondary") receiveSecondary(m)
      else if (m.kind == "read") receiveRead(m)
      else all { false, core::s' = core::s, f' = f }
    }

  // Scope each nondeterministic choice to the actions that use it. Taking a
  // Cartesian product around the whole step repeats unrelated successors.
  action stepWithPrewritePolicy(checkDurable, policy) = any {
    { nondet k = KEY_DOMAIN.oneOf()
      nondet attempt = 0.to(MAX_ATTEMPTS - 1).oneOf()
      any { sendPrewrite(k, attempt), sendSecondary(k, attempt), sendRollback(k, attempt), sendRead(k, attempt) } },
    { nondet actor = Set("coordinator", "resolver").oneOf()
      nondet k = KEY_DOMAIN.oneOf()
      nondet attempt = 0.to(MAX_ATTEMPTS - 1).oneOf()
      sendCommit(actor, k, attempt) },
    { nondet attempt = 0.to(MAX_ATTEMPTS - 1).oneOf()
      any { sendOnePC(attempt), sendPrimary(attempt, false), sendPrimary(attempt, true), sendCleanup(attempt) } },
    { nondet n = 1.to(TS_BOUND).oneOf()
      chooseCommit(n) },
    { nondet actor = actors.oneOf()
      any { crash(actor), restart(actor), ready(actor) } },
    returnUnknown, returnFailure, chooseAsync, fallback, acknowledge, recoverAsync, synchronizeStorage, openSnapshot,
    { nondet m = f.net.oneOf()
      any { processMessagePolicy(m, checkDurable, policy), drop(m) } },
  }
  action step = stepWithPrewritePolicy(true, "constraint")
  val failureAtomic = core::failureAtomic
  val clientResultsConsistent = core::clientResultsConsistent
  val clientStorageConsistent = core::clientStorageConsistent
  val checkCommitValid = core::checkCommitValid
  val acknowledgedDurable = (f.acknowledged > 0).implies(core::s.decisions.contains((1, f.acknowledged)))
  val stableTerminalReplies = f.terminalReplyValid
  val safety = core::safety and acknowledgedDurable and stableTerminalReplies
}
