package main

import (
	"fmt"
	"strings"
	"testing"

	"github.com/pingcap/kvproto/pkg/kvrpcpb"
)

func TestSecondaryReplyContract(t *testing.T) {
	h := &harness{prefix: "reply-contract", primary: 1, times: map[int]uint64{1: 100, 2: 200, 3: 300}}
	locked := Evidence{Kind: "locked", T: 1, K: 2, Ts: 2}
	modelLock := Lock{Owner: 1, Phase: "prewrite", Min: 2, Async: true}
	response := func() *kvrpcpb.CheckSecondaryLocksResponse {
		return &kvrpcpb.CheckSecondaryLocksResponse{Locks: []*kvrpcpb.LockInfo{{
			PrimaryLock: h.key(1), Key: h.key(2), LockVersion: h.ts(1),
			LockType: kvrpcpb.Op_Put, UseAsyncCommit: true, MinCommitTs: h.ts(2),
		}}}
	}
	require(h.checkSecondaryReply(response(), locked, modelLock) == locked, "valid locked reply rejected")
	syncReply := response()
	syncReply.Locks[0].UseAsyncCommit = false
	syncEvidence := Evidence{Kind: "sync", T: 1, K: 2}
	require(h.checkSecondaryReply(syncReply, syncEvidence, modelLock) == syncEvidence, "valid synchronous reply rejected")
	for _, expected := range []Evidence{{Kind: "aborted", T: 1, K: 2}, {Kind: "committed", T: 1, K: 2, Ts: 2}} {
		reply := &kvrpcpb.CheckSecondaryLocksResponse{CommitTs: h.ts(expected.Ts)}
		require(h.checkSecondaryReply(reply, expected, Lock{}) == expected, "valid terminal reply rejected")
	}
	faults := map[string]func(*kvrpcpb.CheckSecondaryLocksResponse){
		"false_abort":     func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.Locks = nil },
		"false_commit":    func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.Locks = nil; r.CommitTs = h.ts(2) },
		"extra_lock":      func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.Locks = append(r.Locks, r.Locks[0]) },
		"lock_and_commit": func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.CommitTs = h.ts(2) },
		"wrong_key":       func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.Locks[0].Key = h.key(3) },
		"wrong_owner":     func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.Locks[0].LockVersion = h.ts(2) },
		"wrong_primary":   func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.Locks[0].PrimaryLock = h.key(3) },
		"wrong_phase":     func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.Locks[0].LockType = kvrpcpb.Op_PessimisticLock },
		"wrong_bound":     func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.Locks[0].MinCommitTs = h.ts(3) },
		"false_fallback":  func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.Locks[0].UseAsyncCommit = false },
		"key_error":       func(r *kvrpcpb.CheckSecondaryLocksResponse) { r.Error = &kvrpcpb.KeyError{Abort: "injected"} },
	}
	for name, corrupt := range faults {
		t.Run(name, func(t *testing.T) {
			reply := response()
			corrupt(reply)
			failure := caughtPanic(func() { h.checkSecondaryReply(reply, locked, modelLock) })
			if !strings.Contains(failure, "secondary reply") {
				t.Fatalf("fault accepted or wrong rejection: %s", failure)
			}
		})
	}
}

func TestCommittedReplyContract(t *testing.T) {
	h := &harness{times: map[int]uint64{1: 100, 2: 200, 3: 300}}
	expected := Evidence{Kind: "committed", T: 1, K: 1, Ts: 2}
	h.checkCommittedReply(&kvrpcpb.CheckTxnStatusResponse{CommitVersion: h.ts(2)}, expected)
	for _, ts := range []uint64{0, h.ts(3)} {
		t.Run(fmt.Sprint(ts), func(t *testing.T) {
			failure := caughtPanic(func() { h.checkCommittedReply(&kvrpcpb.CheckTxnStatusResponse{CommitVersion: ts}, expected) })
			if !strings.Contains(failure, "primary status reply mismatch") {
				t.Fatalf("wrong timestamp accepted: %s", failure)
			}
		})
	}
	failure := caughtPanic(func() {
		h.checkCommittedReply(&kvrpcpb.CheckTxnStatusResponse{CommitVersion: h.ts(2), LockTtl: 1}, expected)
	})
	if !strings.Contains(failure, "primary status reply mismatch") {
		t.Fatalf("nonterminal reply accepted: %s", failure)
	}
}

func TestPrimaryObservationContract(t *testing.T) {
	h := &harness{prefix: "primary-contract", primary: 1, keys: []int{1, 2, 3}, times: map[int]uint64{1: 100, 2: 200, 3: 300}}
	expected := Evidence{Kind: "asyncPrimary", T: 1, K: 1, Ts: 2}
	response := func() *kvrpcpb.CheckTxnStatusResponse {
		return &kvrpcpb.CheckTxnStatusResponse{LockTtl: 1000, LockInfo: &kvrpcpb.LockInfo{
			PrimaryLock: h.key(1), Key: h.key(1), LockVersion: h.ts(1), LockType: kvrpcpb.Op_Put,
			UseAsyncCommit: true, MinCommitTs: h.ts(2), Secondaries: [][]byte{h.key(2), h.key(3)},
		}}
	}
	h.checkPrimaryLockReply(response(), expected)
	syncReply := response()
	syncReply.LockInfo.UseAsyncCommit = false
	syncReply.LockInfo.Secondaries = nil
	h.checkPrimaryLockReply(syncReply, Evidence{Kind: "syncPrimary", T: 1, K: 1, Ts: 2})
	faults := map[string]func(*kvrpcpb.CheckTxnStatusResponse){
		"wrong_bound":         func(r *kvrpcpb.CheckTxnStatusResponse) { r.LockInfo.MinCommitTs = h.ts(3) },
		"wrong_mode":          func(r *kvrpcpb.CheckTxnStatusResponse) { r.LockInfo.UseAsyncCommit = false },
		"missing_secondary":   func(r *kvrpcpb.CheckTxnStatusResponse) { r.LockInfo.Secondaries = r.LockInfo.Secondaries[:1] },
		"duplicate_secondary": func(r *kvrpcpb.CheckTxnStatusResponse) { r.LockInfo.Secondaries = [][]byte{h.key(2), h.key(2)} },
		"wrong_secondary":     func(r *kvrpcpb.CheckTxnStatusResponse) { r.LockInfo.Secondaries = [][]byte{h.key(2), h.key(4)} },
		"wrong_primary":       func(r *kvrpcpb.CheckTxnStatusResponse) { r.LockInfo.PrimaryLock = h.key(2) },
		"terminal":            func(r *kvrpcpb.CheckTxnStatusResponse) { r.LockTtl = 0 },
	}
	for name, corrupt := range faults {
		t.Run(name, func(t *testing.T) {
			r := response()
			corrupt(r)
			failure := caughtPanic(func() { h.checkPrimaryLockReply(r, expected) })
			if !strings.Contains(failure, "primary lock reply") {
				t.Fatalf("corrupted observation accepted: %s", failure)
			}
		})
	}
}
