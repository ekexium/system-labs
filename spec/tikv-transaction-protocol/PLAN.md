# TiKV Transaction Protocol Quint Model Plan

Status: accepted planning baseline. Implementation has not started.

## Goal

Build a Quint model of the classic client-go ↔ TiKV Snapshot Isolation transaction protocol, primarily to find protocol bugs. The first released model must cover every correctness-visible transaction behavior reachable in the pinned classic baseline, subject to the explicit lower-layer assumptions and exclusions below.

Protocol coverage and property coverage are separate. The protocol is not released as complete until the [coverage ledger](./COVERAGE.md) is complete, while properties may be added incrementally. Until a history-based Snapshot Isolation property exists, the project must not claim that it has verified Snapshot Isolation as a whole.

## Baseline and Traceability

The model targets immutable client-go, TiKV, and kvproto revisions recorded in [sources.lock.toml](./sources.lock.toml). Source repositories are not vendored or included as submodules.

Every correctness-relevant model action must be linked to pinned production symbols in [MODEL_CODE_MAPPING.md](./MODEL_CODE_MAPPING.md). Refreshing the baseline is an explicit change that requires reviewing the coverage ledger and model/code mapping.

## Scope

The model includes all correctness-visible classic transaction behavior reachable through the pinned client-go and TiKV revisions, including:

- Snapshot Isolation reads;
- optimistic and pessimistic transactions;
- normal 2PC, 1PC, async commit, and their fallbacks;
- primary/secondary coordination and recovery;
- TTL, heartbeat, min/max commit timestamp, and max-ts behavior;
- lock wait, timeout, wake-up, deadlock, cleanup, and resolution;
- correctness-visible mutation, assertion, and constraint semantics;
- large and pipelined transactions;
- shared, aggressive, and fair locking when supported by the pinned classic baseline;
- region batching, partial progress, retries, duplicated requests, lost responses, and undetermined outcomes.

Semantically equivalent API shapes may share parameterized actions. For example, point reads, batch reads, and scans share the same committed-version selection semantics while retaining any correctness-relevant lock-handling differences.

The authoritative exclusions are listed in [COVERAGE.md](./COVERAGE.md).

## Architecture

### Protocol Core

There is one shared protocol core. Check Profiles may restrict workloads, bounds, faults, and properties, but may not redefine client or server semantics.

The core is divided by semantic responsibility:

- shared types and bounded identifiers;
- EngineV0;
- MVCC state and operations;
- TiKV transaction commands;
- client-go coordinator state;
- lock resolver and read path;
- TSO and logical time;
- asynchronous network and faults;
- observable transaction history;
- properties.

Intermediate implementation commits may cover only part of the protocol, but they remain drafts and must not be presented as a complete model.

### EngineV0

EngineV0 has a fixed set of regions and a fixed key-to-region mapping. A command batch within one region applies atomically and durably or is rejected without effect. The engine never makes an entire cross-region transaction atomic.

Raft proposal, commit, apply, volatile pessimistic-lock migration, and topology changes are deferred. The rationale and consequences are recorded in [ADR 0001](./docs/adr/0001-model-raftstore-through-engine-v0.md).

### Command Atomicity

A TiKV transaction command is one atomic server action under EngineV0. Client send, network delivery, server execution, response delivery, and client response handling are separate actions so failures and interleavings remain visible.

### Timestamp and TTL

`Timestamp` and `clock` are integers. TSO issuance returns strictly increasing timestamps. Time advancement and timestamp issuance advance the same abstract ordering domain.

TTL expiration preserves the production comparison shape with scaled values:

```text
lock.ts + lock.ttl < currentTS
```

`callerStartTS` remains distinct from `currentTS`. TTL values come from a small bounded set rather than production millisecond constants. `TTL = 0` retains its special unconditional-resolution meaning.

### NetworkV0

The network is unordered, lossy, and duplicating by default.

- Every RPC attempt has a unique attempt identifier.
- A request may be delivered and executed multiple times within a configured duplication bound.
- A request may be lost before execution.
- A response may be delivered, lost, reordered, or duplicated.
- The client accepts only the first terminal response for one attempt identifier.
- A client retry creates a new attempt identifier.
- A coordinator may stop permanently at any protocol state.

Network duplication is deliberately stronger than ordinary gRPC/TCP delivery guarantees. Traces should expose whether a violation depends on automatic duplication.

## Workloads and Checks

A Workload contains user-level transaction intent: begin, read, write, lock, commit, and rollback. It does not issue transaction RPCs or choose protocol transitions directly; the client-go model performs primary selection, batching, eligibility checks, fallback, RPCs, retries, and cleanup.

