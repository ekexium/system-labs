// Local models discharge distinct obligations hidden by txn.qnt's atomic steps.
// These checks are not a machine-checked composition/refinement proof.
module readBarrier {
  var s: { stage: int, maxRead: int, ts: int, memory: bool, disk: bool,
    announced: bool, observed: int, committed: bool }
  action init = s' = { stage: 0, maxRead: 0, ts: 0, memory: false, disk: false,
    announced: false, observed: -1, committed: false }
  action beginWrite = all { s.stage == 0, s' = { ...s, stage: 1 } }
  action chooseTs = all { s.stage == 1, s' = { ...s, stage: 2, ts: s.maxRead + 1 } }
  action publish = all { s.stage == 2, s' = { ...s, stage: 3, memory: true } }
  action persist = all { s.stage == 3, s' = { ...s, stage: 4, disk: true } }
  action release = all {
    s.stage == 4, // MUTATION: memory-to-disk handoff
    s' = { ...s, stage: 5, memory: false },
  }
  action commit = all { s.disk, not(s.committed),
    s' = { ...s, committed: true, memory: false, disk: false, stage: 6 } }
  action announce = s' = { ...s, announced: true, maxRead: 3 }
  action inspect = all {
    s.announced, s.observed == -1,
    s.stage != 1 and s.stage != 2, // MUTATION: timestamp/lock critical section
    (not(s.memory) and not(s.disk)) or s.ts > 3,
    s' = { ...s, observed: if (s.committed and s.ts <= 3) 1 else 0 },
  }
  action step = any { beginWrite, chooseTs, publish, persist, release, commit, announce, inspect }
  val readSafety = s.observed == -1 or s.observed == (if (s.committed and s.ts <= 3) 1 else 0)
  val handoff = (s.stage == 5).implies(s.disk)
  val safety = readSafety and handoff
  run readerWinsTest = init.then(announce).then(inspect).then(beginWrite)
    .then(chooseTs).then(publish).then(persist).then(release).then(commit).expect(safety and s.ts == 4)
  run writerWinsTest = init.then(beginWrite).then(chooseTs).then(announce)
    .then(publish).then(persist).then(release).then(commit).then(inspect)
    .expect(safety and s.observed == 1)
}

module pessimisticEpoch {
  var s: { fu: int, expected: int, version: int, readVersion: int,
    pending: Set[int], converted: bool, staleRemoved: bool }
  action init = s' = { fu: 0, expected: 0, version: 0, readVersion: 0,
    pending: Set(), converted: false, staleRemoved: false }
  action firstLock = all { s.fu == 0, s.expected == 0,
    s' = { ...s, fu: 1, expected: 1, readVersion: s.version } }
  action sendUnlock = all { s.fu > 0, not(s.converted),
    s' = { ...s, pending: s.pending.union(Set(s.fu)) } }
  action loseLock = all { s.fu > 0, not(s.converted), s' = { ...s, fu: 0 } }
  action externalWrite = all { s.fu == 0, s.expected > 0, not(s.converted),
    s' = { ...s, version: 2 } }
  // Force-lock may return a conflict and hold a newer epoch. Its reply is lost.
  action reacquire = all { s.expected == 1, s.fu < 2, not(s.converted),
    s' = { ...s, fu: 2 } }
  action deliverUnlock(n) = all {
    s.pending.contains(n), s.fu > 0, not(s.converted),
    s.fu <= n, // MUTATION: delayed pessimistic rollback
    s' = { ...s, fu: 0, staleRemoved: s.staleRemoved or s.fu > n },
  }
  action convert = all {
    s.fu > 0, s.expected > 0, not(s.converted),
    s.fu == s.expected, // MUTATION: expected_for_update_ts
    s' = { ...s, converted: true },
  }
  action step = { nondet n = Set(1, 2).oneOf()
    any { firstLock, sendUnlock, loseLock, externalWrite, reacquire, deliverUnlock(n), convert } }
  val safety = not(s.staleRemoved) and s.converted.implies(s.version == s.readVersion)
  run staleUnlockTest = init.then(firstLock).then(sendUnlock).then(reacquire)
    .expect(safety).then(deliverUnlock(1).fail())
  // Regression: https://github.com/tikv/tikv/issues/14311
  run tikv14311LostConflictReplyTest = init.then(firstLock).then(loseLock).then(externalWrite)
    .then(reacquire).expect(safety).then(convert.fail())
}

module primarySwitch {
  var s: { primary: int, old: Set[int], locks: Set[int], prewritten: bool,
    aborted: bool, committed: bool, referenced: int }
  action init = s' = { primary: 1, old: Set(), locks: Set(1), prewritten: false,
    aborted: false, committed: false, referenced: 0 }
  // Statement rollback/aggressive retry may reselect before prewrite freezes it.
  action switchPrimary = all {
    s.primary == 1, not(s.prewritten), // MUTATION: primary freezes at prewrite
    s' = { ...s, primary: 2, old: s.old.union(Set(1)), locks: Set(2) },
  }
  action prewrite = all { not(s.prewritten), not(s.aborted),
    s' = { ...s, prewritten: true, locks: Set(1, 2), referenced: s.primary } }
  // An expired pessimistic primary unlocks only; it is not a txn rollback proof.
  action resolveOld = all { s.old.contains(1), not(s.prewritten),
    s' = { ...s, locks: s.locks.exclude(Set(1)), aborted: s.aborted }, // MUTATION: old primary authority
  }
  action commit = all { s.prewritten, not(s.aborted), s' = { ...s, committed: true } }
  action step = any { switchPrimary, prewrite, resolveOld, commit }
  val safety = s.prewritten.implies(s.referenced == s.primary) and
    not(s.aborted) and s.committed.implies(s.prewritten)
  run switchBeforePrewriteTest = init.then(switchPrimary).then(resolveOld)
    .then(prewrite).then(commit).expect(safety)
}

module pipeline {
  // Generations 1 and 2 overwrite the same key. An old request can arrive late.
  var s: { buffered: int, issued: Set[int], acked: Set[int], active: int,
    stored: int, sealed: bool, rollback: bool, committed: int, lostLatest: bool }
  action init = s' = { buffered: 0, issued: Set(), acked: Set(), active: 0,
    stored: 0, sealed: false, rollback: false, committed: 0, lostLatest: false }
  action write = all { not(s.sealed), s.buffered < 2,
    s' = { ...s, buffered: s.buffered + 1 } }
  action flush = all { s.active == 0, s.buffered > 0, not(s.issued.contains(s.buffered)),
    s' = { ...s, active: s.buffered, issued: s.issued.union(Set(s.buffered)) } }
  action deliver(n) = all {
    s.issued.contains(n), not(s.rollback), s.committed == 0,
    n >= s.stored, // MUTATION: generation fence
    s' = { ...s, stored: n, lostLatest: s.lostLatest or n < s.stored,
      acked: s.acked.union(Set(n)), active: if (s.active == n) 0 else s.active },
  }
  action seal = s' = { ...s, sealed: true }
  action abort = all { s.committed == 0, s' = { ...s, rollback: true, stored: 0 } }
  // This is the barrier exported to ordinary 2PC; async/1PC are disabled.
  action commit = all {
    s.sealed, s.buffered > 0, not(s.rollback), s.committed == 0,
    s.active == 0 and s.acked.contains(s.buffered), // MUTATION: final flush barrier
    s' = { ...s, committed: s.stored },
  }
  action step = { nondet n = Set(1, 2).oneOf()
    any { write, flush, deliver(n), seal, abort, commit } }
  val safety = not(s.lostLatest) and
    (s.committed > 0).implies(s.committed == s.buffered and not(s.rollback)) and
    s.rollback.implies(s.stored == 0)
  run finalFlushTest = init.then(write).then(flush).then(deliver(1))
    .then(write).then(flush).then(seal).then(deliver(2)).then(commit)
    .expect(safety and s.committed == 2)
  run staleGenerationTest = init.then(write).then(flush).then(deliver(1))
    .then(write).then(flush).then(deliver(2)).expect(safety).then(deliver(1).fail())
  run rollbackFenceTest = init.then(write).then(flush).then(abort)
    .expect(safety).then(deliver(1).fail())
}
