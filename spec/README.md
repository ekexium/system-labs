# Model checking exploration

Latest completed research: [batch lock resolution and conditional progress](/data/projects/model-checking/BATCH_RESOLUTION_RESULTS.md). The full gate completed 188 checks, including 50 positive finite instances and 144 scenarios. The current cached-resolution path passed a real client-go/TiKV caller-chain test; the previously recorded late-prewrite implementation finding remains separate. See the [frozen acceptance report](/data/projects/model-checking/runs/20260912-batch-resolution/report.md).

Start with [txn-spec/README.md](txn-spec/README.md). The target is snapshot isolation, transaction atomicity, MVCC and real-time ordering, with RPC faults and crash/recovery profiles.

The 2026-09-12 layout cleanup and ablation completed the expected checks for 47 finite instances (4,273,981 states), 121 directed scenarios, and 32 rule mutations. The candidate model passed. Native TiKV does not include the candidate terminal-state repair, so the full gate preserves its IMPLEMENTATION_VIOLATION result.

- [Layout and ablation results](/data/projects/model-checking/READABILITY_ABLATION_RESULTS.md)
- [Frozen ablation acceptance](/data/projects/model-checking/runs/20260912-readability-ablation/report.md)
- [Model structure and boundaries](txn-spec/docs/model.md)
- [Ablation decisions](txn-spec/docs/ablation.md)
- [Earlier spec repair](/data/projects/model-checking/SPEC_FIX_RESULTS.md)
- [Project status](/data/projects/model-checking/TRACKING.md)
- [Evaluation rubric](/data/projects/model-checking/evaluation/RUBRIC.md) and [round scores](/data/projects/model-checking/evaluation/SCORES.md)

Code lives in the task worktree at `/data/code/system-labs-model-checking`; evidence lives under `/data/projects/model-checking`. Historical frozen inputs retain their original content when the current documentation changes.
