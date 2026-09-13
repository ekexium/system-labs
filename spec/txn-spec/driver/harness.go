// Real TiKV adapter. It sends commands, observes MVCC state, and checks model
// projections. It does not contain a second transaction coordinator.
package main

import (
	"context"
	"fmt"
	"strconv"
	"sync/atomic"
	"time"

	"github.com/pingcap/kvproto/pkg/kvrpcpb"
	"github.com/tikv/client-go/v2/tikv"
	"github.com/tikv/client-go/v2/tikvrpc"
	"github.com/tikv/client-go/v2/txnkv"
)

var ctx = context.Background()

type harness struct {
	c       *txnkv.Client
	prefix  string
	primary int
	keys    []int
	ttl     uint64
	times   map[int]uint64
	rpc     atomic.Int64
}

func must(err error) {
	if err != nil {
		panic(err)
	}
}
func require(ok bool, f string, a ...any) {
	if !ok {
		panic(fmt.Sprintf(f, a...))
	}
}
func (h *harness) key(k int) []byte { return []byte(fmt.Sprintf("%s/k%d", h.prefix, k)) }
func (h *harness) ts(n int) uint64 {
	if n == 0 {
		return 0
	}
	v, ok := h.times[n]
	require(ok, "unallocated model timestamp %d", n)
	return v
}
func (h *harness) ordinal(ts uint64) int {
	for n, v := range h.times {
		if v == ts {
			return n
		}
	}
	panic(fmt.Sprintf("unmapped timestamp %d", ts))
}
func newHarness(c *txnkv.Client, prefix string) *harness {
	h := &harness{c: c, prefix: prefix, primary: 1, keys: []int{1, 2}, ttl: 100000, times: map[int]uint64{}}
	// Reserve a real, ordered TSO embedding. Never invent future timestamps or
	// disable TiKV's max_ts validation to accommodate the model.
	for n := 1; n <= 12; n++ {
		v, e := c.GetTimestamp(ctx)
		must(e)
		h.times[n] = v
	}
	return h
}
func (h *harness) send(k int, kind tikvrpc.CmdType, req any) any {
	bo := tikv.NewBackoffer(ctx, 5000)
	loc, err := h.c.GetRegionCache().LocateKey(bo, h.key(k))
	must(err)
	r, err := h.c.SendReq(bo, tikvrpc.NewRequest(kind, req), loc.Region, 5*time.Second)
	must(err)
	re, err := r.GetRegionError()
	must(err)
	require(re == nil, "region error: %v", re)
	h.rpc.Add(1)
	return r.Resp
}
func (h *harness) mvcc(k int) *kvrpcpb.MvccInfo {
	r := h.send(k, tikvrpc.CmdMvccGetByKey, &kvrpcpb.MvccGetByKeyRequest{Key: h.key(k)}).(*kvrpcpb.MvccGetByKeyResponse)
	require(r.Error == "", "MVCC query: %s", r.Error)
	return r.Info
}
func (h *harness) scanLock(k int) []*kvrpcpb.LockInfo {
	q := &kvrpcpb.ScanLockRequest{MaxVersion: h.ts(1), StartKey: h.key(k), EndKey: append(h.key(k), 0), Limit: 1}
	r := h.send(k, tikvrpc.CmdScanLock, q).(*kvrpcpb.ScanLockResponse)
	require(r.Error == nil, "scan lock: %v", r.Error)
	return r.Locks
}
func (h *harness) prewrite(t, k, min, limit int, mode string, one bool, fu int) *kvrpcpb.PrewriteResponse {
	ks := []int{k}
	if one {
		ks = h.keys
	}
	muts := []*kvrpcpb.Mutation{}
	for _, key := range ks {
		muts = append(muts, &kvrpcpb.Mutation{Op: kvrpcpb.Op_Put, Key: h.key(key), Value: []byte(strconv.Itoa(t))})
	}
	q := &kvrpcpb.PrewriteRequest{Mutations: muts, PrimaryLock: h.key(h.primary), StartVersion: h.ts(t),
		LockTtl: h.ttl, TxnSize: uint64(len(h.keys)), MinCommitTs: h.ts(min), MaxCommitTs: h.ts(limit), UseAsyncCommit: mode == "async", TryOnePc: one}
	if mode == "async" && k == h.primary {
		for _, key := range h.keys {
			if key != h.primary {
				q.Secondaries = append(q.Secondaries, h.key(key))
			}
		}
	}
	if fu > 0 {
		q.ForUpdateTs = h.ts(fu)
		for i := range ks {
			q.PessimisticActions = append(q.PessimisticActions, kvrpcpb.PrewriteRequest_DO_PESSIMISTIC_CHECK)
			q.ForUpdateTsConstraints = append(q.ForUpdateTsConstraints, &kvrpcpb.PrewriteRequest_ForUpdateTSConstraint{Index: uint32(i), ExpectedForUpdateTs: h.ts(fu)})
		}
	}
	return h.send(k, tikvrpc.CmdPrewrite, q).(*kvrpcpb.PrewriteResponse)
}
func (h *harness) commit(t, k, n int) *kvrpcpb.CommitResponse {
	return h.send(k, tikvrpc.CmdCommit, &kvrpcpb.CommitRequest{Keys: [][]byte{h.key(k)}, StartVersion: h.ts(t), CommitVersion: h.ts(n)}).(*kvrpcpb.CommitResponse)
}
func (h *harness) rollback(t, k int) *kvrpcpb.BatchRollbackResponse {
	return h.send(k, tikvrpc.CmdBatchRollback, &kvrpcpb.BatchRollbackRequest{Keys: [][]byte{h.key(k)}, StartVersion: h.ts(t)}).(*kvrpcpb.BatchRollbackResponse)
}
func (h *harness) status(t int, force bool) *kvrpcpb.CheckTxnStatusResponse {
	return h.send(h.primary, tikvrpc.CmdCheckTxnStatus, &kvrpcpb.CheckTxnStatusRequest{
		PrimaryKey: h.key(h.primary), LockTs: h.ts(t), CurrentTs: ^uint64(0), RollbackIfNotExist: true, ForceSyncCommit: force,
	}).(*kvrpcpb.CheckTxnStatusResponse)
}
func (h *harness) secondary(t, k int) *kvrpcpb.CheckSecondaryLocksResponse {
	return h.send(k, tikvrpc.CmdCheckSecondaryLocks, &kvrpcpb.CheckSecondaryLocksRequest{Keys: [][]byte{h.key(k)}, StartVersion: h.ts(t)}).(*kvrpcpb.CheckSecondaryLocksResponse)
}
func (h *harness) get(k, n int) *kvrpcpb.GetResponse {
	return h.send(k, tikvrpc.CmdGet, &kvrpcpb.GetRequest{Key: h.key(k), Version: h.ts(n)}).(*kvrpcpb.GetResponse)
}
