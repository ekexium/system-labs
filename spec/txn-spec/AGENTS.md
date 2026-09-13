# Design constraint

Every element must justify the capability, guarantee, or understandability lost
if it is removed. Prefer the smallest reviewable change that meets the goal.

# Working on this model

- Read README.md, models/txn.qnt, models/contracts.qnt, and config/sources.json before editing. The
  scope includes 2PC, async commit, 1PC, fallback, recovery, pessimistic locking,
  snapshot timestamps, pipelined DML, and the implementation replay workflow.
- For a code change, locate the affected source anchor in config/sources.json. Explain
  whether state, an action, an atomicity boundary, or an assumption changed.
- Change behavior rules to reflect implementation. Never silently weaken an
  invariant, remove an action, narrow the instance, or strengthen an assumption
  to make checking pass. Explain and separately review semantic scope changes.
- Keep properties independent of transition guards. Do not make desired global
  correctness a guard unless an actual participant can enforce it.
- Add state only when its absence hides a target error or creates unacceptable
  false positives. Document the distinction next to the state or in README.md.
- Add a concrete trace when changing a subtle rule. Mutation anchors must still
  remove the intended protection; a changed anchor needs semantic review.
- Run npm run check (the full gate, including real TiKV). A timeout or tool error is an unfinished check. Deliberate
  mutants must produce an invariant violation, not merely exit nonzero.
- Generated files under artifacts/ are evidence, not source specifications.
- Report the checked bounds and implementation gap accurately. Source mapping
  and model checking do not constitute checking Rust/Go execution.
- Use the existing CLI workflow. Add a driver or another service only for a
  concrete implementation check that this version cannot perform.

# Confirmed scope and results

- The target is snapshot isolation with explicit MVCC, atomicity, and default-client real-time timestamp obligations. Write skew is allowed; do not silently turn this into SSI/strict serializability.
- Fault and snapshot layers in models/ reuse txn actions; finite bindings and scenarios live in cases/. Record their finite profiles and imported storage/TSO assumptions; separate profile passes are not a composition proof.
- The current post-commit source contract intentionally has a counterexample. Report implementation_rule_counterexample and native IMPLEMENTATION_VIOLATION honestly; do not weaken properties or label the candidate fix as implemented to get PASS.
- A custom TiKV binary requires its exact commit and an actual binary hash in runtime evidence. Current source and default release results are distinct.

- Spec repair uses one shared terminal-aware prewrite operation; do not restore freshness guards that make delivered terminal requests disappear. Keep paired current/candidate domains and properties identical.
- Repair from a contaminated seed is a postcondition claim; never relabel the already-broken initial state as satisfying the original invariant. Preserve foreign locks and exact durable terminal records.

# Layout and simplicity

- Write maintained documentation, code comments, identifiers, and user-facing tool output in English. Preserve the original content of immutable source and evidence snapshots.

- Keep protocol rules in models/, finite bindings/scenarios in cases/, runner code in tools/, and native adapters in driver/. Use the existing Python modules and one Go package; do not add an agent service, plugin framework, or another coordinator.
- Run CLI tools from this directory through npm scripts or python3 -m tools.<name>. Keep file discovery in tools/project.py; newly added sources must affect evidence hashes.
- Keep explicit safety checks for independently declared instances. Do not add a homemade equivalence parser to save a small amount of checker startup time; query/replay behavior may diverge as their bindings change.
- Monotone Boolean reply validity replaces a property-only historical Set. It must still use the pre-state durable timestamp, never influence protocol guards, and remain false after a bad reply.

# Per-round project evaluation

- Before a research round, register its question, frozen inputs, known-answer status and decision criteria under /data/projects/model-checking/evaluation/rounds/.
- After every completed research round, update evaluation/SCORES.md, evaluation/current.json and TRACKING.md using the frozen evaluation/RUBRIC.md; report the score delta and traceable evidence. No new evidence means no automatic score increase.
- Do not change weights mid-round, count non-blind known-bug reproduction as unknown discovery, or treat native IMPLEMENTATION_VIOLATION as a tool-quality failure. Keep incomplete work and evidence gaps explicit.