The suite combines:

- generated Workloads over small bounded domains;
- Directed Workloads that shape high-risk interactions while leaving scheduling and faults nondeterministic;
- deterministic scenario tests for individual protocol semantics.

Quint's global step relation chooses among enabled client, network, server, clock, and failure actions. There is no separate model scheduler. Message reordering, loss, and duplication must be represented explicitly in network state and actions.

Each Check Profile selects a Workload family, finite bounds, fault bounds, verification depth, and properties. Bounds are profile-specific. Initial targets include two or three transactions, two or three keys, one or two regions, small value and TTL domains, bounded retries, and at most one additional automatic copy per message. Exact bounds are tuned from measured state spaces and recorded with results.

## Initial Properties

The first property set checks:

- a transaction is not both committed and rolled back;
- all committed writes of one transaction use one commit timestamp;
- a read does not return an uncommitted value;
- a Snapshot Read returns the newest committed version with `commitTS <= readTS`;
- secondary resolution agrees with the transaction decision determined through the primary/recovery protocol.

The model must not require all keys to be physically committed simultaneously. A committed primary with locked secondaries is a legal intermediate 2PC state; correctness is about the final decision and observable reads.

Observable begin, read, write, commit-return, and abort events are recorded from the start so stronger history properties can be added without redesigning the protocol state.

## Verification Strategy

Every covered feature requires:

- a model/code mapping;
- a reachability witness;
- a deterministic scenario test;
- a bounded Check Profile;
- fallback and error-path coverage where relevant.

The toolchain uses:

- parse and type checking for every change;
- deterministic Quint tests;
- simulation with fixed seeds and reachability witnesses;
- bounded Apalache verification per Check Profile;
- ITF counterexample output for diagnosis and reproduction.

CI should have a fast tier for parsing, type checking, tests, simulations, and shallow checks, plus a deep manual or scheduled tier for the full bounded suite.

## Delivery Order

All stages before the release gate are drafts.

1. Bootstrap the project, pin tools and sources, and validate the source manifest.
2. Add shared types, EngineV0, TSO/clock, NetworkV0, history, and a minimal check harness.
3. Implement and test MVCC records and TiKV command semantics.
4. Implement the client-go coordinator, batching, retries, cleanup, reads, and lock resolution.
5. Add protocol modes in dependency order: normal 2PC, pessimistic behavior, lifetime management, 1PC, async commit/recovery, and advanced classic modes.
6. Add generated and Directed Workloads, including mixed-mode interactions.
7. Complete the initial properties, witnesses, Check Profiles, and counterexample reporting.
8. Audit every coverage entry and production mapping against the pinned sources.
9. Enable fast and deep verification workflows and declare v1 only after the release gate passes.

## Release Gate

The first model release requires:

- every in-scope coverage entry complete;
- every modeled action traceable to pinned production semantics or an explicit abstraction;
- all initial properties passing in every applicable Check Profile;
- witnesses demonstrating that feature, fallback, fault, and recovery paths are reachable;
- deterministic scenario tests for correctness-relevant command outcomes;
- reproducible pinned Quint and Apalache versions;
- bounded assumptions and exclusions visible in check output and documentation;
- counterexamples exportable as ITF traces;
- no inherited correctness claims from the existing Stateright model or other Quint specifications.

## Principal Risks

### State-space explosion

Full protocol semantics, retries, and automatic duplication create large message spaces. Mitigate this with shared semantics, profile-specific bounds, Directed Workloads, symmetry-conscious identifiers, and tiered checks rather than weakening the protocol core.

### Vacuous coverage

A feature can exist in code but remain unreachable. Require witnesses and scenario tests before marking it covered.

### Model/source drift

A manually maintained model can become stale or reproduce a misunderstanding. Pin source revisions, maintain symbol-level mappings, and review the complete coverage ledger on every baseline update.

### Hidden lower-layer bugs

EngineV0 cannot expose Raftstore timing, topology, or volatile-lock bugs. Keep claims conditional on EngineV0 and refine the engine as a separate later phase.

### Over-strong network assumptions

Automatic message duplication may produce traces that ordinary gRPC would suppress. Keep the stronger model as requested, but make duplication visible in traces so applicability can be assessed.

## Deferred Work

After the first release:

- refine EngineV0 with proposal, commit, apply, leader, split, and merge behavior;
- add a history-based Snapshot Isolation checker;
- add real-time visibility and liveness properties;
- model multiple keyspace timestamp domains;
- replay selected model traces against client-go and TiKV implementations.
