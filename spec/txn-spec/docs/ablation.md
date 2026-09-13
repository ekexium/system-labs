# Ablation analysis: which complexity is worth retaining

This round uses the frozen inputs from the 2026-09-12 repair acceptance as its baseline. The criterion is which behavior, detection capability, or understandability would be lost by removal; fewer states or more passing reports are not inherently better. Original inputs, patches, commands, logs, and summaries are in the [project experiment directory](/data/projects/model-checking/experiments/20260912-ablation).

## Adopted simplifications

| Item | Evidence | Decision |
| --- | --- | --- |
| Set of all terminal reply history | The single-key candidate dropped from 36,214 to 19,830 states (45.2%); the actual counterexample and incorrect ACKs remained detectable | Replace with a monotone Boolean and retain the independent reply property |
| 3 unused model actions | Across all 12 model files, only their definitions appeared, with no step/profile/run callers; all files typechecked after removal in a copy | Remove retryPrewriteRequest, observePrimary, resetRecovery, and obsolete source mappings |
| Maintenance loop launching a separate external agent | Duplicated the existing worktree + gate workflow; a simulation with agent=0, npm=0, gate=2 incorrectly reported VALIDATION_FAILED | Remove maintain.propose; retain source scan, record-baseline, and normal checks |
| Mixed file locations and responsibilities | The 12 Quint files were textually identical after relocation except for import paths; AST comparison covered 62 Go declarations / 50 function bodies | Group into models/cases/config/tools/tests/driver/docs; separate CLI, RPC/replay, and coordinator files |

Duplicate execution of two currently identical pairs of TLC instances took a combined 10.99 seconds in the old report. This round tried deduplication and then reverted it for the reasons below. Only default model-file paths changed in Go; other function behavior remained unchanged. The directory reorganization added no runner class, plugin framework, external service, or additional coordinator.

### Why a Boolean can replace history

The old observation state was a set H, with the property `forall(r in H, validReply(r))`. The new state stores v: initially true; recording a reply updates it to `v AND validReply(r)`; other actions preserve v. This update relation keeps v equal to the old property. Neither representation participates in protocol action guards, and expected reply validity still comes from the durable record before execution.

This compresses observation state for the current safety queries; it does not retain arbitrary queries over the complete reply history. Counterexamples still preserve protocol states and actions around the first failure. Another variant, recording only the first incorrect reply, also had 19,830 states in the positive check and could preserve the incorrect payload. It is retained as a diagnostic trade-off comparison; this round adopted the smaller Boolean representation.

## Why the deduplication experiment was reverted

`twoPC` / `pendingSecondary` and `asyncThreeKeys` / `replayAsyncThreeKeys` currently have identical bindings. Skipping the latter instance of each pair required ensuring that these independent declarations remain equivalent in the future. Independent review found three constructions that the new comparator failed to distinguish: ignored whitespace inside strings, a parameter depending on a local target, and nested closing parentheses truncating the body early. These constructions pass Quint typechecking, so typechecking alone cannot catch the errors.

Saving 10.99 seconds did not justify maintaining a more complex Quint equivalence parser. This round removed the comparator and restored all 47 direct safety checks; query and replay checks had remained throughout. Duplicate current bindings are an observed fact, but deduplication is not part of the adopted simplifications. See the [audit and interruption records](/data/projects/model-checking/experiments/20260912-ablation/interrupted-alias-review/STATUS.json).

## Unacceptable simplifications

| Ablation | Observed result | What was lost |
| --- | --- | --- |
| Preserve cache across a crash | The current incorrect rule exhaustively passed with 22,390 states | The cache-loss trigger in this profile; the implementation was not fixed |
| Do not execute late prewrite for committed transactions | The current incorrect rule exhaustively passed with 19,830 states | The very class of old requests being checked |
| Remove reply observations/properties | The incorrect-ACK mutant exhaustively passed with 49,526 states | Return-value validation; correct lock cleanup does not imply a correct ACK |
| Remove repair inputs with existing invalid locks | With cleanup logic removed, the clean initial state still exhaustively passed with 36,214 states; the existing-invalid-lock scenario failed | Only prevention could be proved; repair of an existing invalid state could no longer be checked |

Fault ablation covered 5 question groups and 15 cases, all finishing within 120 seconds with one worker / 2 GiB and no timeouts. See [all paired results](/data/projects/model-checking/experiments/20260912-ablation/fault-model/README.md). EXHAUSTIVE_PASS counts the complete state space of that finite instance; VIOLATION counts only the search performed before finding a counterexample. They cannot be compared directly as a reduction in state space. Each wall time includes startup cost, and timings were not repeated, so no stable throughput improvement is claimed.

### Duplicate execution and retry are distinct

Restricting each prewrite packet to at most one execution made the 1-attempt profile pass. Applying the same change to the 2-attempt profile still found a counterexample: the initial request remains in the network while the retry executes first and completes commit; after cache loss, the initial request executes for the first time. This path requires no repeated execution of the same packet. Removing a behavior and obtaining a pass in a small domain does not establish that the real system is free of that class of error.

## Overlapping properties are not necessarily removable

The original Quint predicates were evaluated 792 times over 88 historical states from the 13 original core mutants. In the shortest-witness matrix, atomicOutcome, consistentTimestamp, and timestampsValid were not violated, but this does not prove they are unnecessary.

For example, the same rollback-fence mutant was detected by locksRespectDecisions at depth 3 / 10 states; checking only atomicOutcome also detected it, at depth 8 / 576 states. The properties observe different consequences of the same error and detect them at different times. A single set-cover calculation over shortest witnesses is not a basis for deleting properties. This round therefore retained the original invariants, repair from invalid states, and independent reply checks. See the [matrix, additional searches, and raw states](/data/projects/model-checking/experiments/20260912-ablation/properties-and-surface/README.md).

## Retained maintenance costs and limits of the conclusions

The local post-commit contract helps explain source branches in isolation; shared operation-level scenarios check the repair actually used by the composed models. Keeping both layers has a synchronization cost, but both remain for now: passing only the local toy repair is insufficient. Python's directed replay schedules also remain. They provide the explicit actions and parameters required for native replay without adding protocol decisions. Any future move to Quint scenarios must preserve this replay information.

This round identified some unnecessary complexity, mainly in observation history, dead code, and the surrounding workflow. There is no evidence supporting removal of declared fault behavior or core properties. The ablation is not a proof that the model is minimal: a finite set of known challenges cannot guarantee that every unknown bug remains detectable. See [project status](/data/projects/model-checking/TRACKING.md) for the final full acceptance results after reorganization.
