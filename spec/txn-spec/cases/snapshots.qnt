// Small history instances keep read/version distinctions without combining
// every actor fault and protocol mode into one large state space.
module snapshot2PC {
  import snapshots(TRANSACTIONS = Set(1), DATA_KEYS = Set(1, 2), PRIMARIES = Map(1 -> 1),
    WRITE_KEYS = Map(1 -> Set(1, 2)), MODES = Map(1 -> "2pc"), READERS = Set(10, 11),
    ASYNC_LIMIT = 4, TIME_LIMIT = 4).* from "../models/snapshots"
  action init = snapshotInit
  action step = snapshotStep
  val safety = snapshotSafety

  run oldAndFreshSnapshotsTest = init.then(begin(1)).then(bufferWrite(1, 1)).then(bufferWrite(1, 2))
    .then(openReader(10, 2)).then(announce(10, 1)).then(readValue(10, 1))
    .then(startCommit(1)).then(prepare(1, 1)).then(prepare(1, 2)).then(receive(1, 1)).then(receive(1, 2))
    .then(request(1, 3)).then(applyCommit(1, 1, 3)).then(query(1)).then(commitOK(1, 3))
    .then(openReader(11, 4)).then(announce(11, 1)).then(readValue(11, 1)).then(announce(11, 2))
    .then(applyResolve(1, 2, 3)).then(applyCommit(1, 2, 3)).then(readValue(11, 2))
    .then(readValue(10, 1)).expect(safety and h.returned.contains({ reader: 10, ts: 2, key: 1, value: 0, own: false })
      and h.returned.contains({ reader: 11, ts: 4, key: 1, value: 1, own: false })
      and h.returned.contains({ reader: 11, ts: 4, key: 2, value: 1, own: false }))

  run freshReadWaitsForSecondaryTest = init.then(begin(1)).then(bufferWrite(1, 1)).then(bufferWrite(1, 2))
    .then(startCommit(1)).then(prepare(1, 1)).then(prepare(1, 2)).then(receive(1, 1)).then(receive(1, 2))
    .then(request(1, 2)).then(applyCommit(1, 1, 2)).then(query(1)).then(commitOK(1, 2))
    .then(openReader(11, 3)).then(announce(11, 2)).expect(safety).then(readValue(11, 2).fail())

  run ownBufferedWriteTest = init.then(begin(1)).then(announce(1, 1)).then(readValue(1, 1))
    .then(bufferWrite(1, 1)).then(readValue(1, 1)).expect(safety
      and h.returned.contains({ reader: 1, ts: 1, key: 1, value: 0, own: false })
      and h.returned.contains({ reader: 1, ts: 1, key: 1, value: 1, own: true }))

  run committedButReplyLostTest = init.then(begin(1)).then(bufferWrite(1, 1)).then(bufferWrite(1, 2))
    .then(startCommit(1)).then(prepare(1, 1)).then(prepare(1, 2)).then(receive(1, 1)).then(receive(1, 2))
    .then(request(1, 2)).then(applyCommit(1, 1, 2)).then(timeoutCommit(1))
    .then(query(1)).then(applyResolve(1, 2, 2)).then(applyCommit(1, 2, 2))
    .expect(safety and observedResults.get(1).commit == 0 and not(observedResults.get(1).aborted))
    .then(openReader(10, 3)).then(announce(10, 1)).then(readValue(10, 1))
    .expect(safety and h.returned.contains({ reader: 10, ts: 3, key: 1, value: 1, own: false }))

  run unknownThenConfirmedSuccessTest = init.then(begin(1)).then(bufferWrite(1, 1)).then(bufferWrite(1, 2))
    .then(startCommit(1)).then(prepare(1, 1)).then(prepare(1, 2)).then(receive(1, 1)).then(receive(1, 2))
    .then(request(1, 2)).then(applyCommit(1, 1, 2)).then(timeoutCommit(1)).then(query(1))
    .then(commitOK(1, 2)).then(timeoutCommit(1)).then(commitOK(1, 2))
    .expect(safety and successfulResults == Set((1, 2)))

  run unknownThenConfirmedAbortTest = init.then(begin(1)).then(bufferWrite(1, 1)).then(bufferWrite(1, 2))
    .then(startCommit(1)).then(timeoutCommit(1)).then(abort(1)).then(commitFailed(1)).then(timeoutCommit(1))
    .expect(safety and observedResults.get(1).aborted and successfulResults == Set())
}

module snapshotAsync {
  import snapshots(TRANSACTIONS = Set(1), DATA_KEYS = Set(1, 2), PRIMARIES = Map(1 -> 1),
    WRITE_KEYS = Map(1 -> Set(1, 2)), MODES = Map(1 -> "async"), READERS = Set(10, 11),
    ASYNC_LIMIT = 4, TIME_LIMIT = 4).* from "../models/snapshots"
  action init = snapshotInit
  action step = snapshotStep
  val safety = snapshotSafety

