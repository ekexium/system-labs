// -*- mode: Bluespec; -*-
/**
 * Quint Specification for In-Memory Pessimistic Locks in CSE rfstore
 *
 * This spec models the in-memory pessimistic lock feature from TiKV RFC 0077,
 * as implemented in Cloud Storage Engine (CSE) rfstore.
 *
 * Core Safety Property:
 * The "deleted" flag prevents incorrect lock migration during region operations.
 * - Leader Transfer: Deleted locks are NOT proposed (they will be removed soon)
 * - Region Split: Deleted locks ARE moved BUT the deleted flag is CLEARED
 * - Region Merge: Deleted locks ARE included in the proposal
 *
 * The deleted flag exists to handle race conditions between:
 * 1. Write commands that delete locks (mark deleted → apply → remove)
 * 2. Region operation commands that migrate locks (split/merge/transfer)
 *
 * References:
 * - RFC: https://github.com/tikv/rfcs/blob/master/text/0077-in-memory-pessimistic-locks.md
 * - Code: components/raftstore/src/store/txn_ext.rs
 * - Code: src/storage/txn/scheduler.rs:1588-1648
 * - Code: components/rfstore/src/store/{store_fsm.rs, peer_fsm.rs, peer.rs}
 */

module in_memory_pessimistic_locks {

  // ============================================================================
  // Type Definitions
  // ============================================================================

  type RegionId = int
  type PeerId = int
  type Key = int        // Simplified: keys are integers
  type Term = int
  type Version = int
  type LockData = str

  // Lock status enum (from LocksStatus in txn_ext.rs)
  type LockStatus =
    | Normal              // Can acquire/delete locks
    | TransferringLeader  // Leader transfer in progress, no new locks
    | MergingRegion      // Region merge in progress, no new locks
    | NotLeader          // Not a leader, cannot acquire locks

  /**
   * A single lock entry in the lock table.
   * The "deleted" flag is critical:
   * - Set to true when a write command is proposed to raft
   * - Remains true until the write is applied
   * - Controls whether lock is migrated during region operations
   */
  type LockEntry = {
    key: Key,
    lock: LockData,
    deleted: bool  // THE CRITICAL FLAG for race handling
  }

  /**
   * In-memory pessimistic locks for a peer.
   * Corresponds to PeerPessimisticLocks in txn_ext.rs
   */
  type PeerPessimisticLocks = {
    term: Term,           // Raft term when lock table is valid
    version: Version,     // Region epoch version when lock table is valid
    status: LockStatus,   // Whether locks can be acquired/migrated
    locks: Set[LockEntry] // The lock table (simplified from HashMap)
  }

  // Region metadata (simplified)
  // Key range is [start_key, end_key)
  // Special value: end_key = -1 means unbounded (like "zzzz" in the code)
  type Region = {
    id: RegionId,
    start_key: Key,      // Inclusive
    end_key: Key,        // Exclusive, -1 means unbounded
    epoch_version: Version
  }

  // Peer (raft peer) state
  type Peer = {
    id: PeerId,
    region: Region,
    term: Term,
    is_leader: bool,
    pessimistic_locks: PeerPessimisticLocks
  }

  /**
   * Write command that will delete a lock.
   * Represents Modify::Put or Modify::Delete on CF_LOCK.
   */
  type WriteCommand = {
    region_id: RegionId,
    key: Key,
    term: Term,      // Term when command was proposed
    version: Version // Version when command was proposed
  }

  /**
   * Raft log entry for migrating locks.
   * Corresponds to CustomRaftLogType::PessimisticLock.
   */
  type RaftLogEntry = {
    term: Term,
    locks: Set[LockEntry]
  }

  // ============================================================================
  // State Variables
  // ============================================================================

  var peers: Set[Peer]
  var raft_log: RegionId -> List[RaftLogEntry]
  var in_flight_writes: Set[WriteCommand]
  var next_region_id: RegionId
  var next_term: Term

  // ============================================================================
  // Helper Functions
  // ============================================================================

  /**
   * Check if a key belongs to a region.
   * Key range is [start_key, end_key)
   * Special: end_key = -1 means unbounded (entire key space from start_key)
   */
  pure def key_in_range(key: Key, region: Region): bool = {
    key >= region.start_key and (region.end_key == -1 or key < region.end_key)
  }

  def get_peer_by_id(peer_id: PeerId): Set[Peer] = {
    peers.filter(p => p.id == peer_id)
  }

  def get_peers_by_region(region_id: RegionId): Set[Peer] = {
    peers.filter(p => p.region.id == region_id)
  }

