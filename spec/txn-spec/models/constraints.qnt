// Local ordinary-prewrite contract for a non-pessimistically locked target key.
// Inputs describe a frozen MVCC view and an explicit request policy. They do not
// infer key/index meaning from the key bytes. See docs/progress.md for scope.
module prewriteAdmission {
  type Request = { start: int, forUpdate: int, policy: str, retry: bool, operation: str }
  type View = { latest: int, kind: str, terminal: str }
  type Input = { name: str, request: Request, view: View, expectedReply: str, expectedLock: bool }
  const INPUTS: Set[Input]
  const RULE: str
  const HANDLER: str

  // Only these implementation inputs are passed here: no expected-outcome tag.
  // Checked terminal retries abstract the durable-record/error fallback. This
  // does NOT cover an initial post-commit SKIP or an already-present bad lock.
  pure def evaluate(request, view) = {
    val snapshotLimit = if (RULE == "all_for_update") request.forUpdate else request.start
    val retryLimit = if (RULE == "all_start") request.start else request.forUpdate
    val checked = request.policy == "constraint" or request.retry
    val reply =
      if (RULE == "reject_all") "write_conflict:LazyUniquenessCheck"
      else if (RULE == "accept_all") "success"
      else if (view.terminal == "committed") "success"
      else if (view.terminal == "rollback") "write_conflict:SelfRolledBack"
      else if (request.policy == "constraint" and view.latest > snapshotLimit)
        "write_conflict:LazyUniquenessCheck"
      else if (request.policy == "skip" and request.retry and view.latest > retryLimit)
        "pessimistic_lock_not_found"
      else if (checked and request.operation == "insert" and view.kind == "put") "already_exists"
      else "success"
    { reply: reply, createsLock: reply == "success" and view.terminal == "none" }
  }

  assume scope = Set("current", "all_start", "all_for_update", "reject_all", "accept_all").contains(RULE)
    and Set("normal", "ignore", "retry_forever").contains(HANDLER)
    and INPUTS.size() > 0 and INPUTS.forall(i => all {
    i.request.start > 0, i.request.forUpdate >= i.request.start, i.view.latest >= 0,
    Set("constraint", "skip").contains(i.request.policy),
    Set("put", "insert").contains(i.request.operation),
    Set("none", "put", "delete").contains(i.view.kind),
    Set("none", "committed", "rollback").contains(i.view.terminal),
    (i.view.terminal != "none").implies(i.request.retry and i.request.policy == "constraint"),
  })
  var s: { input: Input, issued: bool, stable: bool, up: bool,
    requestOnWire: bool, replyOnWire: str, result: str, prepared: bool, heardReply: bool }
  action initFor(input) = all { INPUTS.contains(input),
    s' = { input: input, issued: false, stable: false, up: false,
      requestOnWire: false, replyOnWire: "none", result: "none", prepared: false, heardReply: false } }
  action init = { nondet input = INPUTS.oneOf(); initFor(input) }
  action request = all { not(s.issued), s' = { ...s, issued: true, requestOnWire: true } }
  // Re-send the SAME ordinary RPC payload, including its retry hint. Statement
  // retries that change for_update_ts are separate inputs, not this transport loop.
  action resend = all { s.issued, s.result == "none", not(s.requestOnWire),
    s' = { ...s, requestOnWire: true } }
  // No bound on when stabilization happens. Afterwards no storage outage or
  // packet loss or environmental transient error occurs; the caller keeps waiting,
  // with no deadline/cancellation. Before that, successful work is also possible.
  action stabilize = all { not(s.stable), s' = { ...s, stable: true, up: true } }
  action crash = all { not(s.stable), s.up, s' = { ...s, up: false } }
  action restart = all { not(s.stable), not(s.up), s' = { ...s, up: true } }
  action dropRequest = all { not(s.stable), s.requestOnWire,
    s' = { ...s, requestOnWire: false } }
  action dropReply = all { not(s.stable), s.replyOnWire != "none",
    s' = { ...s, replyOnWire: "none" } }
  action handleWith(transient) = {
    val effect = if (s.prepared) { reply: "success", createsLock: false }
      else evaluate(s.input.request, s.input.view)
    val reply = if (HANDLER == "ignore") "none"
      else if (HANDLER == "retry_forever" or transient) "retry"
      else effect.reply
    all { s.up, s.requestOnWire, s.replyOnWire == "none", s.result == "none",
      not(s.stable) or not(transient),
      s' = { ...s, requestOnWire: false, replyOnWire: reply,
        prepared: s.prepared or (reply == "success" and effect.createsLock) },
    }
  }
  action handle = {
    nondet transient = (if (s.stable) Set(false) else Set(false, true)).oneOf()
    handleWith(transient)
  }
  action receive = all { s.replyOnWire != "none", s.result == "none",
    s' = { ...s, heardReply: true, replyOnWire: "none",
      result: if (s.replyOnWire == "retry") "none" else s.replyOnWire } }
  action idle = s' = s
  action step = any { request, resend, stabilize, crash, restart, dropRequest,
    dropReply, handle, receive, idle }

  // Oracle values are declared by the fixture, independently of evaluate().
  // Existing narrow storage safety does not rule out refusing every request.
  val storageSafety = s.prepared.implies(s.input.expectedLock)
  val responseSound = s.result != "success" or s.prepared or s.input.view.terminal == "committed"
  val responseCorrect = (s.result == "none" or s.result == s.input.expectedReply) and
    (Set("none", "retry").contains(s.replyOnWire) or s.replyOnWire == s.input.expectedReply)
  val safety = storageSafety and responseSound and responseCorrect
  val completedCorrectly = s.result == s.input.expectedReply and s.prepared == s.input.expectedLock

  // Fairness schedules the actual dispatcher, including ignore/retry bugs. It
  // never demands the success branch. One logical request is fixed per run.
  temporal fair = resend.weakFair(s) and handle.weakFair(s) and receive.weakFair(s)
  temporal environment = eventually(always(s.stable))
  temporal correctCompletion = (environment and fair).implies(s.issued leadsTo completedCorrectly)
  temporal eventuallyResponse = (environment and fair).implies(s.issued leadsTo s.heardReply)
  temporal withoutFairness = environment.implies(s.issued leadsTo completedCorrectly)
}
