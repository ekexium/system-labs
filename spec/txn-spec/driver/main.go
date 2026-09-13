package main

import (
	"crypto/sha256"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"runtime/debug"
	"sort"
	"time"

	"github.com/tikv/client-go/v2/txnkv"
)

func main() {
	pd := flag.String("pd", "127.0.0.1:12379", "disposable PD endpoint")
	traces := flag.String("traces", "../artifacts/traces", "normalized model traces")
	out := flag.String("out", "../artifacts/replay.json", "evidence file")
	phase := flag.String("phase", "all", "all, restart-prepare, or restart-recover")
	checkpoint := flag.String("checkpoint", "../artifacts/restart-state.json", "owned restart fixture")
	specPath := flag.String("spec", "../models/txn.qnt", "source matched by trace hashes")
	flag.Parse()
	report := map[string]any{"status": "RUNNING", "started_at": time.Now().UTC().Format(time.RFC3339), "checks": []any{}}
	code := 0
	defer func() {
		if e := recover(); e != nil {
			report["status"] = "FAIL"
			report["error"] = fmt.Sprint(e)
			code = 1
		}
		b, _ := json.MarshalIndent(report, "", "  ")
		must(os.WriteFile(*out, append(b, '\n'), 0644))
		fmt.Println(string(b))
		if code != 0 {
			os.Exit(code)
		}
	}()
	if b, ok := debug.ReadBuildInfo(); ok {
		report["build"] = b.String()
	}
	spec, err := os.ReadFile(*specPath)
	must(err)
	expectedSpecSHA = fmt.Sprintf("%x", sha256.Sum256(spec))
	c, err := txnkv.NewClient([]string{*pd})
	must(err)
	defer c.Close()
	run := fmt.Sprintf("spec-%d", time.Now().UnixNano())
	if *phase != "all" {
		report["checks"] = []any{restart(c, *phase, *checkpoint, run)}
		report["status"] = "PASS"
		return
	}
	checks := []any{}
	for _, mode := range []string{"2pc", "async", "one", "fallback", "one-fallback"} {
		for _, pess := range []bool{false, true} {
			checks = append(checks, coordinator(c, mode, pess, fmt.Sprintf("%s/%s/%t", run, mode, pess)))
			report["checks"] = checks
		}
	}
	checks = append(checks, coordinator(c, "split", false, run+"/split"))
	checks = append(checks, clientPipeline(c, run+"/client-pipeline"))
	checks = append(checks, boundaries(c, run+"/boundaries")...)
	report["checks"] = checks
	paths, err := filepath.Glob(filepath.Join(*traces, "*.json"))
	must(err)
	sort.Strings(paths)
	require(len(paths) > 0, "no model traces: full replay cannot pass empty")
	total := 0
	var replyControl *Trace
	covered := map[string]int{}
	for i, p := range paths {
		b, e := os.ReadFile(p)
		must(e)
		var tr Trace
		must(json.Unmarshal(b, &tr))
		h := newHarness(c, fmt.Sprintf("%s/trace/%d", run, i))
		n := h.replay(tr)
		if replyControl == nil {
			for _, st := range tr.Steps {
				if st.Action == "checkSecondary" && reportFor(st.State.Reports, st.T, st.K).Kind == "locked" {
					copyTrace := tr
					replyControl = &copyTrace
					break
				}
			}
		}
		total += n
		for _, st := range tr.Steps[1:] {
			covered[st.Action]++
		}
		checks = append(checks, map[string]any{"name": tr.Name, "steps": n, "rpc": h.rpc.Load(), "source_sha256": tr.SourceSHA})
		report["checks"] = checks
	}
	report["checks"] = checks
	require(replyControl != nil, "no locked-secondary trace for reply negative control")
	checks = append(checks, replyNegativeControl(c, *replyControl, run+"/reply-negative"))
	report["checks"] = checks
	report["trace_steps"] = total
	report["actions"] = covered
	report["status"] = "PASS"
}
