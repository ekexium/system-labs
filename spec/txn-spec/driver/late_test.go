package main

import (
	"encoding/json"
	"fmt"
	"github.com/pingcap/kvproto/pkg/kvrpcpb"
	"github.com/tikv/client-go/v2/tikv"
	"github.com/tikv/client-go/v2/tikvrpc"
	"os"
	"testing"
	"time"
)

func secondaryPrewrite(h *harness, retry bool, policy kvrpcpb.PrewriteRequest_PessimisticAction) (*kvrpcpb.PrewriteResponse, bool) {
	q := &kvrpcpb.PrewriteRequest{
		Mutations:   []*kvrpcpb.Mutation{{Op: kvrpcpb.Op_Put, Key: h.key(2), Value: []byte("1")}},
		PrimaryLock: h.key(1), StartVersion: h.ts(1), ForUpdateTs: h.ts(1),
		LockTtl: h.ttl, TxnSize: 2, MinCommitTs: h.ts(2), MaxCommitTs: h.ts(10),
		UseAsyncCommit: true, PessimisticActions: []kvrpcpb.PrewriteRequest_PessimisticAction{policy},
	}
	bo := tikv.NewBackoffer(ctx, 5000)
	loc, err := h.c.GetRegionCache().LocateKey(bo, h.key(2))
	must(err)
	req := tikvrpc.NewRequest(tikvrpc.CmdPrewrite, q, kvrpcpb.Context{IsRetryRequest: retry})
	res, err := h.c.SendReq(bo, req, loc.Region, 5*time.Second)
	must(err)
	regionErr, err := res.GetRegionError()
	must(err)
	require(regionErr == nil, "region error: %v", regionErr)
	fmt.Printf("PREWRITE requested_retry=%t effective_retry=%t policy=%s reply=%s\n", retry, req.IsRetryRequest, policy, res.Resp)
	return res.Resp.(*kvrpcpb.PrewriteResponse), req.IsRetryRequest
}

type lateCheckpoint struct {
	Prefix   string                                    `json:"prefix"`
	Times    map[int]uint64                            `json:"times"`
	CommitTS uint64                                    `json:"commit_ts"`
	Retry    bool                                      `json:"retry"`
	Policy   kvrpcpb.PrewriteRequest_PessimisticAction `json:"policy"`
}

func TestNativeLateInitialPrepare(t *testing.T) {
	c := siClient(t)
	saved := []lateCheckpoint{}
	for _, tc := range []struct {
		name   string
		retry  bool
		policy kvrpcpb.PrewriteRequest_PessimisticAction
	}{
		{"late_initial_skip", false, kvrpcpb.PrewriteRequest_SKIP_PESSIMISTIC_CHECK},
		{"late_retry_skip", true, kvrpcpb.PrewriteRequest_SKIP_PESSIMISTIC_CHECK},
		{"late_initial_constraint", false, kvrpcpb.PrewriteRequest_DO_CONSTRAINT_CHECK},
	} {
		h := newHarness(c, fmt.Sprintf("late-%d-%s", time.Now().UnixNano(), tc.name))
		// client-go calculateMaxCommitTS uses a 2 s safe window. This is
		// an upper bound, not a fabricated event/commit timestamp.
		h.times[10] = h.ts(1) + uint64(2000<<18)
		h.lock(1, 1, 1)
		primary := h.prewrite(1, 1, 2, 10, "async", false, 1)
		require(len(primary.Errors) == 0 && primary.MinCommitTs > 0, "primary prewrite: %v", primary)
		secondary, _ := secondaryPrewrite(h, true, kvrpcpb.PrewriteRequest_SKIP_PESSIMISTIC_CHECK)
		require(len(secondary.Errors) == 0 && secondary.MinCommitTs > 0, "secondary prewrite: %v", secondary)
		commitTS := max(primary.MinCommitTs, secondary.MinCommitTs)
		r := h.send(1, tikvrpc.CmdCommit, &kvrpcpb.CommitRequest{Keys: [][]byte{h.key(1), h.key(2)}, StartVersion: h.ts(1), CommitVersion: commitTS}).(*kvrpcpb.CommitResponse)
		require(r.Error == nil, "initial commit: %v", r)
		before := h.mvcc(2)
		require(before.Lock == nil && len(before.Writes) == 1, "missing durable commit: %v", before)
		// Before crash the exact late request is protected by the status cache.
		cached, _ := secondaryPrewrite(h, tc.retry, tc.policy)
		require(h.mvcc(2).Lock == nil, "cache-hit control unexpectedly relocked: %v", cached)
		saved = append(saved, lateCheckpoint{h.prefix, h.times, commitTS, tc.retry, tc.policy})
	}
	siResult(t, "late-checkpoint", saved)
}
func TestNativeLateInitialRecover(t *testing.T) {
	c := siClient(t)
	b, e := os.ReadFile(os.Getenv("SI_OUT") + "/late-checkpoint.json")
	if e != nil {
		t.Fatal(e)
	}
	var saved []lateCheckpoint
	if e = json.Unmarshal(b, &saved); e != nil {
		t.Fatal(e)
	}
	rows := []any{}
	for _, s := range saved {
		h := &harness{c: c, prefix: s.Prefix, primary: 1, ttl: 100000, times: s.Times}
		// Read only the secondary's MVCC data: a primary status query would seed
		// the cache again and erase the intended cache-loss fault window.
		before := h.mvcc(2)
		require(before.Lock == nil && len(before.Writes) == 1, "restart lost committed write: %v", before)
		advance := h.get(2, 8)
		require(advance.Error == nil && string(advance.Value) == "1", "max_ts advance: %v", advance)
		beforeRequestTS, e := c.GetTimestamp(ctx)
		must(e)
		late, effectiveRetry := secondaryPrewrite(h, s.Retry, s.Policy)
		after := h.mvcc(2)
		locks := h.scanLock(2)
		row := map[string]any{"prefix": s.Prefix, "retry": s.Retry, "policy": s.Policy.String(), "commit_ts": s.CommitTS, "request_max_commit_ts": h.ts(10), "before_request_ts": beforeRequestTS, "request_window_open": beforeRequestTS < h.ts(10), "effective_retry": effectiveRetry, "late_reply": late.String(), "has_lock": after.Lock != nil, "write_count": len(after.Writes)}
		if after.Lock != nil {
			require(len(locks) == 1, "cannot inspect late lock")
			row["min_commit_ts"] = locks[0].MinCommitTs
			row["lock_conflicts_with_commit"] = locks[0].MinCommitTs > s.CommitTS
			r := h.send(2, tikvrpc.CmdCommit, &kvrpcpb.CommitRequest{Keys: [][]byte{h.key(2)}, StartVersion: h.ts(1), CommitVersion: s.CommitTS}).(*kvrpcpb.CommitResponse)
			row["repeat_commit_reply"] = r.String()
			row["repeat_commit_expired"] = r.Error != nil && r.Error.CommitTsExpired != nil
			freshTS, e := c.GetTimestamp(ctx)
			must(e)
			row["raw_fresh_read"] = h.send(2, tikvrpc.CmdGet, &kvrpcpb.GetRequest{Key: h.key(2), Version: freshTS}).(*kvrpcpb.GetResponse).String()
		}
		if s.Retry || s.Policy == kvrpcpb.PrewriteRequest_DO_CONSTRAINT_CHECK {
			require(after.Lock == nil, "negative control relocked: %v", row)
		}
		rows = append(rows, row)
	}
	siResult(t, "late-after-restart", rows)
}
