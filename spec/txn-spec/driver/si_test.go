package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/pingcap/kvproto/pkg/kvrpcpb"
	tikverr "github.com/tikv/client-go/v2/error"
	"github.com/tikv/client-go/v2/tikvrpc"
	"github.com/tikv/client-go/v2/tikvrpc/interceptor"
	"github.com/tikv/client-go/v2/txnkv"
	"github.com/tikv/client-go/v2/txnkv/transaction"
	"github.com/tikv/client-go/v2/util"
)

// These checks drive the real coordinator and compare it with independently
// chosen application histories. They do not replay expected model decisions.
func siClient(t *testing.T) *txnkv.Client {
	t.Helper()
	if os.Getenv("SI_PD") == "" || os.Getenv("SI_OUT") == "" {
		t.Skip("native SI tests require the isolated runtime from check.py")
	}
	c, e := txnkv.NewClient([]string{os.Getenv("SI_PD")})
	if e != nil {
		t.Fatal(e)
	}
	t.Cleanup(func() { c.Close() })
	return c
}
func siBegin(t *testing.T, c *txnkv.Client, mode string) *transaction.KVTxn {
	t.Helper()
	tx, e := c.Begin()
	if e != nil {
		t.Fatal(e)
	}
	tx.SetEnable1PC(mode == "one")
	tx.SetEnableAsyncCommit(mode == "async")
	return tx
}
func siGet(t *testing.T, tx *transaction.KVTxn, key []byte, want string) {
	t.Helper()
	got, e := tx.Get(ctx, key)
	if e != nil || string(got.Value) != want {
		t.Fatalf("get %s got %q / %v want %q", key, got.Value, e, want)
	}
}
func siSnapshot(t *testing.T, c *txnkv.Client, ts uint64, keys [][]byte, want string) {
	t.Helper()
	// Recreate the snapshot for each operation to avoid a local cache masking a
	// changed server answer. The timestamp, rather than cache contents, is stable.
	for _, key := range keys {
		got, e := c.GetSnapshot(ts).Get(ctx, key)
		if e != nil || string(got.Value) != want {
			t.Fatalf("snapshot %d key %s: %q / %v want %q", ts, key, got.Value, e, want)
		}
	}
}
func siWrite(t *testing.T, tx *transaction.KVTxn, keys [][]byte, value string) {
	t.Helper()
	for _, key := range keys {
		if e := tx.Set(key, []byte(value)); e != nil {
			t.Fatal(e)
		}
	}
}
func siCommit(t *testing.T, tx *transaction.KVTxn) {
	t.Helper()
	if e := tx.Commit(util.SetSessionID(context.Background(), uint64(78))); e != nil {
		t.Fatal(e)
	}
}
func siResult(t *testing.T, name string, v any) {
	t.Helper()
	b, e := json.MarshalIndent(v, "", "  ")
	if e != nil {
		t.Fatal(e)
	}
	if e = os.WriteFile(os.Getenv("SI_OUT")+"/"+name+".json", append(b, '\n'), 0644); e != nil {
		t.Fatal(e)
	}
	t.Log(string(b))
}
func TestNativeSI(t *testing.T) {
	c := siClient(t)
	rows := []any{}
	for _, mode := range []string{"2pc", "async", "one"} {
		t.Run(mode, func(t *testing.T) {
			prefix := fmt.Sprintf("si-%d-%s", time.Now().UnixNano(), mode)
			keys := [][]byte{[]byte(prefix + "/1"), []byte(prefix + "/2"), []byte(prefix + "/3")}
			if mode != "one" {
				_, e := c.SplitRegions(ctx, keys[1:], false, nil)
				if e != nil {
					t.Fatal(e)
				}
			}
			seed := siBegin(t, c, mode)
			siWrite(t, seed, keys, "old")
			siCommit(t, seed)
			old := siBegin(t, c, mode)
			defer old.Rollback()
			oldTS := old.StartTS()
			siSnapshot(t, c, oldTS, keys, "old")
			writer := siBegin(t, c, mode)
			siWrite(t, writer, keys, "new")
			// This reader starts after the writer but publishes no key read before
			// Commit. startTS+1 and per-key read barriers alone cannot protect it.
			unpublished := siBegin(t, c, mode)
			defer unpublished.Rollback()
			unpublishedTS := unpublished.StartTS()
			for _, k := range keys {
				siGet(t, writer, k, "new")
			}
			siSnapshot(t, c, oldTS, keys, "old")
			var mu sync.Mutex
			counts := map[string]int{}
			writer.SetRPCInterceptor(interceptor.NewRPCInterceptor("si-observe", func(next interceptor.RPCInterceptorFunc) interceptor.RPCInterceptorFunc {
				return func(target string, q *tikvrpc.Request) (*tikvrpc.Response, error) {
					r, e := next(target, q)
					mu.Lock()
					defer mu.Unlock()
					counts[q.Type.String()]++
					if e == nil && r != nil && q.Type == tikvrpc.CmdPrewrite {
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
			siCommit(t, writer)
			if writer.CommitTS() <= unpublishedTS {
				t.Fatalf("commit %d must follow pre-existing unpublished snapshot %d", writer.CommitTS(), unpublishedTS)
			}
			siSnapshot(t, c, unpublishedTS, keys, "old")
			siSnapshot(t, c, oldTS, keys, "old")
			fresh := siBegin(t, c, mode)
			defer fresh.Rollback()
			if fresh.StartTS() < writer.CommitTS() {
				t.Fatalf("fresh snapshot %d precedes acknowledged commit %d", fresh.StartTS(), writer.CommitTS())
			}
			siSnapshot(t, c, fresh.StartTS(), keys, "new")
			mu.Lock()
			if mode == "one" && counts["one_success"] == 0 {
				t.Fatal("1PC fallback hides target path")
			}
			if mode == "async" && counts["async_success"] < 3 {
				t.Fatalf("missing 3-region async path: %v", counts)
			}
			mu.Unlock()
			// Two overlapping optimistic write transactions start before either commits.
			// The later committer must reject its stale write, even on another commit mode.
			a, b := siBegin(t, c, mode), siBegin(t, c, mode)
			siWrite(t, a, keys, "winner")
			siWrite(t, b, keys, "loser")
			siCommit(t, a)
			losingErr := b.Commit(ctx)
			if !tikverr.IsErrWriteConflict(losingErr) {
				t.Fatalf("stale writer must fail with write conflict, got %v", losingErr)
			}
			latest := siBegin(t, c, mode)
			defer latest.Rollback()
			siSnapshot(t, c, latest.StartTS(), keys, "winner")
			rows = append(rows, map[string]any{"mode": mode, "keys": 3, "separate_regions": mode != "one", "own_writes": true, "no_dirty_read": true, "old_snapshot_stable": true, "fresh_snapshot_visible": true, "write_conflict": losingErr.Error(), "start_ts": writer.StartTS(), "commit_ts": writer.CommitTS(), "old_snapshot": oldTS, "unpublished_snapshot": unpublishedTS, "unpublished_snapshot_stable": true, "fresh_snapshot": fresh.StartTS(), "rpc": counts})
		})
	}
	siResult(t, "si-properties", rows)
}

type siCheckpoint struct {
	Mode     string   `json:"mode"`
	Keys     [][]byte `json:"keys"`
	OldTS    uint64   `json:"old_ts"`
	CommitTS uint64   `json:"commit_ts"`
	FreshTS  uint64   `json:"fresh_ts"`
}

func TestNativeSIRestartPrepare(t *testing.T) {
	c := siClient(t)
	saved := []siCheckpoint{}
	for _, mode := range []string{"2pc", "async", "one"} {
		prefix := fmt.Sprintf("si-restart-%d-%s", time.Now().UnixNano(), mode)
		keys := [][]byte{[]byte(prefix + "/1"), []byte(prefix + "/2"), []byte(prefix + "/3")}
		if mode != "one" {
			_, e := c.SplitRegions(ctx, keys[1:], false, nil)
			if e != nil {
				t.Fatal(e)
			}
		}
		seed := siBegin(t, c, mode)
		siWrite(t, seed, keys, "old")
		siCommit(t, seed)
		old := siBegin(t, c, mode)
		oldTS := old.StartTS()
		old.Rollback()
		tx := siBegin(t, c, mode)
		siWrite(t, tx, keys, "confirmed")
		siCommit(t, tx)
		fresh := siBegin(t, c, mode)
		freshTS := fresh.StartTS()
		fresh.Rollback()
		// The coordinator's successful return is the assertion boundary. We retain
		// only the external oracle timestamps and keys, not a live client or cache.
		saved = append(saved, siCheckpoint{mode, keys, oldTS, tx.CommitTS(), freshTS})
	}
	siResult(t, "si-restart-checkpoint", saved)
}
func TestNativeSIRestartRecover(t *testing.T) {
	c := siClient(t)
	b, e := os.ReadFile(os.Getenv("SI_OUT") + "/si-restart-checkpoint.json")
	if e != nil {
		t.Fatal(e)
	}
	var saved []siCheckpoint
	if e = json.Unmarshal(b, &saved); e != nil {
		t.Fatal(e)
	}
	if len(saved) != 3 {
		t.Fatal("missing restart checkpoints")
	}
	for _, s := range saved {
		siSnapshot(t, c, s.OldTS, s.Keys, "old")
		siSnapshot(t, c, s.FreshTS, s.Keys, "confirmed")
		fresh := siBegin(t, c, s.Mode)
		if fresh.StartTS() < s.CommitTS {
			t.Fatal("new TSO precedes durable commit")
		}
		siSnapshot(t, c, fresh.StartTS(), s.Keys, "confirmed")
		fresh.Rollback()
	}
	siResult(t, "si-restart-recovered", map[string]any{"modes": 3, "keys_per_mode": 3, "old_snapshots_preserved": true, "confirmed_writes_preserved": true, "new_client_process": true})
}
