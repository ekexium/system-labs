// Transaction safety. Atomic per-key MVCC commands depend on contracts.qnt.
// t is start_ts; values are writer IDs, with 0 the initial version.
module txn {
  const TXNS: Set[int]
  const KEYS: Set[int]
  const PRIMARY: int -> int
  const MUTATIONS: int -> Set[int]
  // Sparse operation overrides: legacy instances explicitly bind an empty map
  // and retain Put semantics. Only Put and CheckNotExists are modeled here.
  const OP_TYPES: (int, int) -> str
  const INITIAL_PRESENT: Set[int]
  const ALLOW_CHECK_ASYNC: bool
  const MODE: int -> str
  const PESS: Set[int]
  const SAME_REGION: bool
  const READ_TS: int
  const LIMIT: int
  const MAX_TS: int

  assume validConfig = all {
    TXNS.size() > 0, TXNS.forall(t => t > 0 and t < MAX_TS),
    PRIMARY.keys() == TXNS, MUTATIONS.keys() == TXNS, MODE.keys() == TXNS,
    PESS.subseteq(TXNS), KEYS.size() > 0,
    TXNS.forall(t => MUTATIONS.get(t).contains(PRIMARY.get(t)) and MUTATIONS.get(t).subseteq(KEYS)
      and Set("2pc", "async", "one").contains(MODE.get(t))),
    INITIAL_PRESENT.subseteq(KEYS),
    OP_TYPES.keys().forall(tk => TXNS.contains(tk._1) and MUTATIONS.get(tk._1).contains(tk._2)
      and Set("put", "checkNotExists").contains(OP_TYPES.get(tk))
      and (OP_TYPES.get(tk) == "checkNotExists").implies(not(PESS.contains(tk._1)))),
    TXNS.forall(t => not(OP_TYPES.keys().contains((t, PRIMARY.get(t)))) or
      OP_TYPES.get((t, PRIMARY.get(t))) == "put"),
    // Existing values are fixed background data, not active writers in this
    // profile. Their presence is observed by checks, never guessed from value 0.
    TXNS.forall(t => INITIAL_PRESENT.intersect(MUTATIONS.get(t)).forall(k =>
      OP_TYPES.keys().contains((t, k)) and OP_TYPES.get((t, k)) == "checkNotExists")),
    READ_TS >= 0, READ_TS <= MAX_TS, LIMIT > 0,
  }

  // State: durable MVCC records, actor observations, and property-only history.
  type Lock = { owner: int, phase: str, min: int, fu: int, async: bool, secondaries: Set[int] }
  type Evidence = { kind: str, t: int, k: int, ts: int, secondaries: Set[int] }
  // Exact compact summary of classified transaction-result observations.
  // Unknown adds no restriction. A contradiction is remembered permanently.
  type ClientOutcome = { commit: int, aborted: bool, compatible: bool }
  type State = {
    locks: int -> Lock,
    writes: Set[(int, int, int)], rollback: Set[(int, int)],
    // wire is available for delivery, not an observer's knowledge.
    // Prewrite replies need separate receipt: a lost fallback reply must not
    // prevent the client accepting a different retry reply (TiKV #9884).
    wire: Set[Evidence], received: Set[Evidence], mode: int -> str, candidate: int -> int,
    // One recovery attempt gathers independently timed observations.
    reports: (int, int) -> Evidence,
    // A resolver uses the primary reply it received, not a live global lock.
    observedPrimary: int -> Evidence,
    clock: int, maxRead: int -> int, snapshot: bool, reads: Set[(int, int)],
    // Ghost history: properties only; no protocol guard reads this field.
    decisions: Set[(int, int)], clientResults: int -> ClientOutcome,
  }
  var s: State