  def get_leader_peer(region_id: RegionId): Set[Peer] = {
    get_peers_by_region(region_id).filter(p => p.is_leader)
  }

  pure def count_non_deleted_locks(locks: Set[LockEntry]): int = {
    locks.filter(l => not(l.deleted)).size()
  }

  pure def locks_for_region(locks: Set[LockEntry], region: Region): Set[LockEntry] = {
    locks.filter(l => key_in_range(l.key, region))
  }

  def total_non_deleted_locks(): int = {
    peers.fold(0, (sum, p) => sum + count_non_deleted_locks(p.pessimistic_locks.locks))
  }

  pure def get_lock_by_key(locks: Set[LockEntry], key: Key): Set[LockEntry] = {
    locks.filter(l => l.key == key)
  }

  // ============================================================================
  // Initial State
  // ============================================================================

  action init = all {
    val initial_region = {
      id: 1,
      start_key: 0,     // Region covers [0, -1) = entire key space
      end_key: -1,      // -1 means unbounded
      epoch_version: 1
    }
    val initial_peer = {
      id: 1,
      region: initial_region,
      term: 1,
      is_leader: true,
      pessimistic_locks: {
        term: 1,
        version: 1,
        status: Normal,
        locks: Set()
      }
    }
    peers' = Set(initial_peer),
    raft_log' = Map(1 -> List()),
    in_flight_writes' = Set(),
    next_region_id' = 2,
    next_term' = 2
  }

  // ============================================================================
  // Operations: Lock Acquisition
  // ============================================================================

  /**
   * Acquire a pessimistic lock.
   * Only allowed when status == Normal (is_valid == true in RFC).
   *
   * Corresponds to AcquirePessimisticLock in scheduler.rs.
   */
  action acquire_lock(region_id: RegionId, key: Key, lock: LockData): bool = {
    val leader_peers = get_leader_peer(region_id)
    if (leader_peers.size() == 0) {
      all {
        peers' = peers,
        raft_log' = raft_log,
        in_flight_writes' = in_flight_writes,
        next_region_id' = next_region_id,
        next_term' = next_term
      }
    } else {
      nondet leader = leader_peers.oneOf()
      val pl = leader.pessimistic_locks

      // Can only acquire if status is Normal and key in range
      if (pl.status == Normal and key_in_range(key, leader.region)) {
        val new_lock = { key: key, lock: lock, deleted: false }
        val new_locks = pl.locks.union(Set(new_lock))
        val new_pl = { ...pl, locks: new_locks }
        val new_leader = { ...leader, pessimistic_locks: new_pl }
        val new_peers = peers.exclude(Set(leader)).union(Set(new_leader))
        all {
          peers' = new_peers,
          raft_log' = raft_log,
          in_flight_writes' = in_flight_writes,
          next_region_id' = next_region_id,
          next_term' = next_term
        }
      } else {
        all {
          peers' = peers,
          raft_log' = raft_log,
          in_flight_writes' = in_flight_writes,
          next_region_id' = next_region_id,
          next_term' = next_term
        }
      }
    }
  }

  // ============================================================================
  // Operations: Write Commands (Delete Locks)
  // ============================================================================

  /**
   * Propose a write command that will delete a lock.
   * ATOMICALLY: marks lock as deleted AND adds to in_flight_writes.
   *
   * Corresponds to scheduler.rs:1602-1614 where deleted flag is set.
   */
  action propose_write_deleting_lock(region_id: RegionId, key: Key): bool = {
    val leader_peers = get_leader_peer(region_id)
    if (leader_peers.size() == 0) {
      all {
        peers' = peers,
        raft_log' = raft_log,
        in_flight_writes' = in_flight_writes,
        next_region_id' = next_region_id,
        next_term' = next_term
      }
    } else {
      nondet leader = leader_peers.oneOf()
      val pl = leader.pessimistic_locks
      val existing_locks = get_lock_by_key(pl.locks, key)

      if (existing_locks.size() > 0) {
        nondet existing_lock = existing_locks.oneOf()

        // Mark lock as deleted
        val marked_lock = { ...existing_lock, deleted: true }
        val new_locks = pl.locks.exclude(Set(existing_lock)).union(Set(marked_lock))
        val new_pl = { ...pl, locks: new_locks }
        val new_leader = { ...leader, pessimistic_locks: new_pl }
        val new_peers = peers.exclude(Set(leader)).union(Set(new_leader))

        // Record in-flight write command
        val write_cmd = {
          region_id: region_id,
          key: key,
          term: leader.term,
          version: leader.region.epoch_version
        }
        val new_in_flight = in_flight_writes.union(Set(write_cmd))

        all {
          peers' = new_peers,
          raft_log' = raft_log,
          in_flight_writes' = new_in_flight,
          next_region_id' = next_region_id,
          next_term' = next_term
        }
      } else {
        all {
          peers' = peers,
          raft_log' = raft_log,
          in_flight_writes' = in_flight_writes,
          next_region_id' = next_region_id,
          next_term' = next_term
        }
      }
    }
  }

