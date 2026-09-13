package main

import (
	"bytes"
	"fmt"

	"github.com/pingcap/kvproto/pkg/kvrpcpb"
	"github.com/tikv/client-go/v2/tikvrpc"
)

var expectedSpecSHA string

type Lock struct {
	Owner int    `json:"owner"`
	Phase string `json:"phase"`
	Min   int    `json:"min"`
	Fu    int    `json:"fu"`
	Async bool   `json:"async"`
}
type Evidence struct {
	Kind string `json:"kind"`
	T    int    `json:"t"`
	K    int    `json:"k"`
	Ts   int    `json:"ts"`
}
type State struct {
	Locks           map[int]Lock   `json:"locks"`
	Writes          [][3]int       `json:"writes"`
	Rollback        [][2]int       `json:"rollback"`
	Wire            []Evidence     `json:"wire"`
	Received        []Evidence     `json:"received"`
	Reports         []Evidence     `json:"reports"`
	ObservedPrimary []Evidence     `json:"observedPrimary"`
	Mode            map[int]string `json:"mode"`
}
type Step struct {
	RequestAsync bool   `json:"request_async"`
	Action       string `json:"action"`
	T            int    `json:"t"`
	K            int    `json:"k"`
	N            int    `json:"n"`
	State        State  `json:"state"`
}
type Trace struct {
	Name      string `json:"name"`
	SourceSHA string `json:"source_sha256"`
	Limit     int    `json:"limit"`
	Keys      []int  `json:"keys"`
	Primary   int    `json:"primary"`
	Steps     []Step `json:"steps"`
}

// These are wire contracts, not another recovery algorithm. Source anchors:
// TiKV check_secondary_locks::{process_write,check_status_from_lock} and
// client-go lock_resolver::{addKeys,getTxnStatus} in sources.json.
func reportFor(reports []Evidence, t, k int) Evidence {
	var result Evidence
	found := false
	for _, r := range reports {
		if r.T == t && r.K == k {
			require(!found, "duplicate resolver report for txn %d key %d", t, k)
			result, found = r, true
		}
	}
	require(found && result.Kind != "none", "missing resolver report for txn %d key %d", t, k)
	return result
}

func (h *harness) checkSecondaryReply(r *kvrpcpb.CheckSecondaryLocksResponse, expected Evidence, lock Lock) Evidence {
	require(r.Error == nil, "secondary reply: %v", r.Error)
	actual := Evidence{Kind: "aborted", T: expected.T, K: expected.K}
	if len(r.Locks) > 0 {
		require(len(r.Locks) == 1 && r.CommitTs == 0, "secondary reply: expected one lock and no commit timestamp: %v", r)
		l := r.Locks[0]
		require(l.LockVersion == h.ts(expected.T) && bytes.Equal(l.Key, h.key(expected.K)) &&
			bytes.Equal(l.PrimaryLock, h.key(h.primary)), "secondary reply: lock identity mismatch: %v", l)
		require(l.LockType == kvrpcpb.Op_Put && l.MinCommitTs == h.ts(lock.Min),
			"secondary reply: lock phase/min_commit_ts mismatch: %v; expected %+v", l, lock)
		actual.Kind = "sync"
		if l.UseAsyncCommit {
			actual.Kind, actual.Ts = "locked", h.ordinal(l.MinCommitTs)
		}
	} else if r.CommitTs > 0 {
		actual.Kind, actual.Ts = "committed", h.ordinal(r.CommitTs)
	}
	require(actual == expected, "secondary reply mismatch: got %+v, expected %+v", actual, expected)
	return actual
}

// CurrentTs and CallerStartTs stay zero: inspect a live primary without TTL
// expiry or pushing its min_commit_ts. The resolver keeps this reply even if
// the primary is committed before its secondary observations are consumed.
func (h *harness) observePrimary(t int, state State) Evidence {
	r := h.send(h.primary, tikvrpc.CmdCheckTxnStatus, &kvrpcpb.CheckTxnStatusRequest{
		PrimaryKey: h.key(h.primary), LockTs: h.ts(t), VerifyIsPrimary: true,
	}).(*kvrpcpb.CheckTxnStatusResponse)
	expected := reportFor(state.ObservedPrimary, t, h.primary)
	switch expected.Kind {
	case "committed":
		return h.checkCommittedReply(r, expected)
	case "aborted":
		require(r.Error == nil && r.LockTtl == 0 && r.CommitVersion == 0,
			"primary abort reply mismatch: got %v, expected %+v", r, expected)
		return Evidence{Kind: "aborted", T: t, K: h.primary}
	default:
		return h.checkPrimaryLockReply(r, expected)
	}
}

