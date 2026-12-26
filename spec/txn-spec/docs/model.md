# Model and properties

## Abstraction and checking boundaries

The shared transaction actions are in [txn.qnt](../models/txn.qnt). The fault and snapshot layers reuse its storage and coordination actions, adding messages and external histories respectively, without reimplementing the commit protocol. Local contracts expose details that would otherwise hide the target errors.

- The model retains per-key locks, separate commit/rollback records, sent and received replies, request-carried modes and timestamp lower bounds, primary/secondary observations received by the resolver, and ghost decisions used only by properties.
- The resolver uses a cached primary observation; the primary may change between obtaining a reply and using it. Protocol instances may fuse the first observation with its use; the fault layer explicitly separates sending, execution, and delivery.
- Storage commands are atomic, durable MVCC operations; 1PC retains Region batch atomicity. Raft, WAL, disk corruption, and RocksDB's internal threads are outside this layer's state. Contracts and native experiments separately check whether the current implementation meets these local obligations.
- A committed primary write with a still-locked secondary can be legal. Properties check whether the logical commit decision is recoverable and reads at the same snapshot return correct values; they do not require every key to acquire a physical commit record simultaneously.
- Snapshot histories explicitly record Begin, Commit invocation, CommitOK/unknown, read snapshots, and returned values. The request floor from obtaining a fresh TSO timestamp for default async/1PC commit is modeled separately and constrained by the independent `commitAfterSnapshots` property.
- `commit_ts == another transaction's start_ts` can be legal; ordinary MVCC visibility uses `commit_ts <= read_ts`. All keys of one transaction must share a commit_ts, but different transactions need not have globally unique commit_ts values.

### Choosing finite instances

Protocol instances contain 1–2 writing transactions, 1–3 keys, and finite timestamps. Three keys distinguish combinations of reports from the primary and two secondaries; the approach does not uniformly enlarge every domain.

Fault instances use one optimistic writing transaction, one logical durable storage service, and coordinator/resolver/storage/TSO actors, with a fixed read snapshot and explicitly bounded RPC attempts and crashes. Messages may be lost, reordered arbitrarily, or executed repeatedly; request payloads remain unchanged. A crash discards the corresponding volatile knowledge while preserving durable state and externally recorded success; restarting the coordinator does not automatically restore its original session. Ordinary operations remain available during storage recovery; async/1PC waits for max_ts synchronization.

The TSO's monotone durable counter and each allocation/receipt operation remain underlying service contracts in these profiles. The fault layer does not exhaust the combination of multiple stores, pessimistic locks, and all snapshots, nor does it establish a general error/retry policy or fairness over infinite executions. In-memory pessimistic lock epochs and post-commit cache behavior are analyzed in their respective local contracts.

`faultScenarios` runs broader directed schedules; `faultRecovery` exhaustively explores recovery from a documented legal preparation prefix. `faultRecoveryBroad` remains an additional exploration instance, and its timeout was not counted as a pass. Snapshot instances separately cover normal 2PC/async/1PC, write conflicts, and equal timestamps.

Optimizations only move the enumeration of irrelevant parameters or eliminate replies that can no longer be delivered to an old process incarnation; old requests can still execute. Timeout evidence from the original large instances and state-count comparisons remain in the project's experiment directory.

## Candidate repair for late prewrite

The shared `txn.prewriteOperation` produces both the state change and the reply. Each delivery is classified using the durable terminal state for this key and the same start_ts: committed requests retain the original commit_ts (ordinary requests reply with 0); rollback returns a rejection; an existing prewrite lock from the same transaction retains its durable flags and lower bound; other normal requests follow the original eligibility rules. Terminal records take precedence over stale locks. Atomic cleanup removes only locks owned by that transaction, preserving other transactions' locks and all durable versions.

Fault delivery invokes this rule directly, so old requests after commit no longer disappear behind a freshness guard. Current/candidate pairs with identical domains and properties retain old initial requests, actual commits, crash/restart, and reads; only the repair switch differs. `stableTerminalReplies` independently checks replies against the expected timestamp from the durable record before execution. It stores only a monotone Boolean: the old value AND the validity of this reply. This is equivalent to a forall over all historical replies; the observation state does not participate in protocol action guards.

`prewriteCandidateRepair` starts with an existing invalid lock and proves only the repair postcondition after successful processing; it does not claim that the invalid initial state satisfies the original safety property. The broader `prewritePartialCandidate` includes additional resolver dispatch and is explored separately. It timed out with one worker / 2 GiB and a 600-second budget; a later run of the same source with 4 workers / 4 GiB exhaustively passed with 13,736,178 states. Runs that did not finish exploration remain recorded as timeouts. The regular gate uses the explicit `prewriteFaultCandidate` / `prewriteDeliveryCandidate` profiles.

This still assumes retained terminal records and atomic per-key lookup/modification. It does not include GC/record collapse or a full refinement proof for real multi-key batches. Native implementation counterexamples remain separately reported.

## Properties and implementation validation

The main properties cover consistent and irreversible transaction outcomes, consistent commit timestamps within a transaction, durable recoverability after success is acknowledged, MVCC version selection, reading one's own writes, snapshot stability, the real-time lower bound for default commits, and terminal-state idempotence for late requests. Snapshot isolation permits write skew; no global serialization condition has been added.

## Three kinds of state to distinguish when reading the code

- Durable facts: locks and commit/rollback records. A storage crash cannot erase them.
- Actor knowledge: received prewrite/primary/secondary replies, caches, and incarnations. Actors cannot acquire this knowledge directly from global facts.
- History observed only by properties: decisions, external CommitOK, and reply validity. The protocol cannot use these to decide whether an action is enabled.

`models/txn.qnt` is organized into state, helper predicates, locking/prewrite, coordinator, resolver, reads, and properties. `models/faults.qnt` adds network/process state; `models/snapshots.qnt` adds application histories. `cases/` binds finite domains and expresses concrete executions without implementing another protocol.

## Operation types and recovery metadata

The shared protocol now distinguishes Put from CheckNotExists through immutable
`OP_TYPES` overrides. `MUTATIONS` names all operation keys; `dataKeys` names only
value-writing keys. Existing profiles bind empty overrides and retain Put behavior.
Successful checks return prewrite evidence but leave no lock or value. Initial key
presence is separate from the default visible value. This extension is limited to
optimistic checks and a Put primary; it does not model every mutation opcode.

An async primary persists its actual `secondaries` list, and primary evidence
carries the observed copy. Recovery uses that list, not a reconstructed global
participant set. `clientResults` is a compact external observation history, independent of
coordinator memory and durable rollback records. `clientResultsConsistent` and
`clientStorageConsistent` cover repeated definitive results and storage agreement;
Unknown is neutral. `failureAtomic` remains the abort subcase. `checkCommitValid`,
`checkHasNoWrite`, and `checkHasNoLock` independently check operation semantics.
See [the result contract](client-results.md). See [the exact scope](check-not-exists.md).
