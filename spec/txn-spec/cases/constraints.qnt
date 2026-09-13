// Independent finite response obligations. Names match the native RPC matrix.
// start=2, for_update=4; the categories preserve timestamp order, not TSO values.
module constraintInputs {
  pure def input(name, latest, kind, operation, policy, retry, expectedReply) = {
    name: name,
    request: { start: 2, forUpdate: 4, policy: policy, retry: retry, operation: operation },
    view: { latest: latest, kind: kind, terminal: "none" },
    expectedReply: expectedReply, expectedLock: expectedReply == "success" }
  pure val fixtures = Map(
    "clean_constraint_put" -> input("clean_constraint_put", 0, "none", "put", "constraint", false, "success"),
    "clean_constraint_insert" -> input("clean_constraint_insert", 0, "none", "insert", "constraint", false, "success"),
    "old_put_constraint_put" -> input("old_put_constraint_put", 1, "put", "put", "constraint", false, "success"),
    "old_put_unique_insert" -> input("old_put_unique_insert", 1, "put", "insert", "constraint", false, "already_exists"),
    "old_delete_unique_insert" -> input("old_delete_unique_insert", 1, "delete", "insert", "constraint", false, "success"),
    "window_constraint_put" -> input("window_constraint_put", 3, "put", "put", "constraint", false, "write_conflict:LazyUniquenessCheck"),
    "window_skip_retry_put" -> input("window_skip_retry_put", 3, "put", "put", "skip", true, "success"),
    "window_skip_initial_put" -> input("window_skip_initial_put", 3, "put", "put", "skip", false, "success"),
    "window_deleted_constraint_insert" -> input("window_deleted_constraint_insert", 3, "delete", "insert", "constraint", false, "write_conflict:LazyUniquenessCheck"),
    "future_constraint_put" -> input("future_constraint_put", 5, "put", "put", "constraint", false, "write_conflict:LazyUniquenessCheck"),
    "future_skip_retry_put" -> input("future_skip_retry_put", 5, "put", "put", "skip", true, "pessimistic_lock_not_found"),
    // Model equality boundaries: native matrix covers strict intervals separately.
    "equal_start_constraint" -> input("equal_start_constraint", 2, "put", "put", "constraint", false, "success"),
    "equal_for_update_retry" -> input("equal_for_update_retry", 4, "put", "put", "skip", true, "success")
  )
  pure def terminal(committed) = {
    name: if (committed) "committed_retry" else "rollback_retry",
    request: { start: 2, forUpdate: 4, policy: "constraint", retry: true, operation: "insert" },
    view: { latest: if (committed) 3 else 2, kind: "put", terminal: if (committed) "committed" else "rollback" },
    expectedReply: if (committed) "success" else "write_conflict:SelfRolledBack", expectedLock: false }
  pure val allInputs = fixtures.keys().map(k => fixtures.get(k)).union(Set(terminal(true), terminal(false)))
}

module constraintCurrent {
  import constraintInputs.* from "./constraints"
  import prewriteAdmission(INPUTS=allInputs, RULE="current", HANDLER="normal").* from "../models/constraints"
  run freshPutSucceedsTest = initFor(fixtures.get("clean_constraint_put")).then(request)
    .then(stabilize).then(handle).then(receive).expect(completedCorrectly and safety)
  run staleSnapshotRejectsTest = initFor(fixtures.get("window_constraint_put")).then(request)
    .then(stabilize).then(handle).then(receive).expect(completedCorrectly and not(s.prepared) and safety)
  run refreshedRetrySucceedsTest = initFor(fixtures.get("window_skip_retry_put")).then(request)
    .then(stabilize).then(handle).then(receive).expect(completedCorrectly and safety)
  run uniqueInsertChecksExistenceTest = initFor(fixtures.get("old_put_unique_insert")).then(request)
    .then(stabilize).then(handle).then(receive).expect(completedCorrectly and not(s.prepared) and safety)
  run absenceDoesNotReplaceSnapshotCheckTest = initFor(fixtures.get("window_deleted_constraint_insert")).then(request)
    .then(stabilize).then(handle).then(receive).expect(completedCorrectly and not(s.prepared) and safety)
  run committedRetryDoesNotRelockTest = initFor(terminal(true)).then(request)
    .then(stabilize).then(handle).then(receive).expect(completedCorrectly and not(s.prepared) and safety)
  run rollbackRetryRejectsTest = initFor(terminal(false)).then(request)
    .then(stabilize).then(handle).then(receive).expect(completedCorrectly and not(s.prepared) and safety)
  run requestLossRecoversTest = initFor(fixtures.get("clean_constraint_put")).then(request)
    .then(dropRequest).then(stabilize).then(resend).then(handle).then(receive).expect(completedCorrectly and safety)
  run transientRetryThenSuccessTest = initFor(fixtures.get("clean_constraint_put")).then(request)
    .then(restart).then(handleWith(true)).then(receive).expect(s.heardReply and s.result == "none")
    .then(stabilize).then(resend).then(handle).then(receive).expect(completedCorrectly and safety)
  run replyLossRecoversTest = initFor(fixtures.get("clean_constraint_put")).then(request)
    .then(restart).then(handleWith(false)).expect(s.prepared).then(dropReply).then(crash).then(stabilize)
    .then(resend).then(handle).then(receive).expect(completedCorrectly and safety)
}

// The exact same fixture permits a fair non-progress cycle for buggy handlers.
module constraintIgnore {
  import constraintInputs.* from "./constraints"
  import prewriteAdmission(INPUTS=Set(fixtures.get("clean_constraint_put")), RULE="current", HANDLER="ignore").* from "../models/constraints"
  run consumedWithoutProgressTest = init.then(request).then(stabilize).then(handle)
    .then(resend).then(handle).expect(safety and not(s.heardReply) and not(completedCorrectly))
}
module constraintRetryLoop {
  import constraintInputs.* from "./constraints"
  import prewriteAdmission(INPUTS=Set(fixtures.get("clean_constraint_put")), RULE="current", HANDLER="retry_forever").* from "../models/constraints"
  run replyIsNotCompletionTest = init.then(request).then(stabilize).then(handle).then(receive)
    .then(resend).then(handle).then(receive).expect(safety and s.heardReply and not(completedCorrectly))
}
module constraintRejectAll {
  import constraintInputs.* from "./constraints"
  import prewriteAdmission(INPUTS=Set(fixtures.get("clean_constraint_put")), RULE="reject_all", HANDLER="normal").* from "../models/constraints"
  run safeStorageButWrongRejectionTest = init.then(request).then(stabilize).then(handle).then(receive)
    .expect(storageSafety and responseSound and s.heardReply and not(responseCorrect) and not(completedCorrectly))
}

// Changing a comparison basis without changing the independent request contract.
module constraintAllStart {
  import constraintInputs.* from "./constraints"
  import prewriteAdmission(INPUTS=allInputs, RULE="all_start", HANDLER="normal").* from "../models/constraints"
}
module constraintAllForUpdate {
  import constraintInputs.* from "./constraints"
  import prewriteAdmission(INPUTS=allInputs, RULE="all_for_update", HANDLER="normal").* from "../models/constraints"
}