  // Before this request-boundary correction, this chronology could choose
  // commit_ts=2 and become visible in a snapshot acquired before Commit began.
  run oldUnreadSnapshotPrecedesCommitTest = init.then(begin(1))
    .then(bufferWrite(1, 1)).then(bufferWrite(1, 2)).then(openReader(10, 2)).then(startCommit(1))
    .then(getCommitTimestamp(1, 3)).then(prepare(1, 1)).then(prepare(1, 2))
    .then(receive(1, 1)).then(receive(1, 2)).then(decide(1)).then(commitOK(1, 4))
    .then(applyCommit(1, 1, 4)).then(applyCommit(1, 2, 4)).then(announce(10, 1)).then(readValue(10, 1))
    .expect(safety and h.returned.contains({ reader: 10, key: 1, ts: 2, value: 0, own: false }))

  run asyncSuccessBeforePhysicalCommitTest = init.then(begin(1)).then(bufferWrite(1, 1)).then(bufferWrite(1, 2))
    .then(openReader(10, 2)).then(announce(10, 1)).then(readValue(10, 1))
    .then(startCommit(1)).then(getCommitTimestamp(1, 3)).then(prepare(1, 1)).then(prepare(1, 2)).then(receive(1, 1)).then(receive(1, 2))
    .then(decide(1)).then(commitOK(1, 4)).then(openReader(11, 4)).then(announce(11, 2))
    .then(applyCommit(1, 2, 4)).then(readValue(11, 2))
    .then(applyCommit(1, 1, 4)).then(announce(11, 1)).then(readValue(11, 1)).then(readValue(10, 1))
    .expect(safety and successfulResults.contains((1, 4))
      and h.returned.contains({ reader: 10, ts: 2, key: 1, value: 0, own: false })
      and h.returned.contains({ reader: 11, ts: 4, key: 2, value: 1, own: false }))
}

module snapshotOnePC {
  import snapshots(TRANSACTIONS = Set(1), DATA_KEYS = Set(1, 2), PRIMARIES = Map(1 -> 1),
    WRITE_KEYS = Map(1 -> Set(1, 2)), MODES = Map(1 -> "one"), READERS = Set(10, 11),
    ASYNC_LIMIT = 4, TIME_LIMIT = 4).* from "../models/snapshots"
  action init = snapshotInit
  action step = snapshotStep
  val safety = snapshotSafety

  run onePCOldAndFreshSnapshotsTest = init.then(begin(1)).then(bufferWrite(1, 1)).then(bufferWrite(1, 2))
    .then(openReader(10, 2)).then(announce(10, 1)).then(readValue(10, 1)).then(startCommit(1)).then(getCommitTimestamp(1, 3)).then(applyOnePC(1))
    .then(commitOK(1, 4)).then(openReader(11, 4)).then(announce(11, 1)).then(readValue(11, 1))
    .then(announce(11, 2)).then(readValue(11, 2)).then(readValue(10, 1)).expect(safety)
}

module snapshotConflict {
  import snapshots(TRANSACTIONS = Set(1, 2), DATA_KEYS = Set(1), PRIMARIES = Map(1 -> 1, 2 -> 1),
    WRITE_KEYS = Map(1 -> Set(1), 2 -> Set(1)), MODES = Map(1 -> "2pc", 2 -> "2pc"),
    READERS = Set(), ASYNC_LIMIT = 4, TIME_LIMIT = 4).* from "../models/snapshots"
  action init = snapshotInit
  action step = snapshotStep
  val safety = snapshotSafety

  run firstCommitterWinsTest = init.then(begin(1)).then(bufferWrite(1, 1)).then(startCommit(1))
    .then(begin(2)).then(bufferWrite(2, 1)).then(startCommit(2)).then(prepare(1, 1)).then(receive(1, 1))
    .then(request(1, 3)).then(applyCommit(1, 1, 3)).then(query(1)).then(commitOK(1, 3))
    .expect(safety and proposedPrewriteReply(2, 1, false, 0).kind == "rejected")
    .then(prepare(2, 1)).expect(safety and protocolState.locks.get(1).owner != 2 and protocolState.writes.forall(w => w._1 != 2))
}

module snapshotTimestampEquality {
  import snapshots(TRANSACTIONS = Set(1, 3), DATA_KEYS = Set(1), PRIMARIES = Map(1 -> 1, 3 -> 1),
    WRITE_KEYS = Map(1 -> Set(1), 3 -> Set(1)), MODES = Map(1 -> "one", 3 -> "2pc"),
    READERS = Set(), ASYNC_LIMIT = 4, TIME_LIMIT = 4).* from "../models/snapshots"
  action init = snapshotInit
  action step = snapshotStep
  val safety = snapshotSafety

  // Async/1PC commit timestamps need not be a separately reserved TSO. TiKV's
  // optimistic prewrite rejects ct > start_ts; equality is visible, not a conflict.
  run startAtEarlierCommitTimestampTest = init.then(begin(1)).then(bufferWrite(1, 1))
    .then(startCommit(1)).then(getCommitTimestamp(1, 2)).then(applyOnePC(1)).then(commitOK(1, 3)).then(begin(3))
    .then(announce(3, 1)).then(readValue(3, 1)).then(bufferWrite(3, 1)).then(startCommit(3))
    .then(prepare(3, 1)).then(receive(3, 1)).then(request(3, 4)).then(applyCommit(3, 1, 4))
    .then(query(3)).then(commitOK(3, 4)).expect(safety
      and h.returned.contains({ reader: 3, ts: 3, key: 1, value: 1, own: false }))
}
