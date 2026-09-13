# Why can a transaction with a decided outcome keep blocking others?

An old transaction T having decided to commit does not mean every key's lock has been physically removed. A new transaction that wants a pessimistic lock on one of those keys must have the resolver finish the old lock's cleanup, then request the lock again. The goal here is for the new call to eventually acquire that lock, assuming faults eventually stop, the old lock has expired, and the caller keeps trying.

## Keep three sets distinct

Consider primary P and secondaries A and B. A is committed, B is still locked, and A and B now belong to the same Region. When `CheckSecondaryLocks({A,B})` encounters A's commit record, it can return commit_ts without returning B's lock. That reply determines the transaction outcome; it does not establish that B has no lock.

- The query set contains the keys sent to the server.
- The reply lock set contains the LockInfo entries actually returned by the server.
- The cleanup set contains the keys in the resolver's subsequent ResolveLock requests.

[TiKV's batch handler](https://github.com/tikv/tikv/blob/3c8e5f454ff54d2e4765be3e079ec9481b0eb690/src/storage/txn/commands/check_secondary_locks.rs) ends its loop on a terminal outcome. The old client-go `addKeys` branch learned the outcome from a short reply but did not collect that batch's keys. Repeatedly querying after caching the outcome could therefore clean only P on every attempt, leaving B locked indefinitely.

[client-go #1629](https://github.com/tikv/client-go/pull/1629) added a direct cleanup path for a determined status. It uses the complete secondaries from primary metadata that was previously read and cached, plus the primary. The pinned current version f7a805b640fed900247fec2f95cee1971b78da21 contains this fix. The full PR also changed TTL and status handling. This model compares only cleanup behavior in the expired, determined branch; a single switch does not represent every historical code difference.

## Evidence limits

This case comes from a [historical discussion](https://github.com/pingcap/tidb/issues/59494#issuecomment-2796224677) read before the experiment. It is not blind testing, and an issue remaining open does not show that current code still has the bug. The old owner ceasing cleanup and interruption of resolver operations do not mean the resolver process holding the cache crashed. A process crash would lose that cache and take a different path.

Detailed experiments are in [/data/projects/model-checking/experiments/20260912-batch-resolution](/data/projects/model-checking/experiments/20260912-batch-resolution).

## How the model preserves these distinctions

[batch_resolution.qnt](../models/batch_resolution.qnt) reuses txn's prewrite, ACK receipt, async decision, pessimistic acquire, and durable safety properties. It fixes one old async transaction, three keys, and one subsequent pessimistic caller. An 11-step prefix starts from the normal initial state, executes prepare/ACK/CommitOK, then drops the owner's Commit messages and expires the TTL. It does not inject a broken state. Actions then choose partial cleanup, query order, message failures, and Region merge.

`storedSecondaries` belongs to the still-existing primary lock, while `cachedSecondaries` must be copied from an actual primary observation. Removing the primary removes the former but preserves the latter. `queryKeys`, `replyLocks`, and `cleanupPlan` separately represent the request, response, and subsequent action, allowing the faulty rule to manifest. RPCs carry keys, region, and epoch. On RegionError, only that RPC's original keys are regrouped; keys from other batches are not silently added.

Batch ResolveLock projects the commit of multiple keys as one atomic storage operation. It retains the transaction's existing owner/min constraints and preserves other versions and owners. It does not introduce internal Raft, PD, or disk steps. Lock ownership here represents logical exclusion; it does not guarantee that a pessimistic lock is already durable.

## Checked progress property

`cleanupProgress` requires an issued call to eventually acquire the encountered key through the actual `core.acquire` action, provided the environment eventually stabilizes and the actual caller, status query, request send, dispatcher, reply receipt, and completion phases execute under weak fairness. `done` is also constrained by `callerLockSound`; labeling a call complete cannot make the property pass.

The old transaction's storage safety, agreement between observed commit status and the decision, and batch-reply truthfulness are checked separately. After the target-key call completes, no resolver continuously drives cleanup of the other keys. Those keys cannot be required to clean themselves up without such a driver. This property therefore does not require every lock of every transaction to eventually disappear.

| Rule/control | Exhaustive safety states | Conditional progress |
| --- | ---: | --- |
| Current cached-metadata rule | 2,181 | Passes |
| Restore the old repeated-query branch | 2,247 | Actual infinite-loop counterexample |
| Candidate: retain query keys on a short reply | 2,867 | Passes within this commit-only scope; not deployed or tested natively |
| Old rule with secondaries always in separate batches | 593 | Passes; a grouping ablation, not a fix |
| Dispatcher never performs cleanup | 517 | Safety passes; progress fails |
| Current rule without fairness | 2,181 | Progress fails |

In the old branch's loop, P and A are committed, B still holds the old lock, and the cache already knows C. Each query of {A,B} returns C and an empty lock set; the cleanup set then contains only {P}, and another attempt to acquire B encounters its lock again. The counterexample keeps executing actual actions, rather than relying only on idle stuttering. The no-fairness and ignore-cleanup controls respectively show that the scheduling assumption is necessary and that fairness does not silently force correct implementation behavior.

## Native implementation check

[driver/resolution_test.go](../driver/resolution_test.go) executes a real async CommitOK, drops Commit transport, waits for the actual TTL of 3000 ms to expire, and lets a second real pessimistic call trigger the resolver. It allows only one secondary cleanup to succeed and cancels the remaining requests. The public GetTxnStatus call returns cached C without an additional status RPC, while the primary remains locked.

The test performs a real merge on Regions it has newly split. The original resolver retains its RegionCache and actually encounters EpochNotMatch and a routing refresh. Another observer receives a real short batch reply and confirms that it has not removed B's lock. Once communication is restored, the original caller stops querying primary/secondary status, directly cleans the original complete set, and acquires B. A third transaction receives the expected NoWait lock-acquisition failure, then succeeds after the owner releases the lock, demonstrating actual exclusion.

This chain passed with pinned TiKV 3c8e5f45 and client-go f7a805b6. The independent focused test took 6.09 seconds, or 20.22 seconds including the temporary cluster. The full gate reruns the same entry point and records its own duration. The complete historical SDK was not run, and the model's old-branch counterexample is not labeled a native reproduction against the old SDK.

## Assumptions and exclusions

- Only expired async recovery with a commit outcome is studied. Rollback, GC/collapse, missing or corrupt metadata, new competitors, the owner resuming cleanup, and resolver process crashes are excluded.
- The prefix fixes loss of the owner's Commit messages. Other faults are represented in the wrapper as this RPC having no effect or returning an error. The existing general fault/snapshot profiles are not composed into this model.
- Primary lookup is fused into one successful observation. groups/LocateKey supplies the current partition, explicitly covering a merge after planning that causes a stale batch and regrouping of its original keys. This does not prove liveness of the complete RegionCache/PD/restart process itself.
- `eventually always stable` supplies eventual communication and service availability. There is no retry-count limit before stability. Fairness schedules the actual dispatcher; a faulty handler can keep failing after stability.
- Finite native schedules validate the legal prefix and completion; TLC checks infinite executions over the finite model graph. Together they do not establish general real-system liveness or a machine-checked refinement proof.

This addition distinguishes three sets, cached knowledge, and batch routing. Removing those distinctions would hide short-reply omissions, repeated queries despite cached status, or the merge trigger, respectively. It does not copy the entire transaction protocol or add an independent service.
