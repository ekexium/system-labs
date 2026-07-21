---
status: accepted
---

# Model Raftstore through EngineV0

The first model treats Raftstore as a fixed-region storage engine with atomic, durable per-region command batches. This keeps the model focused on the client-go ↔ TiKV transaction protocol while preserving the cross-region partial-progress boundaries that make 2PC necessary; modeling Raft proposal, commit, apply, leader transfer, split, and merge in the first version would make the state space substantially larger before the transaction semantics are established.

## Consequences

Protocol claims are conditional on EngineV0. A rejected engine operation has no effect, an applied operation is durable, and request or response uncertainty is modeled above the engine. The first model cannot find bugs caused by proposal/commit/apply timing, volatile in-memory pessimistic-lock loss or migration, or region topology changes. A later engine refinement may expose those stages without replacing the transaction protocol model.
