package main

import (
	"context"
	"fmt"
	"strings"
	"sync/atomic"
	"time"

	"github.com/pingcap/kvproto/pkg/kvrpcpb"
	"github.com/tikv/client-go/v2/tikv"
	"github.com/tikv/client-go/v2/tikvrpc"
	"github.com/tikv/client-go/v2/txnkv"
)

// Change only a received reply. TiKV still executes the original request and
// keeps its real lock, so storage projection alone cannot reject this fault.
// This reproduces the readiness audit's previously accepted false abort reply.
type corruptSecondaryReply struct {
	tikv.Client
	corrupted atomic.Int64
}

func (c *corruptSecondaryReply) SendRequest(ctx context.Context, addr string, q *tikvrpc.Request, timeout time.Duration) (*tikvrpc.Response, error) {
	r, err := c.Client.SendRequest(ctx, addr, q, timeout)
	if err == nil && q.Type == tikvrpc.CmdCheckSecondaryLocks {
		body := r.Resp.(*kvrpcpb.CheckSecondaryLocksResponse)
		if body.Error == nil && len(body.Locks) > 0 {
			copyResponse, copyBody := *r, *body
			copyBody.Locks, copyBody.CommitTs = nil, 0
			copyResponse.Resp = &copyBody
			c.corrupted.Add(1)
			return &copyResponse, nil
		}
	}
	return r, err
}

func caughtPanic(f func()) (failure string) {
	defer func() {
		if e := recover(); e != nil {
			failure = fmt.Sprint(e)
		}
	}()
	f()
	return
}

func replyNegativeControl(c *txnkv.Client, tr Trace, prefix string) map[string]any {
	original := c.GetTiKVClient()
	corruptor := &corruptSecondaryReply{Client: original}
	c.SetTiKVClient(corruptor)
	defer c.SetTiKVClient(original)
	h := newHarness(c, prefix)
	failure := caughtPanic(func() { h.replay(tr) })
	require(corruptor.corrupted.Load() > 0, "reply negative control injected no fault")
	require(strings.Contains(failure, "secondary reply mismatch"),
		"reply negative control was accepted or failed for another reason: %s", failure)
	return map[string]any{"name": "replay/reply-negative-control", "status": "REJECTED",
		"trace": tr.Name, "corrupted_replies": corruptor.corrupted.Load(), "rejection": failure,
		"fault": "Replace a real locked-secondary reply with empty Locks and zero CommitTs; leave storage unchanged"}
}
