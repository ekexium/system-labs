// Client and snapshot histories over the existing MVCC/commit protocol.
// SQL execution, read dependencies and serializability are deliberately absent.
module snapshots {
  const TRANSACTIONS: Set[int]
  const DATA_KEYS: Set[int]
  const PRIMARIES: int -> int
  const WRITE_KEYS: int -> Set[int]
  const MODES: int -> str
  const READERS: Set[int]
  const ASYNC_LIMIT: int
  const TIME_LIMIT: int

  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = TRANSACTIONS, KEYS = DATA_KEYS, PRIMARY = PRIMARIES, MUTATIONS = WRITE_KEYS,
    MODE = MODES, PESS = Set(), SAME_REGION = true, READ_TS = 0,
    LIMIT = ASYNC_LIMIT, MAX_TS = TIME_LIMIT).* from "./txn"

  assume readerIds = READERS.intersect(TXNS) == Set()
  type Read = { reader: int, key: int, ts: int, value: int, own: bool }
  type History = {
    started: Set[int], committing: Set[int], buffered: Set[(int, int)],
    snapshots: int -> int, commitFloor: int -> int, commitAfter: Set[(int, int)],
    // (reader, successful txn, commit_ts), captured when the snapshot is acquired.
    before: Set[(int, int, int)], returned: Set[Read],
  }
  var h: History
  // Read-only views for scenarios; imported txn names are not re-exported by Quint.
  val protocolState = s
  val successfulResults = returnedCommits
  val observedResults = s.clientResults
  def proposedPrewriteReply(t, k, requestedAsync, requestMin) =
    prewriteOperation(t, k, requestedAsync, requestMin).reply

  action snapshotInit = all {
    // Transaction IDs are possible future start timestamps, not transactions
    // that already began. Actual begin/acquire actions advance the TSO clock.
    s' = { ...initialState, clock: 0, maxRead: KEYS.mapBy(_ => 0) },
    h' = { started: Set(), committing: Set(), buffered: Set(),
      snapshots: TXNS.union(READERS).mapBy(_ => 0),
      commitFloor: TXNS.mapBy(_ => 0), commitAfter: Set(),
      before: Set(), returned: Set() },
  }
  def priorSuccesses(r) = returnedCommits.map(d => (r, d._1, d._2))
  action begin(t) = all {
    TXNS.contains(t), not(h.started.contains(t)), t > s.clock,
    s' = { ...s, clock: t },
    h' = { ...h, started: h.started.union(Set(t)), snapshots: h.snapshots.set(t, t),
      before: h.before.union(priorSuccesses(t)) },
  }
  action openReader(r, n) = all {
    READERS.contains(r), h.snapshots.get(r) == 0, n > s.clock, n <= MAX_TS,
    s' = { ...s, clock: n },
    h' = { ...h, snapshots: h.snapshots.set(r, n), before: h.before.union(priorSuccesses(r)) },
  }
  def reading(r) = h.snapshots.get(r) > 0 and not(h.committing.contains(r))
  action bufferWrite(t, k) = all {
    h.started.contains(t), not(h.committing.contains(t)), MUTATIONS.get(t).contains(k),
    s' = s,
    h' = { ...h, buffered: h.buffered.union(Set((t, k))) },
  }
  // Client-go's union store checks its local write buffer before the snapshot.
  // Record this choice so a later buffered write cannot reinterpret an old read.
  action announce(r, k) = all {
    reading(r), KEYS.contains(k), announceReadAt(k, h.snapshots.get(r)), h' = h,
  }
  action readValue(r, k) = {
    val own = h.buffered.contains((r, k))
    val ts = h.snapshots.get(r)
    all {
      reading(r), KEYS.contains(k), own or readAllowedAt(k, ts),
      s' = s,
      h' = { ...h, returned: h.returned.union(Set({ reader: r, key: k,
        ts: ts, value: if (own) r else visibleAt(k, ts), own: own })) },
    }
  }
  // Freeze the finite write set at Commit invocation. Protocol actions below
  // are the existing implementation abstraction, framed with this history.
  action startCommit(t) = all {
    h.started.contains(t), not(h.committing.contains(t)),
    MUTATIONS.get(t).forall(k => h.buffered.contains((t, k))),
    s' = s, h' = { ...h, committing: h.committing.union(Set(t)),
      commitAfter: h.commitAfter.union(h.snapshots.keys().map(r => h.snapshots.get(r)).filter(ts => ts > 0).map(ts => (t, ts))) },
  }
  // Default client-go causalConsistency=false: fast commit gets a fresh TSO
  // after Commit invocation and sends TSO+1 as MinCommitTs (2pc.go:1834-1852).
  // This protects even an old snapshot that has not read or announced any key.
  def timestampReady(t) = MODE.get(t) == "2pc" or h.commitFloor.get(t) > 0
  action getCommitTimestamp(t, n) = all {
    h.committing.contains(t), MODE.get(t) != "2pc", h.commitFloor.get(t) == 0,
    n > s.clock, n < MAX_TS,
    s' = { ...s, clock: n }, h' = { ...h, commitFloor: h.commitFloor.set(t, n + 1) },
  }
  action prepare(t, k) = all {
    h.committing.contains(t), timestampReady(t), s.mode.get(t) != "one",
    prewriteRequestWithMin(t, k, MODE.get(t) == "async", h.commitFloor.get(t)), h' = h,
  }
  action prepareSync(t, k) = all {
    h.committing.contains(t), timestampReady(t), s.mode.get(t) == "2pc",
    MODE.get(t) != "2pc", fallbackKnown(t),
    prewriteRequestWithMin(t, k, false, h.commitFloor.get(t)), h' = h,
  }
  action receive(t, k) = all { h.committing.contains(t), receivePrewrite(t, k), h' = h }
  action request(t, n) = all { h.committing.contains(t), requestCommit(t, n), h' = h }
  action decide(t) = all { h.committing.contains(t), decideAsync(t), h' = h }
  action applyOnePC(t) = all { h.committing.contains(t), timestampReady(t),
    onePCWithMin(t, h.commitFloor.get(t)), h' = h }
  action applyCommit(t, k, n) = all { h.committing.contains(t), commit(t, k, n), h' = h }
  action query(t) = all { h.committing.contains(t), queryCommitted(t), h' = h }
  action applyResolve(t, k, n) = all { h.committing.contains(t), resolve(t, k, n), h' = h }
  action abort(t) = all { h.committing.contains(t), abortPrimary(t), h' = h }
  action applyRollback(t, k) = all { h.committing.contains(t), rollback(t, k), h' = h }
  // Positive server replies fuse delivery here, like the base protocol. For
  // async commit, the coordinator can return after its all-prewrite decision.
  // Neither branch reads ghost decisions to authorize client success.
  action commitOK(t, n) = all {
    h.committing.contains(t),
    n > 0, has("committed", t, PRIMARY.get(t), n) or
      (s.mode.get(t) == "async" and s.candidate.get(t) == n),
    s' = clientResultState(t, "committed", n), h' = h,
  }
  // A missing Commit reply gives an unknown API result. It does not change
  // durable state or declare an abort; the transport layer explores the loss.
  action timeoutCommit(t) = all {
    h.committing.contains(t), s' = clientResultState(t, "unknown", 0), h' = h,
  }
  // Follow-up transaction-status observations may determine an earlier Unknown.
  // Neither history compatibility nor the desired invariant gates this event.
  action commitFailed(t) = all {
    h.committing.contains(t), failed(t) or has("aborted", t, PRIMARY.get(t), 0),
    s' = clientResultState(t, "aborted", 0), h' = h,
  }
  // Quantify only the inputs an action consumes. This is the same transition
  // relation without repeating each read for every possible commit timestamp.
  action snapshotStep = any {
    { nondet t = TXNS.oneOf()
      any { begin(t), startCommit(t), timeoutCommit(t), commitFailed(t), decide(t), applyOnePC(t), query(t), abort(t),
        all { h.committing.contains(t), h' = h, any { fallback(t), recoverAsync(t) } } } },
    { nondet t = TXNS.oneOf()
      nondet k = KEYS.oneOf()
      any { bufferWrite(t, k), prepare(t, k), receive(t, k), applyRollback(t, k), prepareSync(t, k),
        all { h.committing.contains(t), h' = h,
          any { retryPrewrite(t, k), checkSecondary(t, k) } } } },
    { nondet r = TXNS.union(READERS).oneOf()
      nondet n = 1.to(MAX_TS).oneOf()
      openReader(r, n) },
    { nondet r = TXNS.union(READERS).oneOf()
      nondet k = KEYS.oneOf()
      any { announce(r, k), readValue(r, k) } },
    { nondet t = TXNS.oneOf()
      nondet n = 1.to(MAX_TS).oneOf()
      any { request(t, n), getCommitTimestamp(t, n), commitOK(t, n),
        all { h.committing.contains(t), h' = h, rejectExpired(t, n) } } },
    { nondet t = TXNS.oneOf()
      nondet k = KEYS.oneOf()
      nondet n = 1.to(MAX_TS).oneOf()
      any { applyCommit(t, k, n), applyResolve(t, k, n) } },
  }

  // Independent observers compare historical reads with logical transaction
  // decisions. A late commit must never change a value already returned at ts.
  val snapshotValues = h.returned.forall(r => if (r.own) r.value == r.reader
    else r.value == expectedAt(r.key, r.ts))
  // Snapshot acquisition precedes Commit invocation. Checking this chronology
  // is independent of numeric MVCC version selection and of the request floor.
  val commitAfterSnapshots = s.decisions.forall(d => h.commitAfter.filter(a => a._1 == d._1)
    .forall(a => d._2 > a._2))
  val successfulCommit = returnedCommits.forall(d => s.decisions.contains(d))
  val acquiredAfterSuccess = h.before.forall(b => h.snapshots.get(b._1) >= b._3)
  val freshReads = h.returned.forall(r => h.before.filter(b => b._1 == r.reader
    and MUTATIONS.get(b._2).contains(r.key)).forall(b => r.own or s.decisions.exists(d =>
      d._1 == r.value and d._2 >= b._3 and d._2 <= h.snapshots.get(r.reader))))
  val snapshotSafety = safety and snapshotValues and commitAfterSnapshots and successfulCommit and
    acquiredAfterSuccess and freshReads
}
