package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/pingcap/kvproto/pkg/kvrpcpb"
	tikverr "github.com/tikv/client-go/v2/error"
	"github.com/tikv/client-go/v2/kv"
	"github.com/tikv/client-go/v2/oracle"
	"github.com/tikv/client-go/v2/tikv"
	"github.com/tikv/client-go/v2/tikvrpc"
)

// Faults are at the transport boundary: a cancelled request never reaches TiKV.
// Actual responses and resolver cache entries are neither fabricated nor patched.
type resolutionTransport struct {
	tikv.Client
	actor string
	drop  func(*tikvrpc.Request) bool
	mu    sync.Mutex
	log   []map[string]any
}

func (c *resolutionTransport) SendRequest(ctx context.Context, addr string, q *tikvrpc.Request, timeout time.Duration) (*tikvrpc.Response, error) {
	encoded, err := json.Marshal(q.Req)
	if err != nil {
		return nil, err
	}
	// Preserve uint64 timestamps exactly; decoding into interface{} would round
	// them through float64 before the final evidence JSON is written.
	request := json.RawMessage(encoded)
	dropped := c.drop != nil && c.drop(q)
	var response *tikvrpc.Response
	if dropped {
		err = context.Canceled
	} else {
		response, err = c.Client.SendRequest(ctx, addr, q, timeout)
	}
	event := map[string]any{"actor": c.actor, "command": q.Type.String(), "request": request, "dropped": dropped}
	if err != nil {
		event["error"] = err.Error()
	}
	if response != nil {
		event["response"] = response.Resp
	}
	c.mu.Lock()
	c.log = append(c.log, event)
	c.mu.Unlock()
	return response, err
}

func (c *resolutionTransport) events() []map[string]any {
	c.mu.Lock()
	defer c.mu.Unlock()
	return append([]map[string]any(nil), c.log...)
}

func (c *resolutionTransport) count(command string) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	n := 0
	for _, event := range c.log {
		if event["command"] == command {
			n++
		}
	}
	return n
}

func resolutionState(h *harness) map[string]*kvrpcpb.MvccInfo {
	return map[string]*kvrpcpb.MvccInfo{"K1": h.mvcc(1), "K2": h.mvcc(2), "K3": h.mvcc(3)}
}

func resolutionOwnWrite(info *kvrpcpb.MvccInfo, start, commit uint64) bool {
	for _, write := range info.GetWrites() {
		if write.StartTs == start && write.CommitTs == commit {
			return true
		}
	}
	return false
}

