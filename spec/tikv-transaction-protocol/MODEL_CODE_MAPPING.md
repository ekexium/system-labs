# Model-to-Code Mapping

This document will map every correctness-relevant Quint action to the pinned client-go, TiKV, and kvproto sources in [sources.lock.toml](./sources.lock.toml). Symbols and pinned commit URLs are authoritative; line numbers may be included only as navigation hints.

Status: skeleton. Quint action names will be added with the implementation.

## Mapping Rules

- Map behavior to the narrowest production symbol that defines its semantics.
- Record both client and server symbols when behavior is a cross-boundary contract.
- Record deliberate abstractions and omitted branches next to the mapping.
- Update this document whenever `sources.lock.toml` changes.
- Do not infer semantic coverage merely from the presence of a proto field.

## Client Transaction Coordinator

Pinned source root: `https://github.com/tikv/client-go/tree/3d4b3eae46523d676a070e7728c31e7050a603df`

Planned source anchors:

- `txnkv/transaction/txn.go` — transaction options, lifecycle, pessimistic lock entry points, and rollback.
- `txnkv/transaction/2pc.go` — committer state, batching, mode eligibility, TTL management, and top-level execution.
- `txnkv/transaction/prewrite.go` — prewrite request construction, retry, lock handling, and fallback.
- `txnkv/transaction/commit.go` — primary/secondary commit and undetermined-result handling.
- `txnkv/transaction/cleanup.go` — failed-prewrite cleanup.
- `txnkv/transaction/pessimistic.go` — pessimistic lock and rollback behavior.
- `txnkv/transaction/pipelined_flush.go` — pipelined transaction behavior.

## Client Reads and Recovery

Planned source anchors:

- `txnkv/txnsnapshot/snapshot.go` — Snapshot Isolation point and batch read semantics.
- `txnkv/txnsnapshot/scan.go` — scan semantics shared by the parameterized read model.
- `txnkv/txnlock/lock_resolver.go` — status checks, ordinary resolution, async-commit recovery, and read-side lock handling.

## TiKV MVCC and Transaction Commands

Pinned source root: `https://github.com/tikv/tikv/tree/446ad02ccb3096eb9b6f7ed2d85c73db3b0ab803`

Planned source anchors:

- `src/storage/txn/actions/prewrite.rs` — optimistic and pessimistic prewrite semantics.
- `src/storage/txn/actions/commit.rs` — lock-to-write transition and commit idempotency.
- `src/storage/txn/actions/check_txn_status.rs` — primary status, TTL expiration, rollback, and min-commit-ts push.
- `src/storage/txn/actions/cleanup.rs` — rollback-record and cleanup behavior.
- `src/storage/txn/actions/acquire_pessimistic_lock.rs` — pessimistic lock conflict behavior.
- `src/storage/txn/commands/check_secondary_locks.rs` — async-commit recovery.
- `src/storage/txn/commands/resolve_lock.rs` and related lite/read-phase commands — transaction-wide lock resolution.
- `src/storage/txn/commands/txn_heart_beat.rs` — lock TTL extension.
- `components/txn_types/src/lock.rs` — lock fields and read-conflict rules.
- `components/txn_types/src/write.rs` — committed and rollback write records.

## Wire Contract

Pinned source root: `https://github.com/pingcap/kvproto/tree/b41e86365ce0e0fba482005c0dfa5e2ca967d74c`

- `proto/kvrpcpb.proto` — transactional request, response, mutation, lock, status, action, and error fields.
- `proto/tikvpb.proto` — TiKV transaction RPC service surface.

## Model Actions

Add one subsection per Quint action using this shape:

```text
Action: <module.action>
Client symbols: <symbols or none>
TiKV symbols: <symbols or none>
Wire messages: <messages or none>
Abstraction: <what is preserved and omitted>
Checks: <check profile and witness names>
```
