// Directed implementation checks for boundaries intentionally split from the
// transaction-level model. Concurrent RPCs do not control internal thread order.
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/pingcap/kvproto/pkg/kvrpcpb"
	"github.com/tikv/client-go/v2/oracle"
	"github.com/tikv/client-go/v2/tikv"
	"github.com/tikv/client-go/v2/tikvrpc"
	"github.com/tikv/client-go/v2/txnkv"
	"github.com/tikv/client-go/v2/txnkv/txnlock"
)

type observingClient struct {
	tikv.Client
	observe func(*tikvrpc.Request)
}

func (o *observingClient) SendRequest(ctx context.Context, addr string, q *tikvrpc.Request, timeout time.Duration) (*tikvrpc.Response, error) {
	o.observe(q)
	return o.Client.SendRequest(ctx, addr, q, timeout)
}

func (h *harness) lock(k, primary, fu int) {
	r := h.send(k, tikvrpc.CmdPessimisticLock, &kvrpcpb.PessimisticLockRequest{
		Mutations:   []*kvrpcpb.Mutation{{Op: kvrpcpb.Op_PessimisticLock, Key: h.key(k)}},
		PrimaryLock: h.key(primary), StartVersion: h.ts(1), ForUpdateTs: h.ts(fu), LockTtl: 100000, WaitTimeout: -1,
	}).(*kvrpcpb.PessimisticLockResponse)
	require(len(r.Errors) == 0, "pessimistic lock: %v", r.Errors)
}
func (h *harness) pessRollback(k, fu int) {
	r := h.send(k, tikvrpc.CmdPessimisticRollback, &kvrpcpb.PessimisticRollbackRequest{
		Keys: [][]byte{h.key(k)}, StartVersion: h.ts(1), ForUpdateTs: h.ts(fu),
	}).(*kvrpcpb.PessimisticRollbackResponse)
	require(len(r.Errors) == 0, "pessimistic rollback: %v", r.Errors)
}
func (h *harness) flush(g int, value string) {
	r := h.send(1, tikvrpc.CmdFlush, &kvrpcpb.FlushRequest{
		Mutations:  []*kvrpcpb.Mutation{{Op: kvrpcpb.Op_Put, Key: h.key(1), Value: []byte(value)}},
		PrimaryKey: h.key(1), StartTs: h.ts(1), MinCommitTs: h.ts(2), Generation: uint64(g), LockTtl: 100000,
	}).(*kvrpcpb.FlushResponse)
	require(len(r.Errors) == 0, "flush: %v", r.Errors)
}

func clientPipeline(c *txnkv.Client, prefix string) map[string]any {
	var mu sync.Mutex
	flushes := 0
	badMode := false
	original := c.GetTiKVClient()
	c.SetTiKVClient(&observingClient{Client: original, observe: func(q *tikvrpc.Request) {
		mu.Lock()
		if q.Type == tikvrpc.CmdFlush {
			flushes++
		}
		if q.Type == tikvrpc.CmdPrewrite {
			badMode = badMode || q.Prewrite().TryOnePc || q.Prewrite().UseAsyncCommit
		}
		mu.Unlock()
	}})
	defer c.SetTiKVClient(original)
	tx, e := c.Begin(tikv.WithDefaultPipelinedTxn())
	must(e)
	k := []byte(prefix + "/key")
	must(tx.Set(k, []byte("first")))
	ok, e := tx.GetMemBuffer().Flush(true)
	must(e)
	require(ok, "pipeline did not flush")
	must(tx.GetMemBuffer().FlushWait())
	must(tx.Set(k, []byte("second")))
	// Commit must flush the final buffer itself.
	must(tx.Commit(ctx))
	r, e := c.Begin()
	must(e)
	v, e := r.Get(ctx, k)
	must(e)
	must(r.Rollback())
	require(string(v.Value) == "second", "pipeline lost final generation")
	mu.Lock()
	defer mu.Unlock()
	require(flushes >= 2 && !badMode, "pipeline RPC contract: flushes=%d badMode=%t", flushes, badMode)
	return map[string]any{"name": "client-go/pipelined-final-flush", "flushes": flushes}
}

