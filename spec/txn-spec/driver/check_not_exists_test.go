package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/pingcap/failpoint"
	"github.com/pingcap/kvproto/pkg/kvrpcpb"
	tikverr "github.com/tikv/client-go/v2/error"
	"github.com/tikv/client-go/v2/kv"
	"github.com/tikv/client-go/v2/tikv"
	"github.com/tikv/client-go/v2/tikvrpc"
	"github.com/tikv/client-go/v2/tikvrpc/interceptor"
	"github.com/tikv/client-go/v2/txnkv"
	"github.com/tikv/client-go/v2/util"
)

func checkOnlyPrimaryLock(t *testing.T, c *txnkv.Client, key []byte, start uint64) *kvrpcpb.LockInfo {
	t.Helper()
	bo := tikv.NewBackoffer(ctx, 5000)
	location, err := c.GetRegionCache().LocateKey(bo, key)
	if err != nil {
		t.Fatal(err)
	}
	q := tikvrpc.NewRequest(tikvrpc.CmdScanLock, &kvrpcpb.ScanLockRequest{
		MaxVersion: start, StartKey: key, EndKey: append(append([]byte{}, key...), 0), Limit: 1,
	})
	r, err := c.SendReq(bo, q, location.Region, 5*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	regionErr, err := r.GetRegionError()
	if err != nil || regionErr != nil {
		t.Fatalf("lock observation region error: %v / %v", regionErr, err)
	}
	response := r.Resp.(*kvrpcpb.ScanLockResponse)
	if response.Error != nil || len(response.Locks) != 1 || response.Locks[0].LockVersion != start {
		t.Fatalf("expected this transaction's surviving primary: %v", response)
	}
	return response.Locks[0]
}

// This is a real client-go coordinator/resolver observation, not a replay of a
// model-selected decision. The error case intentionally records the current
// implementation violation. Async OFF is a policy control, not a product patch.
func TestNativeCheckNotExistsRecovery(t *testing.T) {
	tikv.EnableFailpoints()
	const cleanupPoint = "tikvclient/commitFailedSkipCleanup"
	if err := failpoint.Enable(cleanupPoint, "return"); err != nil {
		t.Fatal(err)
	}
	// siClient's later cleanup closes the store before disabling this point, so
	// no delayed cleanup goroutine can escape the intended test condition.
	t.Cleanup(func() {
		if err := failpoint.Disable(cleanupPoint); err != nil {
			t.Error(err)
		}
	})
	c := siClient(t)
	rows := []map[string]any{}
	for _, tc := range []struct {
		name, mode string
		present    bool
		extra      bool
	}{
		{"async-existing", "async", true, false},
		{"2pc-existing", "2pc", true, false},
		{"async-absent", "async", false, false},
		{"2pc-absent", "2pc", false, false},
		{"async-existing-secondary", "async", true, true},
		{"2pc-existing-secondary", "2pc", true, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			prefix := fmt.Sprintf("check-only-%d-%s", time.Now().UnixNano(), tc.name)
			a, other, b := []byte(prefix+"/1"), []byte(prefix+"/2"), []byte(prefix+"/3")
			seed := siBegin(t, c, "2pc")
			seedKeys := [][]byte{a}
			if tc.extra {
				seedKeys = append(seedKeys, other)
			}
			if tc.present {
				seedKeys = append(seedKeys, b)
			}
			siWrite(t, seed, seedKeys, "old")
			siCommit(t, seed)
			if _, err := c.SplitRegions(ctx, [][]byte{b}, false, nil); err != nil {
				t.Fatal(err)
			}

			tx := siBegin(t, c, tc.mode)
			if err := tx.Set(a, []byte("new")); err != nil {
				t.Fatal(err)
			}
			if tc.extra {
				if err := tx.Set(other, []byte("new")); err != nil {
					t.Fatal(err)
				}
			}
			if err := tx.GetMemBuffer().SetWithFlags(b, []byte("provisional"), kv.SetPresumeKeyNotExists); err != nil {
				t.Fatal(err)
			}
			if err := tx.Delete(b); err != nil {
				t.Fatal(err)
			}
			primaryReady := make(chan struct{})
			var readyOnce sync.Once
			var mu sync.Mutex
			observedCheck, observedPrimary := false, false
			primaryAsync := false
			var storedSecondaries [][]byte
			tx.SetRPCInterceptor(interceptor.NewRPCInterceptor("check-only-order", func(next interceptor.RPCInterceptorFunc) interceptor.RPCInterceptorFunc {
				return func(target string, q *tikvrpc.Request) (*tikvrpc.Response, error) {
					if q.Type != tikvrpc.CmdPrewrite {
						return next(target, q)
					}
					hasPrimary, hasCheck := false, false
					for _, mutation := range q.Prewrite().Mutations {
						hasPrimary = hasPrimary || bytes.Equal(mutation.Key, a)
						hasCheck = hasCheck || mutation.Op == kvrpcpb.Op_CheckNotExists
					}
					// A stale Region route may initially contain both keys. Let that
					// request receive its real Region error and regroup normally.
					if hasCheck && !hasPrimary {
						select {
						case <-primaryReady:
						case <-time.After(15 * time.Second):
							return nil, fmt.Errorf("primary prewrite did not complete before the check")
						}
					}
					r, err := next(target, q)
					if err != nil || r == nil {
						return r, err
					}
					regionErr, err := r.GetRegionError()
					if err != nil || regionErr != nil {
						return r, err
					}
					response := r.Resp.(*kvrpcpb.PrewriteResponse)
					mu.Lock()
					defer mu.Unlock()
					if hasPrimary && !hasCheck && len(response.Errors) == 0 {
						observedPrimary = true
						primaryAsync = q.Prewrite().UseAsyncCommit && response.MinCommitTs > 0
						storedSecondaries = q.Prewrite().Secondaries
						readyOnce.Do(func() { close(primaryReady) })
					}
					if hasCheck && !hasPrimary {
						observedCheck = true
					}
					return r, nil
				}
			}))
			commitCtx, cancel := context.WithTimeout(util.SetSessionID(ctx, uint64(69832)), 20*time.Second)
			err := tx.Commit(commitCtx)
			cancel()
			var duplicate *tikverr.ErrKeyExist
			if tc.present {
				if !errors.As(err, &duplicate) {
					t.Fatalf("expected the real AlreadyExist result, got %v", err)
				}
			} else if err != nil {
				t.Fatal(err)
			}
			mu.Lock()
			if !observedPrimary || !observedCheck || primaryAsync != (tc.mode == "async") {
				t.Fatalf("missing split prewrite observations: primary=%t check=%t async=%t", observedPrimary, observedCheck, primaryAsync)
			}
			secondaryCount := len(storedSecondaries)
			for _, key := range storedSecondaries {
				if bytes.Equal(key, b) {
					t.Fatal("check-only key unexpectedly entered the recovery set")
				}
			}
			mu.Unlock()
			wantSecondaries := 0
			if tc.mode == "async" && tc.extra {
				wantSecondaries = 1
			}
			if secondaryCount != wantSecondaries {
				t.Fatalf("secondary count %d, want %d", secondaryCount, wantSecondaries)
			}
			if tc.present {
				lock := checkOnlyPrimaryLock(t, c, a, tx.StartTS())
				if lock.UseAsyncCommit != primaryAsync || len(lock.Secondaries) != secondaryCount {
					t.Fatalf("persisted primary disagrees with request metadata: %v", lock)
				}
			}
			// Use actual time and the real resolver. A read may wait for the
			// ordinary primary TTL; no timestamp oracle or decision is replaced.
			reader := siBegin(t, c, "2pc")
			defer reader.Rollback()
			readCtx, readCancel := context.WithTimeout(ctx, 20*time.Second)
			defer readCancel()
			value, readErr := reader.Get(readCtx, a)
			if readErr != nil {
				t.Fatal(readErr)
			}
			want := "new"
			if tc.present && tc.mode == "2pc" {
				want = "old"
			}
			if string(value.Value) != want {
				t.Fatalf("recovered data %q, want %q", value.Value, want)
			}
			if tc.extra {
				siGet(t, reader, other, want)
			}
			checkValue, checkErr := reader.Get(readCtx, b)
			if tc.present {
				if checkErr != nil || string(checkValue.Value) != "old" {
					t.Fatalf("check-only operation changed baseline: %q / %v", checkValue.Value, checkErr)
				}
			} else if !tikverr.IsErrNotFound(checkErr) {
				t.Fatalf("absent check key was materialized: %v", checkErr)
			}
			rows = append(rows, map[string]any{"case": tc.name, "async": primaryAsync,
				"operations": []string{"Put", "CheckNotExists"}, "secondary_count": secondaryCount,
				"check_initially_exists": tc.present, "definite_failure": duplicate != nil,
				"business_value": string(value.Value), "check_unchanged": true,
				"violation": tc.present && primaryAsync && string(value.Value) == "new"})
		})
	}
	if !t.Failed() {
		siResult(t, "check-not-exists", map[string]any{"status": "IMPLEMENTATION_VIOLATION",
			"scope": "real client-go Commit and resolver; cleanup skip injection; actual TTL; async-OFF policy control", "cases": rows})
	}
}
