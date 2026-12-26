// Observer tests, not a claim that a real client emits arbitrary bad results.
// 0 denotes abort; 2 and 3 denote two possible commit timestamps.
module resultObserverContract {
  const STORAGE: str
  assume storageKind = Set("committed", "recoverable", "aborted", "conflictingWrite", "conflictingDecision").contains(STORAGE)
  import txn(OP_TYPES = Map(), INITIAL_PRESENT = Set(), ALLOW_CHECK_ASYNC = true,
    TXNS = Set(1), KEYS = Set(1), PRIMARY = Map(1 -> 1), MUTATIONS = Map(1 -> Set(1)),
    MODE = Map(1 -> "async"), PESS = Set(), SAME_REGION = true, READ_TS = 0,
    LIMIT = 3, MAX_TS = 3) as c from "../models/txn"
  pure val universe = Set(0, 2, 3)
  var allowed: Set[int]
  // Fixed storage contexts exercise the observer, including a legal async
  // commit decision whose data is still a prewrite lock. No transport is claimed.
  action init = all {
    c::s' = { ...c::initialState, clock: 2,
      writes: if (STORAGE == "conflictingWrite") Set((1, 1, 3))
        else if (STORAGE == "committed" or STORAGE == "conflictingDecision") Set((1, 1, 2)) else Set(),
      decisions: if (STORAGE == "conflictingDecision") Set((1, 2), (1, 3))
        else if (STORAGE != "aborted") Set((1, 2)) else Set(),
      rollback: if (STORAGE == "aborted") Set((1, 1)) else Set(),
      locks: Map(1 -> if (STORAGE == "recoverable" or STORAGE == "conflictingWrite")
        { owner: 1, phase: "prewrite", min: 2, fu: 0, async: true, secondaries: Set() } else c::empty) },
    allowed' = universe,
  }
  action observe(kind, ts) = all {
    c::s' = c::clientResultState(1, kind, ts),
    allowed' = allowed.intersect(if (kind == "committed") Set(ts)
      else if (kind == "aborted") Set(0) else universe),
  }
  action step = any {
    observe("unknown", 0), observe("aborted", 0),
    { nondet n = Set(2, 3).oneOf(); observe("committed", n) },
  }
  val actual = c::s.clientResults.get(1)
  val represented = if (not(actual.compatible)) Set()
    else if (actual.commit > 0) Set(actual.commit)
    else if (actual.aborted) Set(0) else universe
  val resultsAgree = c::clientResultsConsistent
  val storageAgrees = c::clientStorageConsistent
  val safety = represented == allowed and resultsAgree == (allowed != Set()) and
    storageAgrees == (if (Set("conflictingWrite", "conflictingDecision").contains(STORAGE))
      allowed == universe else allowed.contains(if (STORAGE == "aborted") 0 else 2))
}

module clientResultCommitted {
  import resultObserverContract(STORAGE = "committed").* from "./client_results"
  run unknownIsNeutralTest = init.then(observe("unknown", 0)).then(observe("committed", 2))
    .then(observe("unknown", 0)).then(observe("committed", 2)).expect(safety and resultsAgree and storageAgrees)
  run conflictingTimestampsTest = init.then(observe("committed", 2)).then(observe("committed", 3))
    .then(observe("unknown", 0)).then(observe("committed", 2)).expect(safety and not(resultsAgree) and not(storageAgrees))
  run successThenAbortTest = init.then(observe("committed", 2)).then(observe("aborted", 0))
    .then(observe("unknown", 0)).expect(safety and not(resultsAgree) and not(storageAgrees))
  run abortThenSuccessTest = init.then(observe("aborted", 0)).then(observe("committed", 2))
    .expect(safety and not(resultsAgree) and not(storageAgrees))
  run coherentButWrongTimestampTest = init.then(observe("committed", 3))
    .expect(safety and resultsAgree and not(storageAgrees))
  run coherentButWrongAbortTest = init.then(observe("aborted", 0))
    .expect(safety and resultsAgree and not(storageAgrees))
}
module clientResultRecoverable {
  import resultObserverContract(STORAGE = "recoverable").* from "./client_results"
  run asyncSuccessNeedsNoPhysicalCommitTest = init.then(observe("committed", 2))
    .expect(safety and resultsAgree and storageAgrees)
}
module clientResultAborted {
  import resultObserverContract(STORAGE = "aborted").* from "./client_results"
  run unknownThenAbortTest = init.then(observe("unknown", 0)).then(observe("aborted", 0))
    .then(observe("unknown", 0)).then(observe("aborted", 0)).expect(safety and resultsAgree and storageAgrees)
}

// Intentionally invalid storage contexts test the observer independently of
// base protocol invariants; these are not declared reachable protocol states.
module clientResultConflictingWrite {
  import resultObserverContract(STORAGE = "conflictingWrite").* from "./client_results"
  run lockCannotMaskWrongWriteTest = init.then(observe("committed", 2))
    .expect(safety and resultsAgree and not(storageAgrees))
}
module clientResultConflictingDecision {
  import resultObserverContract(STORAGE = "conflictingDecision").* from "./client_results"
  run extraDecisionCannotBeIgnoredTest = init.then(observe("committed", 2))
    .expect(safety and resultsAgree and not(storageAgrees))
}