func boundaries(c *txnkv.Client, prefix string) []any {
	results := []any{}
	for _, missing := range []bool{false, true} {
		h := newHarness(c, fmt.Sprintf("%s/resolver/%t", prefix, missing))
		h.ttl = 1
		require(len(h.prewrite(1, 1, 2, 10, "async", false, 0).Errors) == 0, "resolver primary prewrite failed")
		if !missing {
			require(len(h.prewrite(1, 2, 4, 10, "async", false, 0).Errors) == 0, "resolver secondary prewrite failed")
		}
		locks := h.scanLock(1)
		require(len(locks) == 1, "missing resolver input lock")
		deadline := time.Now().Add(2 * time.Second)
		for {
			now, e := c.GetTimestamp(ctx)
			must(e)
			if oracle.ExtractPhysical(now) > oracle.ExtractPhysical(h.ts(1))+int64(h.ttl) {
				break
			}
			require(time.Now().Before(deadline), "TSO did not pass the lock TTL")
			time.Sleep(time.Millisecond)
		}
		wait, err := c.GetLockResolver().ResolveLocks(tikv.NewBackoffer(ctx, 5000), h.ts(8), []*txnlock.Lock{txnlock.NewLock(locks[0])})
		must(err)
		require(wait == 0, "expired transaction should be resolved")
		for _, k := range []int{1, 2} {
			info := h.mvcc(k)
			require(info != nil && info.Lock == nil && len(info.Writes) == 1, "resolver did not finish key %d: %v", k, info)
			if missing {
				require(info.Writes[0].Type == kvrpcpb.Op_Rollback, "missing secondary recovery committed")
			} else {
				require(info.Writes[0].CommitTs == h.ts(4), "resolver did not take maximum participant bound: %v", info)
			}
		}
		results = append(results, map[string]any{"name": fmt.Sprintf("client-go/async-recovery/missing=%t", missing), "rpc": h.rpc.Load()})
	}
	h := newHarness(c, prefix+"/async-missing")
	require(len(h.prewrite(1, 1, 2, 10, "async", false, 0).Errors) == 0, "async primary prewrite failed")
	status := h.status(1, false)
	require(status.Error == nil && status.LockInfo != nil && status.LockInfo.UseAsyncCommit, "expired async primary must require recovery: %v", status)
	missing := h.secondary(1, 2)
	require(missing.Error == nil && len(missing.Locks) == 0 && missing.CommitTs == 0, "missing secondary should abort: %v", missing)
	require(h.rollback(1, 1).Error == nil, "async recovery rollback failed")
	require(len(h.prewrite(1, 2, 2, 10, "async", false, 0).Errors) > 0, "missing secondary was not fenced")
	results = append(results, map[string]any{"name": "tikv/async-primary-and-missing-secondary", "rpc": h.rpc.Load()})

	h = newHarness(c, prefix+"/mixed-fallback")
	require(len(h.prewrite(1, 1, 2, 10, "async", false, 0).Errors) == 0, "primary prewrite failed")
	require(h.get(2, 3).NotFound, "fresh secondary should be absent")
	fallback := h.prewrite(1, 2, 4, 2, "async", false, 0)
	require(len(fallback.Errors) == 0 && fallback.MinCommitTs == 0, "secondary should fall back: %v", fallback)
	// TiKV #9884: discard the first fallback result at the coordinator boundary;
	// an identical async request must still return zero for the persisted sync lock.
	duplicate := h.prewrite(1, 2, 4, 2, "async", false, 0)
	require(len(duplicate.Errors) == 0 && duplicate.MinCommitTs == 0 && duplicate.OnePcCommitTs == 0,
		"tikv-9884: duplicate fallback reply changed mode: %v", duplicate)
	results = append(results, map[string]any{"name": "history/tikv-9884-fallback-reply", "min_commit_ts": duplicate.MinCommitTs})
	secondary := h.secondary(1, 2)
	require(secondary.Error == nil && len(secondary.Locks) == 1 && !secondary.Locks[0].UseAsyncCommit, "resolver needs non-async evidence")
	pushedFallback := h.send(1, tikvrpc.CmdCheckTxnStatus, &kvrpcpb.CheckTxnStatusRequest{
		PrimaryKey: h.key(1), LockTs: h.ts(1), CallerStartTs: h.ts(3), ForceSyncCommit: true,
	}).(*kvrpcpb.CheckTxnStatusResponse)
	require(pushedFallback.Error == nil && pushedFallback.LockTtl > 0, "forced sync bound push failed: %v", pushedFallback)
	oldRead := h.get(1, 3)
	require(oldRead.Error == nil && oldRead.NotFound, "fallback primary did not respect pushed bound: %v", oldRead)
	status = h.status(1, true)
	require(status.Error == nil && status.LockTtl == 0 && status.CommitVersion == 0, "forced synchronous recovery failed")
	require(h.rollback(1, 2).Error == nil, "mixed fallback cleanup failed")
	results = append(results, map[string]any{"name": "tikv/mixed-async-sync-fallback", "rpc": h.rpc.Load()})

	h = newHarness(c, prefix+"/one-reply-loss")
	first := h.prewrite(1, 1, 2, 10, "one", true, 0)
	retry := h.prewrite(1, 1, 2, 10, "one", true, 0)
	require(len(first.Errors) == 0 && first.OnePcCommitTs > 0 && len(retry.Errors) == 0 && retry.OnePcCommitTs == first.OnePcCommitTs, "1pc retry changed the decision: first=%v retry=%v", first, retry)
	require(len(h.mvcc(1).Writes) == 1 && len(h.mvcc(2).Writes) == 1, "duplicate 1pc committed twice")
	results = append(results, map[string]any{"name": "tikv/onepc-lost-reply-retry", "rpc": h.rpc.Load()})

	h = newHarness(c, prefix+"/write-conflict")
	require(len(h.prewrite(1, 1, 3, 10, "2pc", false, 0).Errors) == 0, "first writer failed")
	require(h.commit(1, 1, 3).Error == nil, "first writer commit failed")
	conflict := h.prewrite(2, 1, 4, 10, "2pc", false, 0)
	require(len(conflict.Errors) > 0 && conflict.Errors[0].Conflict != nil, "concurrent optimistic writer failed to conflict")
	results = append(results, map[string]any{"name": "tikv/optimistic-write-conflict", "rpc": h.rpc.Load()})
	detected := false
	func() {
		defer func() {
			if e := recover(); e != nil {
				detected = strings.HasPrefix(fmt.Sprint(e), "unexpected writes at key 1")
			}
		}()
		h.project(State{Locks: map[int]Lock{1: {Owner: 0}}})
	}()
	require(detected, "negative control: projection accepted an incorrect expected state")
	results = append(results, map[string]any{"name": "projection-negative-control", "expected_mismatch_detected": true})

	h = newHarness(c, prefix+"/epoch")
	h.lock(1, 1, 1)
	h.lock(1, 1, 2)
	h.pessRollback(1, 1)
	rejected := h.prewrite(1, 1, 3, 10, "2pc", false, 1)
	require(len(rejected.Errors) > 0 && strings.Contains(rejected.Errors[0].String(), "PessimisticLockNotFound"), "expected stale epoch rejection: %v", rejected)
	accepted := h.prewrite(1, 1, 3, 10, "2pc", false, 2)
	require(len(accepted.Errors) == 0, "old rollback removed newer lock: %v", accepted)
	require(h.commit(1, 1, 4).Error == nil, "pessimistic conversion commit failed")
	results = append(results, map[string]any{"name": "tikv/pessimistic-epoch-and-delayed-rollback", "rpc": h.rpc.Load()})

	h = newHarness(c, prefix+"/primary")
	h.lock(1, 1, 1)
	h.pessRollback(1, 1)
	h.lock(2, 2, 2)
	h.primary = 2
	r := h.send(1, tikvrpc.CmdCheckTxnStatus, &kvrpcpb.CheckTxnStatusRequest{
		PrimaryKey: h.key(1), LockTs: h.ts(1), CurrentTs: ^uint64(0), RollbackIfNotExist: true, ResolvingPessimisticLock: true,
	}).(*kvrpcpb.CheckTxnStatusResponse)
	require(r.Error == nil, "old primary resolution: %v", r)
	info := h.mvcc(1)
	require(info == nil || len(info.Writes) == 0, "old pessimistic primary installed a txn rollback fence")
	require(len(h.prewrite(1, 2, 3, 10, "2pc", false, 2).Errors) == 0, "new primary cannot prewrite")
	require(h.commit(1, 2, 4).Error == nil, "new primary cannot commit")
	results = append(results, map[string]any{"name": "tikv/old-pessimistic-primary", "rpc": h.rpc.Load()})

	h = newHarness(c, prefix+"/generation")
	h.flush(1, "first")
	h.flush(2, "second")
	h.flush(1, "first")
	require(h.commit(1, 1, 3).Error == nil, "flushed lock commit failed")
	got := h.get(1, 4)
	require(got.Error == nil && string(got.Value) == "second", "stale flush overwrote newer generation: %v", got)
	results = append(results, map[string]any{"name": "tikv/pipelined-generation-retry", "rpc": h.rpc.Load()})

	h = newHarness(c, prefix+"/min")
	require(len(h.prewrite(1, 1, 2, 10, "2pc", false, 0).Errors) == 0, "prewrite failed")
	pushed := h.send(1, tikvrpc.CmdCheckTxnStatus, &kvrpcpb.CheckTxnStatusRequest{
		PrimaryKey: h.key(1), LockTs: h.ts(1), CallerStartTs: h.ts(3), CurrentTs: 0,
	}).(*kvrpcpb.CheckTxnStatusResponse)
	require(pushed.Error == nil && pushed.LockTtl > 0, "primary should remain pending: %v", pushed)
	stale := h.commit(1, 1, 2)
	require(stale.Error != nil && stale.Error.CommitTsExpired != nil, "pushed min allowed a stale commit: %v", stale)
	got = h.get(1, 3)
	require(got.Error == nil && got.NotFound, "pushed lock should be bypassed at old snapshot: %v", got)
	require(h.commit(1, 1, 4).Error == nil, "fresh commit rejected")
	got = h.get(1, 3)
	require(got.Error == nil && got.NotFound, "old snapshot changed after commit")
	results = append(results, map[string]any{"name": "tikv/min-commit-push-and-snapshot", "rpc": h.rpc.Load()})

	outcomes := map[string]int{}
	for i := 0; i < 24; i++ {
		h = newHarness(c, fmt.Sprintf("%s/race/%d", prefix, i))
		start := make(chan struct{})
		wr := make(chan *kvrpcpb.PrewriteResponse, 1)
		rd := make(chan *kvrpcpb.GetResponse, 1)
		go func() { <-start; wr <- h.prewrite(1, 1, 2, 10, "one", true, 0) }()
		go func() { <-start; rd <- h.get(1, 3) }()
		close(start)
		w, read := <-wr, <-rd
		require(len(w.Errors) == 0 && w.OnePcCommitTs > 0, "concurrent 1pc failed: %v", w)
		if read.Error != nil {
			require(read.Error.Locked != nil, "unexpected read error: %v", read.Error)
			outcomes["blocked"]++
		} else if read.NotFound {
			require(w.OnePcCommitTs > h.ts(3), "retroactive commit after old snapshot read")
			outcomes["old"]++
		} else {
			require(string(read.Value) == "1" && w.OnePcCommitTs <= h.ts(3), "snapshot saw future write")
			outcomes["new"]++
		}
	}
	results = append(results, map[string]any{"name": "tikv/concurrent-read-onepc", "attempts": 24, "observed_schedules": outcomes})
	return results
}

