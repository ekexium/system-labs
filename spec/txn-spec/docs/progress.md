# DoConstraintCheck: correct responses and conditional progress

A call raises three distinct questions: is its response correct; does at least one successful execution exist; and does every fair execution eventually produce the correct result under the stated environment assumptions? This round checks them separately. Eventually receiving any reply is not a substitute for correct completion.

## Scope and the original model's limitation

The frozen baseline consists of the 49 inputs reviewed and accepted on 2026-09-12. Without changing the original model's rules, we added only a legal prefix: first hold a pessimistic lock on a row key, then prewrite a target key that is not locked. The original model exhausted 2 states without reaching that target. Its transaction-level PESS configuration requires pessimistic locks on every write key. This is an expressiveness limitation, not evidence that real TiKV would reject the request.

The new [models/constraints.qnt](../models/constraints.qnt) is a local model of one ordinary prewrite command; [cases/constraints.qnt](../cases/constraints.qnt) declares independent response obligations. It does not rewrite txn.qnt or claim that per-key policies have been composed into every transaction/fault profile.

Each run fixes one wire policy and MVCC view, representing only the latest Put/Delete on the target key and explicit checked terminal retries. The target key initially has no lock; the caller supplies the relevant row-lock precondition. Insert's nonexistence check is separate from the newer-version conflict check. Of the 15 model inputs, 13 correspond to the native response matrix and 2 add timestamp-equality boundaries. The native matrix has 1 additional initial SKIP probe without row protection; it is excluded from the set of legal success inputs.

This round does not verify complete SQL statement retries, whether the caller selects the correct flag, all MVCC record types/CFs, foreign locks, GC, TTL, async/1PC, or liveness of the entire transaction's CommitOK. Logical timestamps preserve only the relative order of S/C/F; they do not invent a complete writer transaction state.

## start_ts and for_update_ts are not a global either/or choice

Current client-go maps mutation flags to policies: an already-locked key uses DoPessimisticCheck, NeedConstraintCheck uses DoConstraintCheck, and other keys use SKIP. TiKV sees the request policy, not an SQL label identifying a unique or non-unique index.

| Ordinary request context | Current rule |
| --- | --- |
| DoConstraintCheck, latest C > start_ts | WriteConflict / LazyUniquenessCheck |
| SKIP retry, start_ts < C <= for_update_ts | The newer-version check permits continuation |
| SKIP retry, C > for_update_ts | PessimisticLockNotFound |
| Initial SKIP | Skips this check by relying on caller protection; raw success does not establish application-level validity |
| Insert with an earlier Put that still exists | AlreadyExist |
| Insert with an earlier Delete that makes the key absent | May continue |
| Insert encounters a Delete after start_ts and requests Constraint | Must still follow the snapshot constraint; current absence alone is insufficient |

The independent oracle is fixed in the fixture. The actual evaluate function receives only the request and view; it cannot read expectedReply/expectedLock. In particular, the fixture stipulates rejection for DoConstraintCheck when S < C <= F (S = start_ts, C = the latest commit timestamp, F = for_update_ts); this expectation is independent of evaluate, but is not derived from SI or uniqueness properties by this model. Deliberately changing all Constraint checks to use for_update_ts accepts inputs that the fixture requires to be rejected; changing all SKIP retry checks to use start_ts rejects inputs that the fixture requires to succeed. Both changes have finite response-contract counterexamples. This checks the server contract for a given wire policy. If the caller's policy lowering changes, the original application intent must be fixed separately; the oracle must not be recomputed from the new flag.

## Safety can detect incorrect rejection, but cannot rule out waiting forever

- `storageSafety`: no lock is created when this input forbids preparation. This weaker property allows reject_all to pass.
- `responseSound`: success requires either an existing prepared projection or an already committed transaction.
- `responseCorrect`: the reply category must match the independent fixture; transient Retry is allowed. For a clean input explicitly required to succeed, a conflict response is a finite safety counterexample.
- `run ...Test`: supplies a specific path, including a lost request, transient Retry, and preparation before stability followed by a lost reply/crash, ending in correct completion. It proves that such an execution exists.

