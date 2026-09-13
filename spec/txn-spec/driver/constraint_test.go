package main

import (
	"fmt"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/pingcap/kvproto/pkg/kvrpcpb"
	"github.com/tikv/client-go/v2/tikv"
	"github.com/tikv/client-go/v2/tikvrpc"
	"github.com/tikv/client-go/v2/txnkv"
)

// These request-level checks distinguish the existing snapshot-based deferred
// constraint contract from the current-read contract of a retried unheld key.
// The index role is supplied by the caller; no SQL execution is claimed here.
func constraintTimestamp(t *testing.T, c *txnkv.Client) uint64 {
	t.Helper()
	ts, err := c.GetTimestamp(ctx)
	if err != nil {
		t.Fatal(err)
	}
	return ts
}

func constraintSeed(t *testing.T, h *harness, deleted bool) (uint64, uint64) {
	t.Helper()
	tx := siBegin(t, h.c, "2pc")
	siWrite(t, tx, [][]byte{h.key(1), h.key(2)}, "seed")
	siCommit(t, tx)
	if deleted {
		tx = siBegin(t, h.c, "2pc")
		if err := tx.Delete(h.key(2)); err != nil {
			t.Fatal(err)
		}
		siCommit(t, tx)
	}
	return tx.StartTS(), tx.CommitTS()
}

