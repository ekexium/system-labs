---
status: accepted
---

# Separate Physical Time from Ordered Timestamps

The model represents a timestamp as bounded physical and logical components and
keeps physical time as separate state. TSO issuance increases the logical
component at the current physical time; explicit clock advancement increases
physical time. Timestamp ordering is lexicographic.

TiKV expires a lock by comparing `lock.ts.physical() + lock.ttl` with
`current_ts.physical()`. Treating each TSO issuance as elapsed TTL time would
therefore admit premature-expiration traces that production cannot execute.
TTL and heartbeat lifetime use only physical components. MVCC ordering,
`forUpdateTS`, `minCommitTS`, and commit timestamps use the complete ordered
timestamp. `TTL = 0` remains the explicit unconditional-resolution protocol.

## Consequences

Check Profiles bound physical and logical domains independently. A profile must
allow multiple logical timestamps at one physical time when it checks timestamp
ordering or concurrent transactions. Time may advance independently of message,
client, and server actions, so expiration and heartbeat races remain explicit.
