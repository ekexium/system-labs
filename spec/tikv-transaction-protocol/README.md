# TiKV Transaction Protocol Quint Model

This project will model-check the classic client-go ↔ TiKV Snapshot Isolation transaction protocol in Quint. Its primary purpose is to find protocol bugs.

Status: planning. No protocol correctness claim is made yet.

## Planning Documents

- [CONTEXT.md](./CONTEXT.md) — canonical project language
- [PLAN.md](./PLAN.md) — scope, architecture, delivery plan, and acceptance criteria
- [COVERAGE.md](./COVERAGE.md) — feature and property coverage ledger
- [MODEL_CODE_MAPPING.md](./MODEL_CODE_MAPPING.md) — mapping from model behavior to pinned production code
- [sources.lock.toml](./sources.lock.toml) — pinned source and tool versions
- [ADR 0001](./docs/adr/0001-model-raftstore-through-engine-v0.md) — initial Raftstore abstraction boundary