func constraintPrewrite(t *testing.T, h *harness, op kvrpcpb.Op, policy kvrpcpb.PrewriteRequest_PessimisticAction, retry bool) (*kvrpcpb.PrewriteRequest, *kvrpcpb.PrewriteResponse, bool) {
	t.Helper()
	q := &kvrpcpb.PrewriteRequest{
		Mutations:   []*kvrpcpb.Mutation{{Op: op, Key: h.key(2), Value: []byte("target")}},
		PrimaryLock: h.key(1), StartVersion: h.ts(1), ForUpdateTs: h.ts(4),
		LockTtl: h.ttl, TxnSize: 2,
		PessimisticActions: []kvrpcpb.PrewriteRequest_PessimisticAction{policy},
	}
	bo := tikv.NewBackoffer(ctx, 5000)
	loc, err := h.c.GetRegionCache().LocateKey(bo, h.key(2))
	if err != nil {
		t.Fatal(err)
	}
	req := tikvrpc.NewRequest(tikvrpc.CmdPrewrite, q, kvrpcpb.Context{IsRetryRequest: retry})
	r, err := h.c.SendReq(bo, req, loc.Region, 5*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	regionErr, err := r.GetRegionError()
	if err != nil || regionErr != nil {
		t.Fatalf("region error: %v / %v", regionErr, err)
	}
	h.rpc.Add(1)
	return q, r.Resp.(*kvrpcpb.PrewriteResponse), req.IsRetryRequest
}

func constraintReply(r *kvrpcpb.PrewriteResponse) string {
	if len(r.Errors) == 0 {
		return "success"
	}
	e := r.Errors[0]
	if e.Conflict != nil {
		return "write_conflict:" + e.Conflict.Reason.String()
	}
	if e.AlreadyExist != nil {
		return "already_exists"
	}
	if strings.Contains(e.String(), "PessimisticLockNotFound") {
		return "pessimistic_lock_not_found"
	}
	return "other:" + e.String()
}

func constraintCommit(t *testing.T, h *harness) uint64 {
	t.Helper()
	primary := h.prewrite(1, 1, 0, 0, "2pc", false, 4)
	if len(primary.Errors) != 0 {
		t.Fatalf("primary prewrite: %v", primary)
	}
	commitTS := constraintTimestamp(t, h.c)
	r := h.send(1, tikvrpc.CmdCommit, &kvrpcpb.CommitRequest{Keys: [][]byte{h.key(1), h.key(2)},
		StartVersion: h.ts(1), CommitVersion: commitTS}).(*kvrpcpb.CommitResponse)
	if r.Error != nil {
		t.Fatalf("commit: %v", r)
	}
	return commitTS
}

func TestNativeConstraintResponses(t *testing.T) {
	c := siClient(t)
	rows := []any{}
	constraint := kvrpcpb.PrewriteRequest_DO_CONSTRAINT_CHECK
	skip := kvrpcpb.PrewriteRequest_SKIP_PESSIMISTIC_CHECK
	for _, tc := range []struct {
		name, order, expected string
		op                    kvrpcpb.Op
		policy                kvrpcpb.PrewriteRequest_PessimisticAction
		retry, deleted        bool
	}{
		{"clean_constraint_put", "clean", "success", kvrpcpb.Op_Put, constraint, false, false},
		{"clean_constraint_insert", "clean", "success", kvrpcpb.Op_Insert, constraint, false, false},
		{"old_put_constraint_put", "before_start", "success", kvrpcpb.Op_Put, constraint, false, false},
		{"old_put_unique_insert", "before_start", "already_exists", kvrpcpb.Op_Insert, constraint, false, false},
		{"old_delete_unique_insert", "before_start", "success", kvrpcpb.Op_Insert, constraint, false, true},
		{"window_constraint_put", "start_lt_commit_le_fu", "write_conflict:LazyUniquenessCheck", kvrpcpb.Op_Put, constraint, false, false},
		{"window_skip_retry_put", "start_lt_commit_le_fu", "success", kvrpcpb.Op_Put, skip, true, false},
		{"window_skip_initial_put", "start_lt_commit_le_fu", "success", kvrpcpb.Op_Put, skip, false, false},
		{"window_deleted_constraint_insert", "start_lt_commit_le_fu", "write_conflict:LazyUniquenessCheck", kvrpcpb.Op_Insert, constraint, false, true},
		{"future_constraint_put", "commit_gt_fu", "write_conflict:LazyUniquenessCheck", kvrpcpb.Op_Put, constraint, false, false},
		{"future_skip_retry_put", "commit_gt_fu", "pessimistic_lock_not_found", kvrpcpb.Op_Put, skip, true, false},
		// An initial SKIP request assumes protection established by its caller.
		// This deliberately stale unprotected request is a raw mechanism probe,
		// not a claimed valid transaction or an acceptable business outcome.
		{"future_skip_initial_raw_probe", "commit_gt_fu", "success", kvrpcpb.Op_Put, skip, false, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := &harness{c: c, prefix: fmt.Sprintf("constraint-%d-%s", time.Now().UnixNano(), tc.name),
				primary: 1, keys: []int{1, 2}, ttl: 100000, times: map[int]uint64{}}
			var seedStart, seedCommit uint64
			if tc.order == "before_start" {
				seedStart, seedCommit = constraintSeed(t, h, tc.deleted)
			}
			h.times[1] = constraintTimestamp(t, c)
			if tc.order == "start_lt_commit_le_fu" {
				seedStart, seedCommit = constraintSeed(t, h, tc.deleted)
			}
			h.times[4] = constraintTimestamp(t, c)
			if tc.order == "commit_gt_fu" {
				seedStart, seedCommit = constraintSeed(t, h, tc.deleted)
			} else {
				// For current-read cases this represents the row-key protection
				// obtained after a statement retry advances for_update_ts.
				h.lock(1, 1, 4)
			}
			if h.ts(4) < h.ts(1) ||
				(tc.order == "before_start" && seedCommit >= h.ts(1)) ||
				(tc.order == "start_lt_commit_le_fu" && !(h.ts(1) < seedCommit && seedCommit <= h.ts(4))) ||
				(tc.order == "commit_gt_fu" && seedCommit <= h.ts(4)) {
				t.Fatalf("timestamp ordering precondition failed: start=%d commit=%d fu=%d", h.ts(1), seedCommit, h.ts(4))
			}
			before := h.mvcc(2)
			q, response, effectiveRetry := constraintPrewrite(t, h, tc.op, tc.policy, tc.retry)
			after := h.mvcc(2)
			outcome := constraintReply(response)
			row := map[string]any{"name": tc.name, "ordering": tc.order,
				"start_ts": h.ts(1), "for_update_ts": h.ts(4), "seed_start_ts": seedStart, "seed_commit_ts": seedCommit,
				"operation": tc.op.String(), "policy": tc.policy.String(), "requested_retry": tc.retry,
				"effective_retry": effectiveRetry, "raw_unprotected_probe": tc.order == "commit_gt_fu" && !tc.retry && tc.policy == skip,
				"row_protected": tc.order != "commit_gt_fu", "request": q, "response": response,
				"expected_response": tc.expected, "actual_response": outcome, "mvcc_before": before, "mvcc_after": after}
			rows = append(rows, row)
			if !reflect.DeepEqual(before.GetWrites(), after.GetWrites()) {
				t.Errorf("prewrite changed existing MVCC records: before=%v after=%v", before, after)
				return
			}
			if effectiveRetry != tc.retry || outcome != tc.expected {
				t.Errorf("requested retry=%t effective=%t, got %s, want %s: %v", tc.retry, effectiveRetry, outcome, tc.expected, response)
				return
			}
			if response.MinCommitTs != 0 || response.OnePcCommitTs != 0 {
				t.Errorf("ordinary prewrite changed reply mode: %v", response)
			}
			if tc.expected == "success" {
				if after == nil || after.Lock == nil || after.Lock.StartTs != h.ts(1) {
					t.Fatalf("successful prewrite did not persist own lock: %v", after)
				}
				if tc.order != "commit_gt_fu" {
					commitTS := constraintCommit(t, h)
					written := h.mvcc(2)
					row["completed_commit_ts"], row["mvcc_committed"] = commitTS, written
					ownCommit := false
					for _, w := range written.GetWrites() {
						ownCommit = ownCommit || w.StartTs == h.ts(1) && w.CommitTs == commitTS
					}
					if written.Lock != nil || !ownCommit {
						t.Errorf("accepted operation failed to reach durable commit without further faults: %v", written)
					}
				}
			} else if after != nil && after.Lock != nil {
				t.Errorf("rejected request persisted a lock: %v", after)
			}
		})
	}
	// Emit even when a matrix row failed, so unexpected responses remain reviewable.
	siResult(t, "constraint-responses", rows)
}

