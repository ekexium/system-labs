package main

import (
	"fmt"
	"sync"

	"github.com/pingcap/kvproto/pkg/kvrpcpb"
	"github.com/tikv/client-go/v2/tikvrpc"
	"github.com/tikv/client-go/v2/tikvrpc/interceptor"
	"github.com/tikv/client-go/v2/txnkv"
	"github.com/tikv/client-go/v2/util"
)

func coordinator(c *txnkv.Client, mode string, pess bool, prefix string) map[string]any {
	if mode == "split" {
		_, e := c.SplitRegions(ctx, [][]byte{[]byte(prefix + "/2")}, false, nil)
		must(e)
	}
	tx, err := c.Begin()
	must(err)
	tx.SetEnable1PC(mode == "one" || mode == "one-fallback" || mode == "split")
	tx.SetEnableAsyncCommit(mode == "async" || mode == "fallback" || mode == "split")
	tx.SetPessimistic(pess)
	counts := map[string]int{}
	var mu sync.Mutex
	tx.SetRPCInterceptor(interceptor.NewRPCInterceptor("observe", func(next interceptor.RPCInterceptorFunc) interceptor.RPCInterceptorFunc {
		return func(target string, q *tikvrpc.Request) (*tikvrpc.Response, error) {
			// Controlled input fault: force the optimized timestamp bound to
			// fail, then observe the unmodified coordinator's fallback.
			if q.Type == tikvrpc.CmdPrewrite && (mode == "fallback" || mode == "one-fallback") {
				q.Prewrite().MaxCommitTs = q.Prewrite().StartVersion
			}
			r, e := next(target, q)
			mu.Lock()
			defer mu.Unlock()
			counts[q.Type.String()]++
			if q.Type == tikvrpc.CmdPrewrite && e == nil && r != nil {
				p := r.Resp.(*kvrpcpb.PrewriteResponse)
				if p.OnePcCommitTs > 0 {
					counts["one_success"]++
				}
				if q.Prewrite().UseAsyncCommit && p.MinCommitTs > 0 {
					counts["async_success"]++
				}
			}
			return r, e
		}
	}))
	keys := [][]byte{[]byte(prefix + "/1"), []byte(prefix + "/2")}
	if pess {
		must(tx.LockKeysWithWaitTime(ctx, 1000, keys...))
	}
	for _, k := range keys {
		must(tx.Set(k, []byte("ok")))
	}
	commitCtx := util.SetSessionID(ctx, uint64(42))
	must(tx.Commit(commitCtx))
	snap, err := c.Begin()
	must(err)
	for _, k := range keys {
		v, e := snap.Get(ctx, k)
		must(e)
		require(string(v.Value) == "ok", "coordinator read mismatch")
	}
	must(snap.Rollback())
	mu.Lock()
	defer mu.Unlock()
	if mode == "one" {
		require(counts["one_success"] > 0, "1PC silently fell back: %v", counts)
	}
	if mode == "async" {
		require(counts["async_success"] > 0, "async silently fell back: %v", counts)
	}
	if mode == "split" {
		require(counts["async_success"] >= 2 && counts["one_success"] == 0, "region split fallback missing: %v", counts)
	}
	if mode == "fallback" || mode == "one-fallback" {
		require(counts["Commit"] > 0 && counts["one_success"] == 0 && counts["async_success"] == 0, "optimized fallback missing: %v", counts)
	}
	if mode == "2pc" {
		require(counts["Commit"] > 0, "ordinary coordinator did not commit")
	}
	return map[string]any{"name": fmt.Sprintf("client-go/%s/pess=%t", mode, pess), "rpc": counts}
}