func resolutionWait(t *testing.T, label string, condition func() bool) {
	t.Helper()
	deadline := time.Now().Add(20 * time.Second)
	for !condition() {
		if time.Now().After(deadline) {
			t.Fatalf("timeout waiting for %s", label)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

func resolutionPD(t *testing.T, path string, value any) []byte {
	t.Helper()
	host, _, err := net.SplitHostPort(os.Getenv("SI_PD"))
	if err != nil || net.ParseIP(host) == nil || !net.ParseIP(host).IsLoopback() {
		t.Fatalf("administrator endpoint must be the isolated loopback PD: %q", os.Getenv("SI_PD"))
	}
	client := &http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{Proxy: nil}}
	defer client.CloseIdleConnections()
	var response *http.Response
	if value == nil {
		response, err = client.Get("http://" + os.Getenv("SI_PD") + path)
	} else {
		body, encodeErr := json.Marshal(value)
		if encodeErr != nil {
			t.Fatal(encodeErr)
		}
		response, err = client.Post("http://"+os.Getenv("SI_PD")+path, "application/json", bytes.NewReader(body))
	}
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	if err != nil || response.StatusCode != http.StatusOK {
		t.Fatalf("PD %s: status=%d body=%s err=%v", path, response.StatusCode, body, err)
	}
	return body
}

func TestNativeBatchResolutionAfterMerge(t *testing.T) {
	writer := siClient(t)
	resolver := siClient(t)
	inspector := siClient(t)
	h := &harness{c: inspector, prefix: fmt.Sprintf("batch-resolution-%d", time.Now().UnixNano()),
		primary: 1, keys: []int{1, 2, 3}, times: map[int]uint64{}}
	evidence := map[string]any{"prefix": h.prefix, "prefix_kind": "real_client_async_commit_then_partial_resolver_cleanup", "status": "INCOMPLETE"}
	completed := false
	// Register this first so it runs after owner rollback and PD configuration
	// restoration. A later cleanup failure must not leave an earlier JSON PASS.
	defer func() {
		if t.Failed() {
			evidence["status"] = "FAIL"
		} else if completed {
			evidence["status"] = "PASS"
		}
		siResult(t, "batch-resolution", evidence)
	}()
	// bootstrap intentionally runs one store. Match PD's desired replica count
	// so its administrative merge health check can succeed, then restore it.
	var replication map[string]any
	if err := json.Unmarshal(resolutionPD(t, "/pd/api/v1/config/replicate", nil), &replication); err != nil {
		t.Fatal(err)
	}
	evidence["previous_max_replicas"] = replication["max-replicas"]
	resolutionPD(t, "/pd/api/v1/config/replicate", map[string]any{"max-replicas": 1})
	defer resolutionPD(t, "/pd/api/v1/config/replicate", map[string]any{"max-replicas": replication["max-replicas"]})
	// Bound the administrative change by split points created around this test's
	// own keys, including its end boundary; no unrelated key range is merged.
	if _, err := writer.SplitRegions(ctx, [][]byte{h.key(1), h.key(2), h.key(3), h.key(4)}, false, nil); err != nil {
		t.Fatal(err)
	}
	regionIDs := map[int]uint64{}
	resolutionWait(t, "three distinct test regions", func() bool {
		for _, k := range []int{1, 2, 3} {
			r, err := inspector.GetPDClient().GetRegion(ctx, h.key(k))
			if err != nil || r == nil || r.Meta == nil {
				return false
			}
			regionIDs[k] = r.Meta.Id
		}
		return regionIDs[1] != regionIDs[2] && regionIDs[2] != regionIDs[3] && regionIDs[1] != regionIDs[3]
	})
	evidence["regions_before"] = regionIDs
	writerTransport := &resolutionTransport{Client: writer.GetTiKVClient(), actor: "writer", drop: func(q *tikvrpc.Request) bool {
		return q.Type == tikvrpc.CmdCommit
	}}
	writer.SetTiKVClient(writerTransport)
	defer func() { evidence["writer_rpc"] = writerTransport.events() }()
	txn := siBegin(t, writer, "async")
	siWrite(t, txn, [][]byte{h.key(1), h.key(2), h.key(3)}, "value")
	siCommit(t, txn)
	h.times[1] = txn.StartTS()
	commitTS := txn.CommitTS()
	evidence["writer_start_ts"], evidence["writer_commit_ts"] = txn.StartTS(), commitTS
	resolutionWait(t, "all three writer Commit requests to be dropped", func() bool { return writerTransport.count("Commit") >= 3 })
	prepared := resolutionState(h)
	evidence["after_writer_commit_ok"] = prepared
	for key, info := range prepared {
		if info.GetLock() == nil || info.Lock.StartTs != txn.StartTS() || len(info.Writes) != 0 {
			t.Fatalf("real async commit did not leave prepared %s under commit-message loss: %v", key, info)
		}
	}
	locks := h.scanLock(1)
	if len(locks) != 1 || !locks[0].UseAsyncCommit || !bytes.Equal(locks[0].PrimaryLock, h.key(1)) {
		t.Fatalf("writer silently fell back or selected a different primary: %v", locks)
	}
	evidence["primary_async_lock"] = locks[0]
	// Use the actual advertised TTL; no server data or request TTL is rewritten.
	resolutionWait(t, "natural async-lock TTL expiration", func() bool {
		now, err := resolver.GetTimestamp(ctx)
		return err == nil && oracle.ExtractPhysical(now) > oracle.ExtractPhysical(txn.StartTS())+int64(locks[0].LockTtl)
	})
	var partialLoss atomic.Bool
	partialLoss.Store(true)
	resolverTransport := &resolutionTransport{Client: resolver.GetTiKVClient(), actor: "resolver", drop: func(q *tikvrpc.Request) bool {
		if q.Type != tikvrpc.CmdResolveLock || !partialLoss.Load() {
			return false
		}
		keys := q.ResolveLock().Keys
		return len(keys) != 1 || !bytes.Equal(keys[0], h.key(2))
	}}
	resolver.SetTiKVClient(resolverTransport)
	defer func() { evidence["resolver_rpc"] = resolverTransport.events() }()
	caller := siBegin(t, resolver, "2pc")
	caller.SetPessimistic(true)
	defer caller.Rollback()
	firstErr := caller.LockKeysWithWaitTime(ctx, 5000, h.key(3))
	if firstErr == nil {
		t.Fatal("partial cleanup fault did not reach the actual caller")
	}
	evidence["first_lock_keys_error"] = firstErr.Error()
	partial := resolutionState(h)
	evidence["after_partial_cleanup"] = partial
	if !resolutionOwnWrite(partial["K2"], txn.StartTS(), commitTS) || partial["K2"].Lock != nil ||
		partial["K1"].GetLock() == nil || partial["K3"].GetLock() == nil {
		t.Fatalf("prefix did not commit only K2: %v", partial)
	}
	queriesBefore := resolverTransport.count("CheckTxnStatus")
	status, err := resolver.GetLockResolver().GetTxnStatus(txn.StartTS(), 0, h.key(1))
	if err != nil || !status.IsCommitted() || status.CommitTS() != commitTS || resolverTransport.count("CheckTxnStatus") != queriesBefore {
		t.Fatalf("public cache lookup did not return the resolver's determined status without RPC: %v / %v", status, err)
	}
	evidence["cache_proof"] = map[string]any{"is_committed": status.IsCommitted(), "commit_ts": status.CommitTS(),
		"retained_ttl": status.TTL(), "new_check_txn_status_rpcs": resolverTransport.count("CheckTxnStatus") - queriesBefore,
		"durable_primary_still_locked": partial["K1"].Lock != nil}
	// Merging these newly created adjacent regions is an actual topology change.
	// The existing resolver's RegionCache is not manually seeded or rewritten.
	merge := map[string]any{"name": "merge-region", "source_region_id": regionIDs[2], "target_region_id": regionIDs[3]}
	resolutionPD(t, "/pd/api/v1/operators", merge)
	evidence["merge_operator"] = merge
	var mergedRegion uint64
	resolutionWait(t, "actual K2/K3 Region merge", func() bool {
		r2, err2 := inspector.GetPDClient().GetRegion(ctx, h.key(2))
		r3, err3 := inspector.GetPDClient().GetRegion(ctx, h.key(3))
		if err2 != nil || err3 != nil || r2 == nil || r3 == nil || r2.Meta == nil || r3.Meta == nil || r2.Meta.Id != r3.Meta.Id {
			return false
		}
		mergedRegion = r2.Meta.Id
		return true
	})
	evidence["merged_region_id"] = mergedRegion
	// A fresh observer avoids the simple raw-RPC harness's stale routing entry.
	// The resolver under test keeps its original RegionCache throughout.
	h.c = siClient(t)
	evidence["inspection_client_recreated_after_merge"] = true
	// Observe the genuine short-batch reply and its state effect separately from
	// the current client's cached retry path. The query does not clean K3.
	short := h.send(2, tikvrpc.CmdCheckSecondaryLocks, &kvrpcpb.CheckSecondaryLocksRequest{
		Keys: [][]byte{h.key(2), h.key(3)}, StartVersion: txn.StartTS(),
	}).(*kvrpcpb.CheckSecondaryLocksResponse)
	afterShort := h.mvcc(3)
	evidence["short_batch_reply"], evidence["K3_after_short_batch"] = short, afterShort
	if short.Error != nil || short.CommitTs != commitTS || len(short.Locks) != 0 || afterShort.GetLock() == nil || afterShort.Lock.StartTs != txn.StartTS() {
		t.Fatalf("server short-batch contract differs from investigated condition: reply=%v K3=%v", short, afterShort)
	}
	partialLoss.Store(false)
	checksBefore := resolverTransport.count("CheckSecondaryLocks")
	queriesBefore = resolverTransport.count("CheckTxnStatus")
	start := time.Now()
	err = caller.LockKeysWithWaitTime(ctx, 5000, h.key(3))
	evidence["cached_retry_seconds"] = time.Since(start).Seconds()
	if err != nil {
		t.Fatalf("healthy cached retry did not acquire K3: %v", err)
	}
	evidence["cached_retry_check_secondaries"] = resolverTransport.count("CheckSecondaryLocks") - checksBefore
	evidence["cached_retry_query_primary"] = resolverTransport.count("CheckTxnStatus") - queriesBefore
	final := resolutionState(h)
	evidence["after_cached_retry"] = final
	if resolverTransport.count("CheckSecondaryLocks") != checksBefore || resolverTransport.count("CheckTxnStatus") != queriesBefore {
		t.Fatal("cached determined retry unexpectedly queried transaction/secondary status again")
	}
	for key, info := range final {
		if !resolutionOwnWrite(info, txn.StartTS(), commitTS) || (info.GetLock() != nil && info.Lock.StartTs == txn.StartTS()) {
			t.Errorf("cached cleanup omitted old transaction key %s: %v", key, info)
		}
	}
	// MvccGetByKey does not necessarily expose an in-memory pessimistic lock.
	// Independently prove acquisition: another real transaction must fail nowait,
	// then succeed after the owner releases it.
	competitorTransport := &resolutionTransport{Client: h.c.GetTiKVClient(), actor: "competitor"}
	h.c.SetTiKVClient(competitorTransport)
	defer func() { evidence["competitor_rpc"] = competitorTransport.events() }()
	competitor := siBegin(t, h.c, "2pc")
	competitor.SetPessimistic(true)
	defer competitor.Rollback()
	conflict := competitor.LockKeysWithWaitTime(ctx, kv.LockNoWait, h.key(3))
	if !errors.Is(conflict, tikverr.ErrLockAcquireFailAndNoWaitSet) {
		t.Fatalf("successful caller did not exclude a competing lock: %v", conflict)
	}
	evidence["competing_nowait_error"] = conflict.Error()
	if err := caller.Rollback(); err != nil {
		t.Fatal(err)
	}
	if err := competitor.LockKeysWithWaitTime(ctx, kv.LockNoWait, h.key(3)); err != nil {
		t.Fatalf("released lock could not be acquired by competitor: %v", err)
	}
	evidence["competitor_acquired_after_release"] = true
	if !strings.Contains(firstErr.Error(), "canceled") {
		t.Errorf("first failure did not reflect the injected request loss: %v", firstErr)
	}
	evidence["caller_acquired_K3"] = true
	completed = true
}