  // Predicates and timestamp/lock helpers.
  pure val empty: Lock = { owner: 0, phase: "none", min: 0, fu: 0, async: false, secondaries: Set() }
  pure def ev(kind: str, t: int, k: int, ts: int): Evidence = { kind: kind, t: t, k: k, ts: ts, secondaries: Set() }
  pure val noClientResult: ClientOutcome = { commit: 0, aborted: false, compatible: true }
  pure def max2(a, b) = if (a > b) a else b
  pure def maximum(xs) = xs.fold(0, (a, b) => max2(a, b))
  def p(t) = if (TXNS.contains(t)) PRIMARY.get(t) else 0
  def participants(t) = MUTATIONS.get(t)
  def operation(t, k) = if (OP_TYPES.keys().contains((t, k))) OP_TYPES.get((t, k)) else "put"
  def dataKeys(t) = participants(t).filter(k => operation(t, k) == "put")
  def checkKeys(t) = participants(t).exclude(dataKeys(t))
  def asyncEligible(t) = ALLOW_CHECK_ASYNC or checkKeys(t) == Set()
  def requestedMode(t) = if (MODE.get(t) == "async" and not(asyncEligible(t))) "2pc" else MODE.get(t)
  def initialAsync(t) = asyncEligible(t) and (MODE.get(t) == "async" or (MODE.get(t) == "one" and not(SAME_REGION)))
  def asyncSecondaries(t) = dataKeys(t).exclude(Set(p(t)))
  val returnedCommits = TXNS.filter(t => s.clientResults.get(t).commit > 0)
    .map(t => (t, s.clientResults.get(t).commit))
  // Observation only: callers classify txn outcomes, not arbitrary RPC errors.
  // This function never reads protocol/storage state to accept a report.
  def clientResultState(t: int, kind: str, n: int): State = {
    val previous = s.clientResults.get(t)
    val compatible = if (kind == "committed") n > 0 and not(previous.aborted)
        and (previous.commit == 0 or previous.commit == n)
      else if (kind == "aborted") previous.commit == 0
      else kind == "unknown"
    { ...s, clientResults: s.clientResults.set(t, {
      commit: if (kind == "committed" and previous.commit == 0) n else previous.commit,
      aborted: previous.aborted or kind == "aborted",
      compatible: previous.compatible and compatible }) }
  }
  def failed(t) = s.received.exists(m => m.t == t and m.kind == "alreadyExists")
  def existsAt(k, ts) = INITIAL_PRESENT.contains(k) or s.writes.exists(w => w._2 == k and w._3 <= ts)
  // Logical operation validity is independent of response receipt and recovery.
  def conditionsHold(t) = checkKeys(t).forall(k => not(existsAt(k, t)))
  def own(t, k) = s.locks.get(k).owner == t
  def prepared(t, k) = own(t, k) and s.locks.get(k).phase == "prewrite"
  def committed(t, k) = s.writes.exists(w => w._1 == t and w._2 == k)
  def committedTs(t, k) = maximum(s.writes.filter(w => w._1 == t and w._2 == k).map(w => w._3))
  def latest(k) = maximum(s.writes.filter(w => w._2 == k).map(w => w._3))
  // Positive checks fuse delivery and consumption. Prewrite receipt is separate
  // because absence of a received fallback reply affects a later decision.
  def has(kind, t, k, ts) = s.wire.contains(ev(kind, t, k, ts))
  def replied(t, k) = s.received.exists(m => m.t == t and m.k == k and
    (m.kind == "asyncAck" or m.kind == "syncAck"))
  def allReplies(t) = participants(t).forall(k => replied(t, k))
  def minTs(t, k) = max2(max2(t + 1, s.maxRead.get(k) + 1), s.locks.get(k).fu + 1)
  def unlock(t, k) = if (own(t, k)) s.locks.set(k, empty) else s.locks
  def fallbackKnown(t) = s.received.exists(m => m.t == t and m.kind == "syncAck")
  // Either observer may initiate a ForceSyncCommit request from its own
  // evidence. Resolver observations are never coordinator prewrite replies.
  def forceSyncKnown(t) = fallbackKnown(t) or
    participants(t).exists(k => s.reports.get((t, k)).kind == "sync")
  def eligible(t, k) = all {
    not(s.rollback.contains((t, k))), // MUTATION: rollback fence
    not(committed(t, k)),
    (s.locks.get(k).owner == 0 or own(t, k)),
    not(prepared(t, k)),
    if (PESS.contains(t)) own(t, k) and s.locks.get(k).phase == "pessimistic"
      else latest(k) <= t,
  }