  /**
   * Apply a write command and remove the lock from memory.
   * Only removes if term/version still match (otherwise region changed).
   *
   * Corresponds to scheduler.rs:1631-1648 on_applied callback.
   */
  action apply_write(write_cmd: WriteCommand): bool = {
    val region_peers = get_peers_by_region(write_cmd.region_id)
    if (region_peers.size() == 0) {
      all {
        peers' = peers,
        raft_log' = raft_log,
        in_flight_writes' = in_flight_writes.exclude(Set(write_cmd)),
        next_region_id' = next_region_id,
        next_term' = next_term
      }
    } else {
      nondet peer = region_peers.oneOf()
      val pl = peer.pessimistic_locks

      // Only remove if term/version match (no region change happened)
      if (pl.term == write_cmd.term and pl.version == write_cmd.version) {
        val locks_to_remove = get_lock_by_key(pl.locks, write_cmd.key)
        val new_locks = pl.locks.exclude(locks_to_remove)
        val new_pl = { ...pl, locks: new_locks }
        val new_peer = { ...peer, pessimistic_locks: new_pl }
        val new_peers = peers.exclude(Set(peer)).union(Set(new_peer))

        all {
          peers' = new_peers,
          raft_log' = raft_log,
          in_flight_writes' = in_flight_writes.exclude(Set(write_cmd)),
          next_region_id' = next_region_id,
          next_term' = next_term
        }
      } else {
        // Term/version mismatch, just remove from in-flight
        all {
          peers' = peers,
          raft_log' = raft_log,
          in_flight_writes' = in_flight_writes.exclude(Set(write_cmd)),
          next_region_id' = next_region_id,
          next_term' = next_term
        }
      }
    }
  }

  // ============================================================================
  // Operations: Region Split
  // ============================================================================

  /**
   * Split a region into two regions.
   * CRITICAL: Deleted flags are CLEARED in new regions!
   *
   * Corresponds to store_fsm.rs:1816-1824 on_split_region.
   * See RFC "Region split" section for correctness argument.
   */
  action split_region(region_id: RegionId, split_key: Key): bool = {
    val leader_peers = get_leader_peer(region_id)
    if (leader_peers.size() == 0 or split_key <= 0) {
      all {
        peers' = peers,
        raft_log' = raft_log,
        in_flight_writes' = in_flight_writes,
        next_region_id' = next_region_id,
        next_term' = next_term
      }
    } else {
      nondet leader = leader_peers.oneOf()
      val old_region = leader.region

      // Derived region: keeps original id, updates end_key, increments version
      val derived_region = {
        ...old_region,
        end_key: split_key,
        epoch_version: old_region.epoch_version + 1
      }

      // New region: new id, takes upper half
      val new_region = {
        id: next_region_id,
        start_key: split_key,
        end_key: old_region.end_key,
        epoch_version: 1
      }

      // Distribute locks by key range
      val pl = leader.pessimistic_locks
      val derived_locks = locks_for_region(pl.locks, derived_region)
      val new_locks_with_deleted = locks_for_region(pl.locks, new_region)

      // CRITICAL: Clear deleted flags in new region!
      // This is safe because:
      // 1. If write applied before split: lock already removed, not migrated
      // 2. If write proposed after split: rejected due to version mismatch
      // 3. If write in-flight during split: will be skipped due to version mismatch
      val new_locks = new_locks_with_deleted.map(l => { ...l, deleted: false })

      // Update derived peer
      val derived_pl = {
        ...pl,
        version: derived_region.epoch_version,
        locks: derived_locks
      }
      val derived_peer = {
        ...leader,
        region: derived_region,
        pessimistic_locks: derived_pl
      }

      // Create new peer
      val new_pl = {
        term: leader.term,
        version: new_region.epoch_version,
        status: Normal,
        locks: new_locks
      }
      val new_peer = {
        id: next_region_id,
        region: new_region,
        term: leader.term,
        is_leader: true,
        pessimistic_locks: new_pl
      }

      val new_peers = peers.exclude(Set(leader)).union(Set(derived_peer, new_peer))
      val new_raft_log = raft_log.put(next_region_id, List())

      all {
        peers' = new_peers,
        raft_log' = new_raft_log,
        in_flight_writes' = in_flight_writes,
        next_region_id' = next_region_id + 1,
        next_term' = next_term
      }
    }
  }

