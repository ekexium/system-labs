# TiKV Transaction Protocol Quint Model

This project model-checks the classic client-go ↔ TiKV Snapshot Isolation
transaction protocol in Quint. Its primary purpose is to find protocol bugs.

Status: first-release bounded model complete. The pinned `npm run release`
gate passed on 2026-07-22.

The result is conditional on [EngineV0](./docs/adr/0001-model-raftstore-through-engine-v0.md),
the finite Check Profile bounds, and the documented exclusions. It establishes
the listed safety properties within those bounds; it does **not** claim
whole-history Snapshot Isolation verification.

## Model

- `quint/core.qnt` — shared client, transport, server, and fault transitions
- `quint/mvcc.qnt` — EngineV0 transaction-command semantics
- `quint/coordinator.qnt` — client coordination, retry, commit, and recovery
- `quint/client.qnt` and `quint/safety.qnt` — lightweight shared client-state
  helpers and core decision/timestamp properties used by simulation and
  Apalache profiles
- `quint/profiles/` — required-witness simulations and compact Apalache profiles
- `quint/*Tests.qnt` — deterministic behavior scenarios

## Verification

Install the exact lockfile and run the complete gate:

```sh
npm ci
npm run release
```

`npm run check` performs offline source/mapping validation, typechecks all
executable entries, runs deterministic scenarios, and requires every
simulation witness. `npm run verify` runs all pinned Apalache checks and emits
counterexamples under `build/traces/`. Fast push/PR and scheduled/manual deep
workflows live in `.github/workflows/`.

## Project Documents

- [CONTEXT.md](./CONTEXT.md) — canonical project language
- [PLAN.md](./PLAN.md) — scope, architecture, delivery plan, and acceptance criteria
- [COVERAGE.md](./COVERAGE.md) — feature and property coverage ledger
- [MODEL_CODE_MAPPING.md](./MODEL_CODE_MAPPING.md) — mapping from model behavior to pinned production code
- [sources.lock.toml](./sources.lock.toml) — pinned source and tool versions
- [ADR 0001](./docs/adr/0001-model-raftstore-through-engine-v0.md) — initial Raftstore abstraction boundary
- [ADR 0002](./docs/adr/0002-separate-physical-time-from-timestamps.md) — physical-time and timestamp abstraction
