# TiKV Transaction Protocol

This context describes the language used by the executable model of the classic client-go ↔ TiKV transaction protocol. It excludes TiDB SQL-layer transaction semantics.

## Language

**Transaction Protocol**:
The client-go and TiKV interactions that execute, determine, and recover a Snapshot Isolation transaction.
_Avoid_: TiDB SQL transaction protocol, SQL transaction engine

**Transaction**:
A unit identified by a start timestamp whose reads share a snapshot and whose writes reach one final decision.
_Avoid_: request, statement, batch

**Transaction Decision**:
The final outcome of a transaction: committed at one commit timestamp, or rolled back.
_Avoid_: transaction state, RPC result

**Primary**:
The designated transaction key used to coordinate outcome determination and recovery.
_Avoid_: primary region, first batch

**Secondary**:
Any transaction key other than its Primary.
_Avoid_: follower, replica

**Recovery Evidence**:
Lock and write records, status responses, and resolver-local copies of those
responses used to determine a Transaction Decision. An observational decision
cache is not Recovery Evidence.
_Avoid_: target coordinator state, ghost decision oracle

**Resolved-Lock Bypass**:
A Snapshot Read exemption for a transaction proven not to have a visible
version at that read timestamp, including rollback or a commit constrained
after the snapshot. It does not mean every physical lock has been removed and
is distinct from access through a committed lock whose version is visible.
_Avoid_: resolved transaction, lock cleanup

**Snapshot Read**:
A read that selects committed versions relative to one read timestamp.
_Avoid_: latest read, linearizable read

**Committed-Version Visibility**:
The rule that a Snapshot Read returns the newest committed version whose commit timestamp does not exceed the read timestamp.
_Avoid_: write-after-read consistency, read-after-write consistency

**Workload**:
A collection of user-level transaction intents, such as reads, writes, locks, commits, and rollbacks.
_Avoid_: RPC script, protocol trace

**Directed Workload**:
A parameterized Workload family shaped to reach a particular protocol interaction while leaving scheduling and fault interleavings nondeterministic.
_Avoid_: adversarial template, fixed trace

**Check Profile**:
A bounded model-checking configuration that selects a Workload family, bounds, fault parameters, and properties without redefining protocol semantics.
_Avoid_: server profile, protocol variant