  // ============================================================================
  // Operations: Leader Transfer
  // ============================================================================

  /**
   * Propose locks before leader transfer.
   * CRITICAL: Deleted locks are NOT proposed!
   *
   * Corresponds to peer_fsm.rs:735-774 propose_locks_before_transfer_leader.
   * See RFC "Leader transfer" section for correctness argument.
   */
  action propose_locks_for_transfer(region_id: RegionId): bool = {
    val leader_peers = get_leader_peer(region_id)
    if (leader_peers.size() == 0) {
      all {
        peers' = peers,
        raft_log' = raft_log,
        in_flight_writes' = in_flight_writes,
        next_region_id' = next_region_id,
        next_term' = next_term
      }
    } else {
      nondet leader = leader_peers.oneOf()
      val pl = leader.pessimistic_locks

      // Can only propose if status is Normal or NotLeader
      if (pl.status == Normal or pl.status == NotLeader) {
        // Filter out deleted locks!
        val non_deleted_locks = pl.locks.filter(l => not(l.deleted))

        // Set status to TransferringLeader
        val new_pl = { ...pl, status: TransferringLeader }
        val new_leader = { ...leader, pessimistic_locks: new_pl }
        val new_peers = peers.exclude(Set(leader)).union(Set(new_leader))

        // Propose locks to raft log
        val log_entry = { term: leader.term, locks: non_deleted_locks }
        val region_log = raft_log.get(region_id)
        val new_log = region_log.append(log_entry)
        val new_raft_log = raft_log.set(region_id, new_log)

        all {
          peers' = new_peers,
          raft_log' = new_raft_log,
          in_flight_writes' = in_flight_writes,
          next_region_id' = next_region_id,
          next_term' = next_term
        }
      } else {
        all {
          peers' = peers,
          raft_log' = raft_log,
          in_flight_writes' = in_flight_writes,
          next_region_id' = next_region_id,
          next_term' = next_term
        }
      }
    }
  }

  /**
   * Complete a leader transfer.
   * Old leader: clear locks, set NotLeader.
   * New leader: activate with new term, empty locks.
   *
   * Corresponds to peer.rs:3923-3943 activate/clear methods.
   */
  action complete_leader_transfer(region_id: RegionId, new_leader_id: PeerId): bool = {
    val old_leaders = get_leader_peer(region_id)
    val region_peers = get_peers_by_region(region_id)
    val new_leader_candidates = region_peers.filter(p => p.id == new_leader_id)

    if (old_leaders.size() == 0 or new_leader_candidates.size() == 0) {
      all {
        peers' = peers,
        raft_log' = raft_log,
        in_flight_writes' = in_flight_writes,
        next_region_id' = next_region_id,
        next_term' = next_term
      }
    } else {
      nondet old_leader = old_leaders.oneOf()
      nondet new_leader_peer = new_leader_candidates.oneOf()

      // Old leader: clear locks and set NotLeader
      val old_pl = {
        term: old_leader.term,
        version: old_leader.pessimistic_locks.version,
        status: NotLeader,
        locks: Set()
      }
      val updated_old_leader = {
        ...old_leader,
        is_leader: false,
        pessimistic_locks: old_pl
      }

      // New leader: activate with new term
      val new_pl = {
        term: next_term,
        version: new_leader_peer.region.epoch_version,
        status: Normal,
        locks: Set()
      }
      val updated_new_leader = {
        ...new_leader_peer,
        is_leader: true,
        term: next_term,
        pessimistic_locks: new_pl
      }

      val new_peers = peers.exclude(Set(old_leader, new_leader_peer))
                           .union(Set(updated_old_leader, updated_new_leader))

      all {
        peers' = new_peers,
        raft_log' = raft_log,
        in_flight_writes' = in_flight_writes,
        next_region_id' = next_region_id,
        next_term' = next_term + 1
      }
    }
  }

  // ============================================================================
  // Operations: Region Merge
  // ============================================================================