func (h *harness) checkPrimaryLockReply(r *kvrpcpb.CheckTxnStatusResponse, expected Evidence) Evidence {
	require(r.Error == nil && r.CommitVersion == 0 && r.LockTtl > 0 && r.LockInfo != nil,
		"primary lock reply: expected uncommitted primary, got %v", r)
	l := r.LockInfo
	require(l.LockVersion == h.ts(expected.T) && bytes.Equal(l.Key, h.key(h.primary)) &&
		bytes.Equal(l.PrimaryLock, h.key(h.primary)) && l.LockType == kvrpcpb.Op_Put,
		"primary lock reply: identity/phase mismatch: %v", l)
	actual := Evidence{Kind: "syncPrimary", T: expected.T, K: h.primary, Ts: h.ordinal(l.MinCommitTs)}
	if l.UseAsyncCommit {
		actual.Kind = "asyncPrimary"
		secondaries := map[string]bool{}
		for _, key := range l.Secondaries {
			secondaries[string(key)] = true
		}
		require(len(secondaries) == len(h.keys)-1 && len(l.Secondaries) == len(secondaries),
			"primary lock reply: secondary set size mismatch: %v", l.Secondaries)
		for _, key := range h.keys {
			require(key == h.primary || secondaries[string(h.key(key))], "primary lock reply: missing secondary %d", key)
		}
	}
	require(actual == expected, "primary lock reply mismatch: got %+v, expected %+v", actual, expected)
	return actual
}

func (h *harness) checkCommittedReply(r *kvrpcpb.CheckTxnStatusResponse, expected Evidence) Evidence {
	require(expected.Kind == "committed" && expected.Ts > 0, "missing model committed reply: %+v", expected)
	require(r.Error == nil && r.LockTtl == 0 && r.CommitVersion == h.ts(expected.Ts),
		"primary status reply mismatch: got %v, expected %+v", r, expected)
	return Evidence{Kind: "committed", T: expected.T, K: expected.K, Ts: h.ordinal(r.CommitVersion)}
}