  // Initialization and pessimistic locking.
  val initialState = {
    locks: KEYS.mapBy(_ => empty), writes: Set(), rollback: Set(), wire: Set(), received: Set(),
    mode: TXNS.mapBy(t => requestedMode(t)), candidate: TXNS.mapBy(_ => 0),
    reports: tuples(TXNS, KEYS).mapBy(tk => ev("none", tk._1, tk._2, 0)),
    observedPrimary: TXNS.mapBy(t => ev("none", t, p(t), 0)),
    clock: maximum(TXNS), maxRead: KEYS.mapBy(_ => maximum(TXNS)),
    snapshot: false, reads: Set(), decisions: Set(), clientResults: TXNS.mapBy(_ => noClientResult),
  }
  action init = s' = initialState

  // for_update_ts validates the visible version. Epochs and lost locks are local.
  action acquire(t, k, n) = all {
    PESS.contains(t), participants(t).contains(k), n >= t, n <= MAX_TS,
    s.locks.get(k).owner == 0, latest(k) <= n,
    not(committed(t, k)), not(s.rollback.contains((t, k))),
    s' = { ...s, clock: max2(s.clock, n),
      locks: s.locks.set(k, { owner: t, phase: "pessimistic", min: 0, fu: n, async: false, secondaries: Set() }) },
  }
  // Pessimistic expiration/statement rollback unlocks without deciding the txn.
  // It cannot remove a prewrite lock; stale epochs are checked in contracts.qnt.
  action unlockPessimistic(t, k) = all {
    own(t, k), s.locks.get(k).phase == "pessimistic",
    s' = { ...s, locks: s.locks.set(k, empty) },
  }

  // Prewrite storage operations and retry replies.
  def prewriteState(t, k, requestedAsync) = prewriteStateWithMin(t, k, requestedAsync, 0)
  def prewriteStateWithMin(t, k, requestedAsync, requestMin) = {
    val n = max2(minTs(t, k), requestMin)
    val a = requestedAsync and n <= LIMIT
    { ...s, locks: s.locks.set(k, { owner: t, phase: "prewrite", min: n,
        fu: s.locks.get(k).fu, async: a,
        secondaries: if (a and k == p(t)) asyncSecondaries(t) else Set() }),
      wire: s.wire.union(Set(ev(if (a) "asyncAck" else "syncAck", t, k, if (a) n else 0))) }
  }
  def canPrepare(t, k) = participants(t).contains(k) and s.mode.get(t) != "one" and not(failed(t))
    and eligible(t, k) and (operation(t, k) == "checkNotExists" or minTs(t, k) <= MAX_TS)
  // DESIGN CANDIDATE: exact per-key durable terminal records dominate every
  // prewrite request, including a delayed initial SKIP request after cache loss.
  // Lookup and an optional removal of this transaction's stale lock are one
  // atomic durable command. A foreign lock and all MVCC records are preserved.
  // Cache/retry/policy affect only the explicitly selected current-rule branch;
  // the candidate's result does not depend on these performance hints.
  def prewriteOperation(t, k, requestedAsync, requestMin) =
    prewriteOperationWithPolicy(t, k, requestedAsync, requestMin, false, false, "constraint", true)
  def prewriteOperationWithPolicy(t, k, requestedAsync, requestMin, retry, cached, policy, checkDurable) = {
    val c = committedTs(t, k)
    val rolledBack = s.rollback.contains((t, k))
    val n = max2(minTs(t, k), requestMin)
    // This comparator opens ONLY the observed post-commit initial SKIP hole.
    // Nonterminal optimistic/pessimistic eligibility is unchanged. An async
    // timestamp exceeding the request limit takes the existing durable-record
    // error fallback and masks the hole in the current implementation.
    val resurrect = not(checkDurable) and c > 0 and not(rolledBack) and
      not(retry) and not(cached) and policy == "skip" and s.locks.get(k).owner == 0 and
      n <= MAX_TS and (not(requestedAsync) or n <= LIMIT)
    if (operation(t, k) == "checkNotExists") {
      val reply = if (rolledBack or not(eligible(t, k))) ev("rejected", t, k, 0)
        else if (existsAt(k, t)) ev("alreadyExists", t, k, 0)
        else ev(if (requestedAsync) "asyncAck" else "syncAck", t, k,
          if (requestedAsync) max2(t + 1, requestMin) else 0)
      { nextState: { ...s, wire: s.wire.union(Set(reply)),
          // CheckNotExists publishes its read timestamp, but persists no lock,
          // value, or rollback proof. Background initial values never change.
          maxRead: if (reply.kind == "asyncAck" or reply.kind == "syncAck")
            s.maxRead.set(k, max2(s.maxRead.get(k), t)) else s.maxRead }, reply: reply }
    } else if (not(checkDurable) and prepared(t, k)) prewriteExistingOperation(t, k, requestedAsync)
    else if (resurrect) prewriteFreshOperation(t, k, requestedAsync, requestMin)
    else if (c > 0) {
      // min_commit_ts carries the existing commit timestamp for async requests;
      // ordinary prewrite has min_commit_ts=0. Never recompute c from requestMin.
      val r = ev(if (requestedAsync) "asyncAck" else "syncAck", t, k,
        if (requestedAsync) c else 0)
      { nextState: { ...s, locks: unlock(t, k), wire: s.wire.union(Set(r)) }, reply: r }
    } else if (rolledBack) {
      val r = ev("rejected", t, k, 0)
      { nextState: { ...s, locks: unlock(t, k) }, reply: r }
    } else if (prepared(t, k)) prewriteExistingOperation(t, k, requestedAsync)
    else if (eligible(t, k) and n <= MAX_TS) prewriteFreshOperation(t, k, requestedAsync, requestMin)
    else { nextState: s, reply: ev("rejected", t, k, 0) }
  }
  def prewriteFreshOperation(t, k, requestedAsync, requestMin) = {
    val updated = prewriteStateWithMin(t, k, requestedAsync, requestMin)
    val lock = updated.locks.get(k)
    { nextState: updated, reply: ev(if (lock.async) "asyncAck" else "syncAck", t, k,
      if (lock.async) lock.min else 0) }
  }
  def prewriteExistingOperation(t, k, requestedAsync) = {
    val r = retryReplyForRequest(t, k, requestedAsync)
    { nextState: { ...s, wire: s.wire.union(Set(r)) }, reply: r }
  }
  // Server operation: a delivered request remains executable after commit or
  // rollback and returns its outcome. It is not hidden by a freshness guard.
  action prewriteRequest(t, k, requestedAsync) = prewriteRequestWithMin(t, k, requestedAsync, 0)
  action prewriteRequestWithMin(t, k, requestedAsync, requestMin) = all {
    participants(t).contains(k),
    s' = prewriteOperation(t, k, requestedAsync, requestMin).nextState,
  }
  // An already sent request retains its async flag even after client fallback.
  action prewrite(t, k) = all {
    canPrepare(t, k),
    s' = if (operation(t, k) == "put") prewriteState(t, k, initialAsync(t))
      else prewriteOperation(t, k, initialAsync(t), 0).nextState,
  }
  // New requests constructed after fallback can instead use ordinary prewrite.
  action prewriteSync(t, k) = all {
    canPrepare(t, k), s.mode.get(t) == "2pc", MODE.get(t) != "2pc", fallbackKnown(t),
    s' = prewriteOperation(t, k, false, 0).nextState,
  }
  // Retry uses the persisted async flag, not the request's desired mode.
  action retryPrewrite(t, k) = all {
    prepared(t, k),
    s' = { ...s, wire: s.wire.union(Set(retryReply(t, k))) },
  }
  def retryReplyForRequest(t, k, requestedAsync) = {
    val n = if (s.locks.get(k).async) s.locks.get(k).min else 0 // HISTORY: tikv-9884
    ev(if (requestedAsync and n > 0) "asyncAck" else "syncAck", t, k,
      if (requestedAsync) n else 0)
  }
  def retryReply(t, k) = retryReplyForRequest(t, k, initialAsync(t))
  // Coordinator: receive evidence, choose a mode and a commit timestamp.
  // Choosing no receive models a delayed/lost response, even after persistence.
  // Repeated identical replies need no packet ID: they carry identical evidence.
  action receivePrewrite(t, k) = {
    nondet reply = s.wire.filter(m => m.t == t and m.k == k and
      Set("asyncAck", "syncAck", "alreadyExists").contains(m.kind)).oneOf()
    s' = { ...s, received: s.received.union(Set(reply)) }
  }
  // Client fallback does not change the flags on already persisted locks.
  action fallback(t) = all {
    s.mode.get(t) == "async", fallbackKnown(t),
    s' = { ...s, mode: s.mode.set(t, "2pc") },
  }
  action splitFallback(t) = all {
    s.mode.get(t) == "one", not(SAME_REGION),
    s' = { ...s, mode: s.mode.set(t, if (asyncEligible(t)) "async" else "2pc") },
  }
  // All mutations in a 1PC request share one atomic Region batch.
  action onePC(t) = onePCWithMin(t, 0)
  action onePCWithMin(t, requestMin) = {
    val n = max2(maximum(dataKeys(t).map(k => minTs(t, k))), requestMin)
    all {
      s.mode.get(t) == "one", SAME_REGION, participants(t).forall(k => eligible(t, k)), n <= MAX_TS,
      if (not(conditionsHold(t)))
        s' = { ...s, wire: s.wire.union(checkKeys(t).filter(k => existsAt(k, t)).map(k => ev("alreadyExists", t, k, 0))) }
      else if (n <= LIMIT)
        s' = { ...s,
          locks: KEYS.mapBy(k => if (participants(t).contains(k)) empty else s.locks.get(k)),
          writes: s.writes.union(dataKeys(t).map(k => (t, k, n))), // MUTATION: 1PC atomic batch
          decisions: s.decisions.union(Set((t, n))),
          wire: s.wire.union(Set(ev("committed", t, p(t), n))) }
      else
        s' = { ...s, mode: s.mode.set(t, "2pc"),
          locks: KEYS.mapBy(k => if (dataKeys(t).contains(k))
            { owner: t, phase: "prewrite", min: n, fu: s.locks.get(k).fu, async: false, secondaries: Set() }
            else s.locks.get(k)),
          wire: s.wire.union(participants(t).map(k => ev("syncAck", t, k, 0))) },
    }
  }
  // Fresh TSO follows all prewrite replies. A pushed bound can require retry.
  action requestCommit(t, n) = all {
    s.mode.get(t) == "2pc", allReplies(t), // MUTATION: prepare barrier
    not(failed(t)),
    s.candidate.get(t) == 0 or has("expired", t, p(t), s.candidate.get(t)),
    n > s.clock, n <= MAX_TS,
    s' = { ...s, clock: n, candidate: s.candidate.set(t, n),
      wire: s.wire.union(Set(ev("commit", t, p(t), n))) },
  }
  // A new commit timestamp needs an explicit CommitTsExpired reply. An unknown
  // result is retried with the original timestamp, already present in wire.
  action rejectExpired(t, n) = all {
    has("commit", t, p(t), n), prepared(t, p(t)), n < s.locks.get(p(t)).min,
    s' = { ...s, wire: s.wire.union(Set(ev("expired", t, p(t), n))) },
  }
  action decideAsync(t) = {
    val acks = s.received.filter(m => m.t == t and m.kind == "asyncAck")
    val n = maximum(acks.map(m => m.ts)) // MUTATION: all participant bounds
    all {
      s.mode.get(t) == "async", s.candidate.get(t) == 0, not(failed(t)),
      participants(t).forall(k => acks.exists(m => m.k == k)), not(fallbackKnown(t)),
      s' = { ...s, candidate: s.candidate.set(t, n),
        decisions: s.decisions.union(Set((t, n))),
        wire: s.wire.union(dataKeys(t).map(k => ev("commit", t, k, n))) },
    }
  }
  action commit(t, k, n) = all { has("commit", t, k, n), commitRequest(t, k, n) }
  action commitRequest(t, k, n) = all {
    dataKeys(t).contains(k), prepared(t, k),
    n >= s.locks.get(k).min, // MUTATION: commit timestamp validation
    n > t,
    s' = { ...s, locks: s.locks.set(k, empty), writes: s.writes.union(Set((t, k, n))),
      decisions: if (k == p(t)) s.decisions.union(Set((t, n))) else s.decisions },
  }
  action queryCommitted(t) = all {
    committed(t, p(t)),
    s' = { ...s, wire: s.wire.union(Set(ev("committed", t, p(t), committedTs(t, p(t))))) },
  }
  action abortPrimary(t) = abortPrimaryRequest(t, forceSyncKnown(t))
  action abortPrimaryRequest(t, forceSync) = all {
    not(committed(t, p(t))),
    not(own(t, p(t)) and s.locks.get(p(t)).phase == "pessimistic"),
    not(prepared(t, p(t)) and s.locks.get(p(t)).async) or forceSync, // MUTATION: async recovery
    s' = { ...s, locks: unlock(t, p(t)),
      rollback: s.rollback.union(Set((t, p(t)))), // MUTATION: durable status
      wire: s.wire.union(Set(ev("aborted", t, p(t), 0))) },
  }
  action resolve(t, k, n) = all {
    dataKeys(t).contains(k), k != p(t), has("committed", t, p(t), n), // MUTATION: primary first
    s' = { ...s, wire: s.wire.union(Set(ev("commit", t, k, n))) },
  }
  action rollback(t, k) = all { has("aborted", t, p(t), 0), rollbackRequest(t, k) }
  action rollbackRequest(t, k) = all {
    participants(t).contains(k), not(committed(t, k)),
    s' = { ...s, locks: unlock(t, k), rollback: s.rollback.union(Set((t, k))) },
  }
  // Resolver: act on received primary and secondary evidence.
  def primaryEvidence(t) =
    if (committed(t, p(t))) ev("committed", t, p(t), committedTs(t, p(t)))
    else if (prepared(t, p(t))) {
      ...ev(if (s.locks.get(p(t)).async) "asyncPrimary" else "syncPrimary", t, p(t), s.locks.get(p(t)).min),
      secondaries: s.locks.get(p(t)).secondaries }
    else if (s.rollback.contains((t, p(t)))) ev("aborted", t, p(t), 0)
    else ev("none", t, p(t), 0)
  action receivePrimaryEvidence(t, reply) = all {
    reply.t == t, reply.k == p(t),
    s' = { ...s, observedPrimary: s.observedPrimary.set(t, reply) },
  }
  action receiveSecondaryEvidence(t, k, reply) = all {
    participants(t).contains(k), k != p(t), reply.t == t, reply.k == k,
    s' = { ...s, reports: s.reports.set((t, k), reply) },
  }
  // Legacy protocol instances fuse the first primary observation with the next
  // recovery step. faults.qnt sends and delivers the primary reply explicitly.
  def recoveryPrimary(t) = if (s.observedPrimary.get(t).kind == "none") primaryEvidence(t)
    else s.observedPrimary.get(t)
  def secondaryEvidence(t, k) = {
    val l = s.locks.get(k)
    if (committed(t, k)) ev("committed", t, k, committedTs(t, k))
      else if (prepared(t, k) and l.async) ev("locked", t, k, l.min)
      else if (prepared(t, k)) ev("sync", t, k, 0)
      else ev("aborted", t, k, 0)
  }
  // Local storage effect is separate from delivery of the resolver's reply.
  def secondaryStorageState(t, k) = {
    val r = secondaryEvidence(t, k)
    { ...s, locks: if (r.kind == "aborted") unlock(t, k) else s.locks,
      rollback: if (r.kind == "aborted") s.rollback.union(Set((t, k))) else s.rollback }
  }
  action checkSecondaryRequest(t, k) = all {
    participants(t).contains(k), k != p(t),
    s' = secondaryStorageState(t, k),
  }
  // Missing secondary is fenced before its "aborted" report becomes observable.
  action checkSecondary(t, k) = {
    val r = secondaryEvidence(t, k)
    val primary = recoveryPrimary(t)
    all {
      primary.secondaries.contains(k), k != p(t), primary.kind == "asyncPrimary",
      s.reports.get((t, k)).kind == "none",
      s' = { ...secondaryStorageState(t, k), reports: s.reports.set((t, k), r),
        observedPrimary: s.observedPrimary.set(t, primary) },
    }
  }
  def recoveryKeys(t) = recoveryPrimary(t).secondaries
  def asyncRecoveryEvidence(t) = {
    val rs = recoveryKeys(t).map(k => s.reports.get((t, k)))
    val cs = rs.filter(r => r.kind == "committed").map(r => r.ts)
    val abort = rs.exists(r => r.kind == "aborted")
    val n = if (cs.size() > 0) maximum(cs)
      else maximum(rs.map(r => r.ts).union(Set(recoveryPrimary(t).ts)))
    ev(if (abort) "aborted" else "commit", t, p(t), if (abort) 0 else n)
  }
  def asyncRecoveryReady(t) = recoveryPrimary(t).kind == "asyncPrimary" and
    recoveryKeys(t).forall(k =>
      Set("locked", "committed", "aborted").contains(s.reports.get((t, k)).kind))
  action recoverAsync(t) = {
    val reply = asyncRecoveryEvidence(t)
    all {
      asyncRecoveryReady(t),
      if (reply.kind == "aborted")
        s' = { ...s, wire: s.wire.union(Set(ev("aborted", t, p(t), 0))),
          observedPrimary: s.observedPrimary.set(t, recoveryPrimary(t)),
          locks: unlock(t, p(t)), rollback: s.rollback.union(Set((t, p(t)))) }
      else
        s' = { ...s, decisions: s.decisions.union(Set((t, reply.ts))),
          observedPrimary: s.observedPrimary.set(t, recoveryPrimary(t)),
          wire: s.wire.union(recoveryKeys(t).union(Set(p(t))).map(k => ev("commit", t, k, reply.ts))) },
    }
  }
  action openSnapshot = all {
    READ_TS > s.clock, READ_TS <= MAX_TS, not(s.snapshot),
    s' = { ...s, snapshot: true, clock: READ_TS },
  }
  // Publication vs lock visibility is refined separately by readBarrier.
  action announceReadAt(k, ts) = s' = { ...s, maxRead: s.maxRead.set(k, max2(s.maxRead.get(k), ts)) }
  action announceRead(k) = all { s.snapshot, announceReadAt(k, READ_TS) }
  action pushMin(t) = pushMinRequest(t, forceSyncKnown(t))
  action pushMinRequest(t, forceSync) = all {
    s.snapshot, prepared(t, p(t)),
    not(s.locks.get(p(t)).async) or forceSync, READ_TS + 1 <= MAX_TS,
    s' = { ...s, locks: s.locks.set(p(t), { ...s.locks.get(p(t)),
        min: max2(s.locks.get(p(t)).min, READ_TS + 1) }),
      wire: s.wire.union(Set(ev("bypass", t, p(t), READ_TS))) },
  }
  def visibleAt(k, ts) = {
    val ws = s.writes.filter(w => w._2 == k and w._3 <= ts)
    val n = maximum(ws.map(w => w._3))
    maximum(ws.filter(w => w._3 == n).map(w => w._1))
  }
  def visible(k) = visibleAt(k, READ_TS)
  def expectedAt(k, ts) = {
    val ds = s.decisions.filter(d => dataKeys(d._1).contains(k) and d._2 <= ts)
    val n = maximum(ds.map(d => d._2))
    maximum(ds.filter(d => d._2 == n).map(d => d._1))
  }
  def expected(k) = expectedAt(k, READ_TS)
  def readAllowedAt(k, ts) = {
    val l = s.locks.get(k)
    all {
      s.maxRead.get(k) >= ts,
      l.phase != "prewrite" or l.owner > ts or l.min > ts or
        has("bypass", l.owner, p(l.owner), ts),
    }
  }
  def canRead(k) = s.snapshot and readAllowedAt(k, READ_TS)
  action read(k) = all { canRead(k), s' = { ...s, reads: s.reads.union(Set((k, visible(k)))) } }
  action returnFailure(t) = all { failed(t),
    s' = clientResultState(t, "aborted", 0) }
  action step = {
    nondet t = TXNS.oneOf()
    nondet k = KEYS.oneOf()
    nondet n = 1.to(MAX_TS).oneOf()
    any {
      acquire(t, k, n), unlockPessimistic(t, k), prewrite(t, k), prewriteSync(t, k), retryPrewrite(t, k), receivePrewrite(t, k), fallback(t),
      returnFailure(t), splitFallback(t), onePC(t), requestCommit(t, n), rejectExpired(t, n), decideAsync(t), commit(t, k, n),
      queryCommitted(t), abortPrimary(t), resolve(t, k, n), rollback(t, k),
      checkSecondary(t, k), recoverAsync(t), openSnapshot, announceRead(k), pushMin(t), read(k),
    }
  }
  // Safety properties; these observations do not enable protocol actions.
  val atomicOutcome = TXNS.forall(t => not(
    s.writes.exists(w => w._1 == t) and s.rollback.exists(r => r._1 == t)))
  val consistentTimestamp = TXNS.forall(t =>
    s.writes.filter(w => w._1 == t).map(w => w._3).size() <= 1 and
    s.decisions.filter(d => d._1 == t).map(d => d._2).size() <= 1)
  val locksRespectDecisions = TXNS.forall(t => participants(t).forall(k =>
    (committed(t, k) or s.rollback.contains((t, k))).implies(not(own(t, k)))))
  def commitRecoverable(t, n) = dataKeys(t).forall(k => all {
    not(s.rollback.contains((t, k))),
    committedTs(t, k) == n or (prepared(t, k) and s.locks.get(k).min <= n),
  })
  val recoverable = s.decisions.forall(d => commitRecoverable(d._1, d._2))
  val justifiedCommit = s.writes.forall(w => s.decisions.contains((w._1, w._3)))
  val durableStatus = s.wire.forall(m =>
    (m.kind == "committed").implies(committedTs(m.t, p(m.t)) == m.ts) and
    (m.kind == "aborted").implies(s.rollback.contains((m.t, p(m.t)))))
  val snapshotConsistent = s.reads.forall(r => r._2 == expected(r._1))
  val timestampsValid = s.writes.forall(w => w._3 > w._1)
  // SI first-committer-wins, not serializability: disjoint-write skew is allowed.
  val writeConflict = s.writes.forall(w => PESS.contains(w._1) or not(s.writes.exists(v =>
    v._1 != w._1 and v._2 == w._2 and v._3 > w._1 and v._3 <= w._3)))
  val checkCommitValid = s.decisions.forall(d => conditionsHold(d._1))
  val failureAtomic = TXNS.forall(t => s.clientResults.get(t).aborted.implies(
    not(s.decisions.exists(d => d._1 == t)) and not(s.writes.exists(w => w._1 == t))))
  val clientResultsConsistent = TXNS.forall(t => s.clientResults.get(t).compatible)
  // A success requires durable, recoverable evidence now, not merely a possible
  // future commit. Abort permits pending cleanup but never committed effects.
  def storedTimestampsMatch(t, n) =
    s.decisions.filter(d => d._1 == t).forall(d => d._2 == n) and
    s.writes.filter(w => w._1 == t).forall(w => w._3 == n)
  val clientStorageConsistent = clientResultsConsistent and failureAtomic and
    returnedCommits.forall(d => s.decisions.contains(d) and storedTimestampsMatch(d._1, d._2) and commitRecoverable(d._1, d._2))
  val checkHasNoLock = TXNS.forall(t => checkKeys(t).forall(k => not(own(t, k))))
  val checkHasNoWrite = s.writes.forall(w => dataKeys(w._1).contains(w._2))
  val safety = all { checkCommitValid, clientResultsConsistent, clientStorageConsistent, checkHasNoWrite, checkHasNoLock, atomicOutcome, consistentTimestamp, locksRespectDecisions,
    recoverable, justifiedCommit, durableStatus, snapshotConsistent, timestampsValid, writeConflict }
}