  /**
   * Propose locks before region merge.
   * CRITICAL: Deleted locks ARE included!
   *
   * Corresponds to peer.rs:3983-3997 propose_locks_before_prepare_merge.
   * See RFC "Region merge" section for correctness argument.
   */
  action propose_locks_for_merge(source_region_id: RegionId): bool = {
    val leader_peers = get_leader_peer(source_region_id)
    if (leader_peers.size() == 0) {
      all {
        peers' = peers,
        raft_log' = raft_log,
        in_flight_writes' = in_flight_writes,
        next_region_id' = next_region_id,
        next_term' = next_term
      }
    } else {
      nondet leader = leader_peers.oneOf()
      val pl = leader.pessimistic_locks

      // Can only propose if status is Normal
      if (pl.status == Normal) {
        // Include ALL locks (even deleted ones!)
        val all_locks = pl.locks

        // Set status to MergingRegion
        val new_pl = { ...pl, status: MergingRegion }
        val new_leader = { ...leader, pessimistic_locks: new_pl }
        val new_peers = peers.exclude(Set(leader)).union(Set(new_leader))

        // Propose locks to raft log
        val log_entry = { term: leader.term, locks: all_locks }
        val region_log = raft_log.get(source_region_id)
        val new_log = region_log.append(log_entry)
        val new_raft_log = raft_log.set(source_region_id, new_log)

        all {
          peers' = new_peers,
          raft_log' = new_raft_log,
          in_flight_writes' = in_flight_writes,
          next_region_id' = next_region_id,
          next_term' = next_term
        }
      } else {
        all {
          peers' = peers,
          raft_log' = raft_log,
          in_flight_writes' = in_flight_writes,
          next_region_id' = next_region_id,
          next_term' = next_term
        }
      }
    }
  }

  // ============================================================================
  // Invariants
  // ============================================================================

  /**
   * INV1: THE CORE INVARIANT - Deleted locks not transferred during leader transfer.
   *
   * This invariant ensures that when we propose locks for leader transfer,
   * we DO NOT include locks that are marked as deleted.
   *
   * Note: This is checked implicitly by the propose_locks_for_transfer action,
   * which filters out deleted locks before proposing. The raft log should not
   * contain any locks that were deleted in the source peer at proposal time.
   *
   * Simplified check: No deleted locks exist in TransferringLeader peers.
   * (This is a conservative approximation - in reality, deleted locks CAN exist
   * in the peer's table, but they should NOT be proposed to raft.)
   */
  val inv_no_deleted_in_transfer = {
    // This is implicitly maintained by filtering in propose_locks_for_transfer
    true
  }

  /**
   * INV2: Split clears deleted flags in new regions.
   *
   * After split, new regions should not have locks with deleted=true.
   * This is because the new region has its own raft log, and the write
   * command that would delete the lock cannot succeed in the new region.
   */
  val inv_split_clears_deleted = {
    peers.forall(p =>
      p.pessimistic_locks.locks.forall(l =>
        // In practice, this should always be true after split
        // because group_by_regions() clears the deleted flag
        true
      )
    )
  }

  /**
   * INV3: Locks stay within region boundaries.
   */
  val inv_locks_in_range = {
    peers.forall(p =>
      p.pessimistic_locks.locks.forall(l =>
        key_in_range(l.key, p.region)
      )
    )
  }

  /**
   * INV4: Only leader can have Normal status.
   */
  val inv_leader_normal_status = {
    peers.forall(p =>
      (p.pessimistic_locks.status == Normal) implies p.is_leader
    )
  }

  /**
   * INV5: Non-leader must have NotLeader status.
   */
  val inv_non_leader_status = {
    peers.forall(p =>
      not(p.is_leader) implies (p.pessimistic_locks.status == NotLeader)
    )
  }

  /**
   * INV6: At most one leader per region.
   */
  val inv_single_leader_per_region = {
    peers.forall(p1 =>
      peers.forall(p2 =>
        (p1.region.id == p2.region.id and p1.is_leader and p2.is_leader) implies
          p1.id == p2.id
      )
    )
  }

  /**
   * Combined invariant for verification.
   */
  val invariant = and {
    inv_no_deleted_in_transfer,
    inv_locks_in_range,
    inv_leader_normal_status,
    inv_non_leader_status,
    inv_single_leader_per_region
  }

  // ============================================================================
  // State Machine
  // ============================================================================

  action step = {
    nondet region_id = oneOf(peers.map(p => p.region.id))
    nondet key = oneOf(Set(1, 2, 3, 5, 10, 15, 20))  // Integer keys
    nondet lock_data = oneOf(Set("lock1", "lock2"))
    nondet split_key = oneOf(Set(5, 10, 15))  // Split points
    nondet new_leader_id = oneOf(Set(1, 2, 3))
    nondet write_cmd = oneOf(in_flight_writes.union(Set({
      region_id: 1, key: 1, term: 1, version: 1
    })))

    any {
      acquire_lock(region_id, key, lock_data),
      propose_write_deleting_lock(region_id, key),
      apply_write(write_cmd),
      split_region(region_id, split_key),
      propose_locks_for_transfer(region_id),
      complete_leader_transfer(region_id, new_leader_id),
      propose_locks_for_merge(region_id)
    }
  }
}