func TestNativeConstraintTerminalResponses(t *testing.T) {
	c := siClient(t)
	rows := []any{}
	for _, committed := range []bool{false, true} {
		h := &harness{c: c, prefix: fmt.Sprintf("constraint-terminal-%d-%t", time.Now().UnixNano(), committed),
			primary: 1, keys: []int{1, 2}, ttl: 100000, times: map[int]uint64{}}
		h.times[1], h.times[4] = constraintTimestamp(t, c), constraintTimestamp(t, c)
		h.lock(1, 1, 4)
		var commitTS uint64
		if committed {
			_, first, _ := constraintPrewrite(t, h, kvrpcpb.Op_Insert, kvrpcpb.PrewriteRequest_DO_CONSTRAINT_CHECK, false)
			if len(first.Errors) != 0 {
				t.Fatalf("initial constraint insert: %v", first)
			}
			commitTS = constraintCommit(t, h)
		} else if r := h.rollback(1, 2); r.Error != nil {
			t.Fatalf("rollback fence: %v", r)
		}
		before := h.mvcc(2)
		q, response, effective := constraintPrewrite(t, h, kvrpcpb.Op_Insert, kvrpcpb.PrewriteRequest_DO_CONSTRAINT_CHECK, true)
		after := h.mvcc(2)
		expected := "write_conflict:SelfRolledBack"
		if committed {
			expected = "success"
		}
		rows = append(rows, map[string]any{"committed": committed, "commit_ts": commitTS,
			"request": q, "requested_retry": true, "effective_retry": effective, "response": response,
			"expected_response": expected, "actual_response": constraintReply(response), "mvcc_before": before, "mvcc_after": after})
		if constraintReply(response) != expected || !effective || after == nil || after.Lock != nil ||
			!reflect.DeepEqual(before.GetWrites(), after.GetWrites()) || response.MinCommitTs != 0 || response.OnePcCommitTs != 0 {
			t.Errorf("terminal reply expected %s, response=%v state=%v", expected, response, after)
		}
	}
	siResult(t, "constraint-terminal-responses", rows)
}
