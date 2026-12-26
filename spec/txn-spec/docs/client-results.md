# Client result consistency

These are transaction-outcome observations for one transaction identity (start_ts), not arbitrary RPC errors or multiple returns from a single API invocation. A later status observation may refine an earlier Unknown. Application retries with a new start_ts are separate transactions. InvalidTxn, a failed statement, or Rollback() returning nil must not automatically be classified as a definite transaction abort.

## Result meanings

| Classified observation | Permitted logical terminal outcomes |
|---|---|
| Committed(n) | Commit at exactly n |
| DefiniteAbort | Abort |
| Unknown | Either abort or commit |

The shared core retains an exact compact summary per transaction: the first confirmed commit timestamp, whether any definite abort was reported, and a monotone compatibility flag. Repeating the same success is compatible. Different commit timestamps or success plus abort permanently invalidate compatibility. Unknown never erases a definitive result or an existing contradiction; it needs no additional core state for these safety properties.

`clientResultsConsistent` checks compatibility. `clientStorageConsistent` additionally requires every reported success to match the logical decision and retained storage evidence: each data key is already committed at that timestamp, or still has this transaction's prewrite lock with min_commit_ts no greater than it, with no rollback. All retained decisions and writes of that transaction must also match the reported timestamp; a leftover compatible lock cannot mask an incompatible committed record. It retains `failureAtomic` as the abort subcase: a reported definite failure may have pending cleanup, but cannot have an existing or later committed decision/value write. It does not require an immediate durable abort record or absence of all locks.

The observer does not use storage state or historical compatibility to accept a new observation. Contradictory observations enter the model and fail the properties. Storage/recovery transitions never read the result history as a guard. A success can be sound before all prewrite locks have been converted to committed write records; a future lost lock, conflicting rollback or different committed timestamp still invalidates storage consistency.

## Integration

- Fault-layer async/2PC acknowledgements and 1PC success record Committed(n); check-error return records DefiniteAbort. Unknown is an explicitly enabled neutral observation after coordinator work has started. Coordinator crash preserves the summary.
- Snapshot histories use the shared confirmed results for before/after-success observations. The previous success and unknown sets and their exclusivity rule were removed. Unknown and success can legitimately coexist in an observation sequence. An Unknown event is retained as an action, but its redundant historical bit is quotiented out; no property about its count, API-call pairing or latency is claimed.
- Snapshot commitOK can follow Unknown or another compatible success. A later definite-abort observation requires an actual check failure or a received durable abort indication. These events are justified by protocol evidence, not by the desired invariants.
- The known #69832 result check now targets clientStorageConsistent. With one definite failure, clientResultsConsistent can remain true while storage consistency fails when recovery commits. checkCommitValid independently continues to reject the illegal transaction.

## Observer validation

`cases/client_results.qnt` checks the compact summary against a separate reference oracle: intersect the permitted outcome sets for every observation. The finite alphabet has Abort and commit timestamps 2/3, plus neutral Unknown. Three fixed valid storage contexts are used: committed at 2, recoverable async locks at 2, and aborted. Two intentionally inconsistent contexts additionally contain a different-timestamp write alongside a compatible lock, or an extra conflicting decision; these validate the result observer independently of the base invariants and are not claimed reachable protocol states. These are observer-contract fixtures, not a claim that real clients emit arbitrary conflicting results.

The oracle exhausts all reachable summaries, including intentionally contradictory observation sequences. Directed cases cover Unknown before/after success and abort, repeated identical success, different success timestamps, success/abort in both orders, contradictory history that cannot be repaired by a later result, and one coherent client result that disagrees with storage. Mutation controls remove contradiction retention, treat Unknown as abort, ignore timestamp differences, or let a leftover lock hide a contradictory stored timestamp.

Protocol-level snapshot tests additionally exercise Unknown followed by confirmed success/abort and success before all physical commits. The existing current/candidate CheckNotExists profiles and real client-go counterpart remain in the full gate. No native or production code was changed in this round.

This is safety over retained MVCC/lock records. Eventual physical cleanup requires separate liveness assumptions; GC, per-invocation pairing, complete retry APIs and arbitrary status/error classification are outside this extension.