func restart(c *txnkv.Client, phase, path, prefix string) map[string]any {
	if phase == "restart-prepare" {
		h := newHarness(c, prefix+"/restart")
		for _, k := range []int{1, 2} {
			require(len(h.prewrite(1, k, 2, 10, "2pc", false, 0).Errors) == 0, "restart prewrite failed")
		}
		require(h.commit(1, 1, 2).Error == nil, "restart primary commit failed")
		h.project(State{Locks: map[int]Lock{1: {Owner: 0}, 2: {Owner: 1, Phase: "prewrite", Min: 2}}, Writes: [][3]int{{1, 1, 2}}})
		b, e := json.Marshal(map[string]any{"prefix": h.prefix, "times": h.times})
		must(e)
		must(os.WriteFile(path, b, 0644))
		return map[string]any{"name": phase, "primary_committed": true, "secondary_pending": true}
	}
	require(phase == "restart-recover", "unknown driver phase %s", phase)
	var saved struct {
		Prefix string         `json:"prefix"`
		Times  map[int]uint64 `json:"times"`
	}
	b, e := os.ReadFile(path)
	must(e)
	must(json.Unmarshal(b, &saved))
	h := &harness{c: c, prefix: saved.Prefix, primary: 1, times: saved.Times}
	h.project(State{Locks: map[int]Lock{1: {Owner: 0}, 2: {Owner: 1, Phase: "prewrite", Min: 2}}, Writes: [][3]int{{1, 1, 2}}})
	status := h.status(1, false)
	require(status.Error == nil && status.CommitVersion == h.ts(2), "lost durable primary decision: %v", status)
	require(h.commit(1, 2, 2).Error == nil, "secondary recovery after crash failed")
	for _, k := range []int{1, 2} {
		require(h.commit(1, k, 2).Error == nil, "duplicate commit failed")
		r := h.get(k, 3)
		require(r.Error == nil && string(r.Value) == "1", "recovered snapshot mismatch")
	}
	h.project(State{Locks: map[int]Lock{1: {Owner: 0}, 2: {Owner: 0}}, Writes: [][3]int{{1, 1, 2}, {1, 2, 2}}})
	return map[string]any{"name": phase, "recovered": true, "duplicate_commit_idempotent": true, "rpc": h.rpc.Load()}
}