`prepared` is only a one-bit projection of durable storage. The response properties here check ordinary RPC categories, not complete MVCC contents, reply timestamp fields, or foreign ownership. The native experiments additionally check MVCC and reply encoding on the selected paths.

## Liveness

```quint
temporal fair = resend.weakFair(s) and handle.weakFair(s) and receive.weakFair(s)
temporal environment = eventually(always(s.stable))
temporal correctCompletion = (environment and fair)
  .implies(s.issued leadsTo completedCorrectly)
```

Once true, `issued` stays true. Incorrect rejection, clearing the request, or receiving Retry cannot discharge the obligation. `completedCorrectly` requires the final reply and storage projection specified for this input. A conflicting request can complete with a correct rejection; not every transaction must commit.

Before stability, the model permits successful handling, transient errors, lost requests/replies, and crash/restart. An existing prepared projection survives crashes. The stable phase assumes continuous service availability, no further packet loss or environment-induced transient errors, and no new competing writes. The caller does not cancel, has no deadline, and keeps resending the same ordinary RPC payload. `resend` changes neither the wire retry hint nor for_update_ts, so it does not represent a complete client statement retry.

`stabilize` directly supplies eventual availability, so the model does not prove that restart/sync itself completes. Stability also does not require a faulty handler to stop returning Retry: the deliberate retry_forever implementation can loop forever with stable=true. Fairness schedules the actual handle dispatcher and does not force a success branch. An implementation that consumes and ignores requests can likewise produce a fair loop without success.

There is no MAX_ATTEMPTS or clock that keeps increasing to a bound; the finite phase state can cycle indefinitely. Quint 0.32.0 natively supports `--temporal`, with TLC checking infinite behaviors over the complete finite state graph. In the tool experiment, `--max-steps=1` still explored the full graph to depth 7, showing that this option is not a TLC search-depth bound. A timeout remains an incomplete result.

| Rule/control | Weaker check | Correct completion |
| --- | --- | --- |
| Current rule | Safety passes | Passes under a stable environment + WF |
| reject_all | storageSafety and eventuallyResponse pass | responseCorrect and correctCompletion fail |
| Ignore requests | Safety passes | Infinite handle/resend loop; liveness fails |
| retry_forever | Safety and eventuallyResponse pass | Retry replies continue without completion; liveness fails |
| Current rule without fairness | Safety passes | Handling or receipt may be postponed forever; liveness fails |

WF(handle) for one request does not automatically address starvation among multiple requests. Nor does this result promise completion if the network can drop packets forever. Batch lock cleanup of the kind discussed in #59494 is handled by the subsequent, independent [batch recovery model](batch-resolution.md). This page's single-request result does not cover that call chain or automatically form a composition proof with other profiles.

## Execution and evidence

`npm run check` includes this model's safety checks, 13 directed scenarios, response-error policies, temporal checks, and weaker-property controls. The native runtime invokes the two native entry points in driver/constraint_test.go. Passing weaker controls is reported separately and does not count as a complete model pass.

To run the progress check separately:

```sh
node_modules/.bin/quint verify cases/constraints.qnt \
  --main=constraintCurrent --backend=tlc --invariant=safety \
  --temporal=correctCompletion --apalache-version=0.56.1 \
  --tlc-config=config/tlc.json
```

For parallel checking, prefer the project runner, which assigns a separate port and Java temporary directory to each invocation. `tools/check.py` distinguishes Invariant violation from Temporal violation; the latter must contain an actual loop or permanent stuttering. The existing explore tool still answers reachability questions; its WITNESS is not a temporal-property result.

This round executed all 14 native matrix rows against pinned TiKV/client-go versions, recording the effective retry bit, TSO order, unchanged old writes, absence of lock creation on rejection, and timestamp fields equal to 0 in ordinary success replies. The 6 success cases with satisfied preconditions also completed real two-key commits. This demonstrates finite completion under selected stable schedules, not fairness of infinite executions in the real implementation.

Detailed source evidence, the frozen baseline, the temporal-capability experiment, and native records are in [/data/projects/model-checking/experiments/20260912-constraint-progress](/data/projects/model-checking/experiments/20260912-constraint-progress). Agreement between the candidate and current source does not measure unknown-bug discovery. This round began after reading the relevant source and issue background; it was not blind testing.
