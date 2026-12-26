# CheckNotExists and async recovery

This is known-answer coverage for [TiDB #69832](https://github.com/pingcap/tidb/issues/69832), not evidence of independent unknown-bug discovery.

## Shared semantics

`txn.qnt` takes all operation keys in MUTATIONS and sparse OP_TYPES overrides; an omitted type means Put. CheckNotExists is allowed only in optimistic transactions. A primary must be Put. `INITIAL_PRESENT` holds immutable background key presence, separate from the modeled transaction writes and default read value. Baseline-present keys are checks in these profiles, not active mutation targets. No full row/index or SQL semantics is implied.

A check can succeed without a lock or value write, or return AlreadyExist without writing rollback evidence. Its success publishes start_ts, without contributing a maxRead-based lock timestamp. Normal coordinator completion still waits for all operation acknowledgements. Commit effects and logical read values cover data keys only. All old all-Put bindings and their mutation obligations remain.

The primary's persisted secondary list is part of its lock and returned evidence. Because the operation set is immutable, computing the client filtering function is fused with storing the primary prewrite; no separately mutable prewrite-list packet is added. Primary-status reply delivery remains explicit. The current client rule excludes checks. The resolver uses the received list, including empty; it never reads failed-response history or the full operation set to fill omissions. The core retains historical fused primary observation for old profiles; the fault layer explicitly sends/delivers primary evidence.

`ALLOW_CHECK_ASYNC=false` is a candidate *admission* policy, evaluated before any request. It affects initial requests and 1PC split fallback without rewriting already-issued request flags. It is not a patched native client. Whole-batch 1PC validates all checks atomically and writes only data keys.

## Outcomes and faults

The fault layer handles AlreadyExist replies, a separate user-error return, and best-effort coordinator primary cleanup. Cleanup can remain unsent or be lost; already-sent requests remain deliverable across coordinator crash. `clientResults` retains definitive observations and contradictions across crashes; Unknown is neutral. It does not substitute for a durable rollback record. Existing resolver rollback is reused for eventual cleanup of lock-bearing data keys. It cannot discover or roll back a check-only key by consulting the global operation set. Ordinary 2PC cleanup still abstracts later encounters with each data lock.

Recovery queries in these finite profiles represent an expired primary lease. Physical time, heartbeat/TTL races, and general transaction liveness are not modeled. The existing CommitTsExpired field is not reused as a lease clock. The no-response profile omits the error-return action; it is not a complete timeout API model.

## Properties and instances

- `checkCommitValid`: a committed decision satisfies the check's independently defined snapshot existence condition, regardless of replies.
- `clientStorageConsistent`: classified client results agree with storage; `failureAtomic` remains its definite-abort subcase. See [the broader result contract](client-results.md).
- `checkHasNoWrite/checkHasNoLock`: check-only keys acquire neither effect from this transaction.
- Existing timestamp, durable status, atomic visibility and recovery properties remain, with value/lock obligations quantified over data keys.

`checkCurrent`, `checkCurrentUnknown`, and `checkCurrentSecondary` deliberately violate operation validity; `checkCurrent` separately violates clientStorageConsistent (and its failureAtomic subcase). `checkCandidate` and `checkCandidateSecondary` use identical two/three-key scopes with candidate admission. `checkCandidateValid` and `checkCurrentValid` require valid checks to commit. `checkOnePC/checkOnePCValid` preserve atomic single-batch behavior; `checkSplitOnePC` checks that split fallback does not re-enable async. The admission mutation restores the current behavior and must fail checkCommitValid.

The fault product has one transaction (start=1), keys {1,2} or {1,2,3}, one attempt per logical request, one coordinator crash, and finite timestamps through 3. Key 2 is the check; key 1 is primary; optional key 3 is another real write. Each key is a separate atomic prewrite batch. These are finite-instance checks, not an unbounded or implementation-refinement proof. The full three-key candidate fault product has a 900-second per-check budget; other regular instances retain 300 seconds. A development three-key run timed out and was not counted as a pass.

## Native counterpart and evidence boundary

`TestNativeCheckNotExistsRecovery` runs actual client-go Commit, generates CheckNotExists with the real buffer flags and delete, and uses real reader/resolver code. An interceptor waits for the real successful primary response before sending the check-only batch. It observes request metadata and the stored primary; it does not replace storage responses or choose recovery results. The existing cleanup-skip failpoint represents loss of best-effort cleanup. Real lock TTL is used; no oracle is replaced.

Six native cases compare existing/absent check keys, async ON/OFF, and empty/nonempty real-secondary sets. The async-OFF cases are policy controls, not validation of a compiled product patch. The current async cases are expected to expose an implementation violation, recorded separately from test execution success. This uses client-go KV requests, not TiDB SQL.

The old generic raw-RPC replay intentionally remains scoped to its all-Put profiles. It must not be used to claim replay of these new traces: it still constructs Put and applies model-owned decisions. New counterexamples remain in checker logs, alongside the independently executed native counterpart. No general replay-schema rewrite is part of this enhancement.

Run `npm run check -- --jobs=2` for the complete gate. It records current-rule counterexamples and native findings separately from candidate passes; a known native finding yields IMPLEMENTATION_VIOLATION/exit 2 rather than a false implementation PASS.