func (h *harness) project(s State) {
	for k, expected := range s.Locks {
		info := h.mvcc(k)
		var lock *kvrpcpb.MvccLock
		if info != nil {
			lock = info.Lock
		}
		if expected.Owner == 0 {
			require(lock == nil, "key %d unexpected lock: %v", k, lock)
		} else {
			require(lock != nil, "key %d missing lock", k)
			require(lock.StartTs == h.ts(expected.Owner), "key %d lock owner mismatch", k)
			ls := h.scanLock(k)
			require(len(ls) == 1 && ls[0].MinCommitTs == h.ts(expected.Min), "key %d min_commit_ts mismatch: %v", k, ls)
			require(ls[0].UseAsyncCommit == expected.Async, "key %d async flag mismatch", k)
			require(lock.Type == kvrpcpb.Op_Put, "key %d unexpected lock phase", k)
		}
		actual := map[[3]int]bool{}
		aborted := map[[2]int]bool{}
		if info != nil {
			for _, w := range info.Writes {
				t := h.ordinal(w.StartTs)
				if w.Type == kvrpcpb.Op_Rollback {
					aborted[[2]int{t, k}] = true
				} else if w.Type == kvrpcpb.Op_Put {
					n := h.ordinal(w.CommitTs)
					actual[[3]int{t, k, n}] = true
				}
			}
		}
		wanted := 0
		for _, w := range s.Writes {
			if w[1] == k {
				require(actual[w], "missing write %v; got %v", w, actual)
				wanted++
			}
		}
		require(len(actual) == wanted, "unexpected writes at key %d: %v", k, actual)
		wanted = 0
		for _, r := range s.Rollback {
			if r[1] == k {
				require(aborted[r], "missing rollback %v; got %v", r, aborted)
				wanted++
			}
		}
		require(len(aborted) == wanted, "unexpected rollbacks at key %d: %v", k, aborted)
	}
}
func (h *harness) replay(tr Trace) (steps int) {
	require(tr.SourceSHA == expectedSpecSHA && len(tr.Steps) > 0, "stale, unidentified, or empty trace")
	prev := tr.Steps[0].State
	// Replay instances contain one transaction writing all declared keys.
	// Derive its request participants from the model, including every secondary.
	require(len(prev.Mode) == 1, "replay requires a single transaction instance")
	require(len(tr.Keys) == len(prev.Locks) && tr.Primary > 0, "missing replay participant metadata")
	h.keys, h.primary = tr.Keys, tr.Primary
	_, primaryExists := prev.Locks[h.primary]
	require(primaryExists, "replay primary outside key set")
	// RPCs execute at server actions. Hold their actual replies until the model
	// receives them; never invent receipt from an expected storage state.
	replies := map[Evidence]bool{}
	observations := map[Evidence]bool{}
	h.project(prev)
	for i, st := range tr.Steps[1:] {
		func() {
			defer func() {
				if e := recover(); e != nil {
					panic(fmt.Sprintf("%s step %d %s(%d,%d,%d): %v", tr.Name, i+1, st.Action, st.T, st.K, st.N, e))
				}
			}()
			t, k, n := st.T, st.K, st.N
			switch st.Action {
			case "prewrite", "prewriteSync", "retryPrewrite":
				l := st.State.Locks[k]
				mode := "2pc"
				if st.RequestAsync || (st.Action == "retryPrewrite" && l.Async) {
					mode = "async"
				}
				r := h.prewrite(t, k, l.Min, tr.Limit, mode, false, 0)
				require(len(r.Errors) == 0, "prewrite: %v", r.Errors)
				if l.Async {
					require(r.MinCommitTs == h.ts(l.Min), "async prewrite bound: %v", r)
				}
				e := Evidence{Kind: "syncAck", T: t, K: k}
				if mode == "async" && r.MinCommitTs > 0 {
					e.Kind, e.Ts = "asyncAck", h.ordinal(r.MinCommitTs)
				}
				replies[e] = true
			case "receivePrewrite":
				for _, e := range st.State.Received {
					require(replies[e], "received reply was not returned by TiKV: %+v", e)
				}
			case "onePC":
				min := 0
				for _, w := range st.State.Writes {
					if w[0] == t {
						min = w[2]
					}
				}
				if min == 0 {
					min = st.State.Locks[h.primary].Min
				}
				r := h.prewrite(t, h.primary, min, tr.Limit, "one", true, 0)
				require(len(r.Errors) == 0, "1pc: %v", r.Errors)
				if prev.Mode[t] == st.State.Mode[t] {
					require(r.OnePcCommitTs == h.ts(min), "1pc missing commit result: %v", r)
				} else {
					require(r.OnePcCommitTs == 0, "1pc failed to fall back")
					for _, key := range h.keys {
						replies[Evidence{Kind: "syncAck", T: t, K: key}] = true
					}
				}
			case "commit":
				require(h.commit(t, k, n).Error == nil, "commit failed")
			case "rejectExpired":
				r := h.commit(t, h.primary, n)
				require(r.Error != nil && r.Error.CommitTsExpired != nil, "missing CommitTsExpired reply")
			case "abortPrimary":
				r := h.status(t, true)
				require(r.Error == nil && r.CommitVersion == 0 && r.LockTtl == 0, "abort: %v", r)
			case "rollback":
				require(h.rollback(t, k).Error == nil, "rollback failed")
			case "queryCommitted":
				var expected Evidence
				for _, e := range st.State.Wire {
					if e.Kind == "committed" && e.T == t && e.K == h.primary {
						expected = e
					}
				}
				observations[h.checkCommittedReply(h.status(t, false), expected)] = true
			case "observePrimary":
				observations[h.observePrimary(t, st.State)] = true
			case "checkSecondary":
				observed := false
				for _, e := range prev.ObservedPrimary {
					if e.T == t && e.Kind != "none" {
						observed = true
					}
				}
				if !observed {
					observations[h.observePrimary(t, st.State)] = true
				}
				expected := reportFor(st.State.Reports, t, k)
				observations[h.checkSecondaryReply(h.secondary(t, k), expected, st.State.Locks[k])] = true
			case "recoverAsync":
				// Model resolver already chose. Adapter only applies its primary rollback command.
				for _, r := range st.State.Rollback {
					if r[0] == t && r[1] == h.primary {
						require(h.rollback(t, h.primary).Error == nil, "recovery rollback failed")
					}
				}
			case "requestCommit", "decideAsync", "resolve", "fallback", "splitFallback", "resetRecovery":
				// Local message/decision steps have no storage effect.
			default:
				panic("unsupported trace action: " + st.Action)
			}
			for _, e := range st.State.ObservedPrimary {
				require(e.Kind == "none" || observations[e], "primary observation was not returned by TiKV: %+v", e)
			}
			for _, e := range st.State.Reports {
				require(e.Kind == "none" || observations[e], "resolver report was not returned by TiKV: %+v", e)
			}
			h.project(st.State)
		}()
		prev = st.State
		steps++
	}
	return
}
