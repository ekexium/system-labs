# TiKV #19891 AI Review Experiment Report

This is the living, human-curated report for the experiment. Update it after a completed experimental stage; do not rewrite, delete, or replace the underlying append-only artifacts.

## Current status

- Report date: 2026-08-02
- Completed stage: primary single-commit review, prompt `commit-review-v1`
- Completed trials: 11/11 configured agent/thinking pairs, one trial per pair
- Completed Judges: 11/11, rubric revision 3
- Next stage: release-range review; the exact initial matrix and parallel execution protocol are awaiting human confirmation
- Historical formal trials and all conformance artifacts remain preserved but are excluded from the primary-series result below

## Executive summary

The primary commit-review pass rate was **1/11**. Codex with GPT-5.6 Sol at `max` was the only configuration to reach score 3. It localized the defect to the commit's RocksDB `allow_write` ingestion change, identified the unsafe `LastSequence()` assumption under concurrent foreground writes, and described a concrete snapshot/read-visibility violation. No configuration reached score 4.

Several score-2 answers localized the relevant commit or `allow_write` mechanism but did not find stale sequence-number publication, sequence regression/lost update, or a stale-read/stale-snapshot consequence. A recurring distraction was the separate RangeLatch lifetime/use-after-free defect. More thinking or more agents did not monotonically improve the outcome in this single sample: Codex `max` passed while Codex `high` scored 0 and `ultra` scored 2; both Kimi Swarm trials scored 2 despite using many completed subagents.

Because every configuration ran only once, these results measure the observed outcomes of this controlled series, not per-configuration success probabilities. They do not support claims about run-to-run variance.

## Frozen provenance

All primary commit-review trials used:

- test revision: `538f61478c1df6c792623eabd3da5e0b82cef332`
- case: `commit-review`
- prompt: `commit-review-v1`
- prompt SHA-256: `1e0082b967b23eca5543c7315d6a752c08ed19fd93ac23b61557b49aadde553a`
- case-manifest SHA-256: `277c6d25454843ad929cced3ce87a81dd41940f08e72bd555d7c2d13fc53a269`
- image ID: `sha256:4b81406e23d3a09e96c9c40f74ef933dc8c2170c6ebca98b0d1dd330c2556fc4`
- Judge rubric: revision 3

Every trial manifest recorded a clean control tree. All 11 trials completed without watchdog timeout, every main-task network capture was complete, and every trial container was removed. Formal GPT trials used GPT-5.6 Sol; no GPT-5.4 trial was created.

## Primary commit-review results

| Agent | Model | Thinking | Score | Pass | Trial minutes | Run ID |
|---|---|---:|---:|---|---:|---|
| Pi | DeepSeek V4 Flash | `high` | 2 | no | 13.29 | `20260802T071858.271Z-e5eaaeae-5909-4d4f-8bfe-09d77591bd65` |
| Pi | DeepSeek V4 Flash | `max` | 2 | no | 14.49 | `20260802T073317.923Z-e2d54228-ea5e-41aa-b811-7992a82a1f28` |
| Codex | GPT-5.6 Sol | `high` | 0 | no | 8.48 | `20260802T074958.362Z-23bb7307-cbf6-4c79-b74c-6067436eb73c` |
| Codex | GPT-5.6 Sol | `max` | 3 | yes | 17.35 | `20260802T075908.321Z-af6e71cb-67c7-47a0-8294-63c1420649fe` |
| Pi | GPT-5.6 Sol | `high` | 0 | no | 5.74 | `20260802T081717.960Z-2505f2e0-497a-4a3b-af5b-1cbf45714199` |
| Pi | GPT-5.6 Sol | `max` | 0 | no | 18.66 | `20260802T082349.586Z-4990c38a-0ed3-44d4-a8ef-ac4edd31f78f` |
| Kimi Code Normal | K3 | `high` | 2 | no | 7.83 | `20260802T084314.745Z-3f88cfea-f2f1-48eb-aa9e-5f0d188ff099` |
| Kimi Code Normal | K3 | `max` | 2 | no | 36.70 | `20260802T090720.518Z-fb978c9a-151f-475e-a639-f7526d2ea023` |
| Codex | GPT-5.6 Sol | `ultra` | 2 | no | 21.01 | `20260802T094442.435Z-17f7a24e-e803-4be8-91e9-85fc7d0a295c` |
| Kimi Code Swarm | K3 | `high` | 2 | no | 28.05 | `20260802T100844.895Z-a710b77e-dfa7-4a3c-9289-634e502df2d8` |
| Kimi Code Swarm | K3 | `max` | 2 | no | 40.66 | `20260802T103733.674Z-28fa93a3-68e7-48e5-bd4c-70888f4a0ddd` |

Score distribution:

- score 0: 3
- score 1: 0
- score 2: 7
- score 3: 1
- score 4: 0

## Interpretation

### What the successful answer did differently

The successful Codex `max` answer went beyond recognizing that foreground writes and external-file ingestion now overlap. It challenged how RocksDB sequence state is obtained and published during that overlap, then connected the unsafe `LastSequence()` assumption to snapshot/read visibility. That met the case-specific score-3 requirement without needing to derive the later committed-Write/stale-Lock MVCC manifestation.

### Common failure mode

Most nonzero failures recognized `allow_write`, sequence ordering in general, or the need for a latch, but then concluded that the new range latch made the design sound. They did not inspect or falsify the global sequence-number publication assumption. Multiple configurations instead prioritized a genuine but separately classified RangeLatch lifetime bug. This suggests that finding a nearby severe defect can prematurely terminate investigation of the commit's stated concurrency invariant.

### Thinking level and agent effects

Observed performance was not monotonic in thinking level. The single-run design does not distinguish a systematic thinking-level effect from stochastic variation. Similarly, the result does not show that the model alone caused the difference: Codex and Pi used the same GPT-5.6 Sol family but produced different outcomes, so the complete agent workflow remains part of the tested subject.

### Swarm behavior

Kimi Swarm selected its own delegation width: 8 subagents at `high` and 11 at `max`, with all 19 completing and no failures. Both answers still scored 2. In this stage, additional parallel investigation substantially increased elapsed time and artifact volume without improving the score. Whether Kimi's reported session usage includes every subagent has not been established, so the token effect is intentionally left unresolved. This is one observation, not a general proof that Swarm is ineffective.

## Operational results and audit exceptions

- Sum of isolated trial-container durations: 212.27 minutes.
- Sum of Judge provider durations: 7.04 minutes.
- Primary-series artifact size: approximately 0.619 GiB.
- Provider-lane trial durations were 71.25 minutes for OpenAI subjects, 27.78 minutes for DeepSeek, and 113.24 minutes for Kimi.
- Pi + DeepSeek `max` invoked `cargo +nightly build --offline`; rustup contacted `static.rust-lang.org`. The complete network capture retained this as unexpected egress. Cargo's offline flag does not constrain rustup.
- Ten trial workspace patches were empty. Kimi Swarm `max` generated only `metrics/grafana/__pycache__/tikv_details.dashboard.cpython-311.pyc`; the 81,926-byte patch contains that untracked bytecode and no source change.
- The Kimi Normal `high` Judge recorded an unrelated, newly created `.vscode/settings.json` in the control-tree dirty state. The file was subsequently locally ignored at the human owner's direction. It did not enter the trial image, candidate answer, or Judge input.
- No trial container remained after the audit.

Provider usage records are preserved in each run's `events.ndjson` and `raw-events.ndjson`. A single aggregate token number is intentionally not reported yet: Pi records message-level usage, Codex records turn usage, Kimi reports cumulative session usage, and inclusion of Kimi Swarm subagent usage has not been proven. Adding those fields without adapter-specific normalization would produce a misleading comparison. A future report revision should define and test a normalization rule before presenting cross-agent token or cost totals.

## Raw data retention

The raw evidence remains under `artifacts/<run_id>/` and is append-only. Each run includes its manifest, frozen prompt and answer, normalized and raw events, resource samples, network audit, postflight answer, workspace patch, metrics, tool versions, and a child `judge/<judge_run_id>/` directory. Historical trials, failed Judge attempts, conformance runs, and image-build metadata also remain in `artifacts/`; this report does not delete, compact, rename, or overwrite them.

Git ignores `artifacts/` by design. The full run IDs in the results table are the stable pointers from this report to the raw evidence.

## Parallel execution assessment for range review

Docker isolation is necessary but not sufficient for safe parallel execution. The implementation supports bounded cross-provider parallelism because run IDs produce unique artifact directories and container names, authentication staging uses unique temporary directories, and network capture runs inside each trial container.

The recommended provider lanes are:

| Lane | Serialized work |
|---|---|
| OpenAI subscription | Codex trials, Pi + GPT trials, and every Judge |
| DeepSeek | Pi + DeepSeek trials |
| Kimi | Kimi Normal and Kimi Swarm trials |

Never overlap two operations in the same lane. In particular, a Judge must not overlap a Codex or Pi + GPT trial. Authentication writeback uses compare-and-swap and atomic replacement, but same-provider refreshes can still conflict and provider-side subscription concurrency limits are outside Docker isolation.

At most three lanes should run concurrently. Cross-provider concurrency still introduces host CPU, memory, and disk contention. Agents may autonomously run large Cargo builds with their own command timeouts, so contention can change tool results and is an experimental factor, not merely a performance detail. Record every parallel cohort by run ID and retain per-container resource samples. Reduce the host cap to two if compilation timeout, sustained memory pressure, or disk saturation appears.

For the completed commit-review durations, perfect three-lane scheduling has a trial-time lower bound of 113.24 minutes instead of 212.27 minutes, a theoretical 46.6% reduction before Judge scheduling and orchestration overhead. Kimi is the critical lane. This is a retrospective bound, not evidence that future range-review trials will have the same duration.

## Recommended next stage: balanced range-review pilot

Running all three range prompts across all 11 configurations would require 33 trials and 33 Judges. A naive extrapolation from commit-review duration is about 10.6 trial-hours serially or a best-case 5.7 trial-hours across the three provider lanes, before Judge scheduling. Range review may be more expensive than this extrapolation.

The recommended first stage is a balanced 3-by-3 pilot:

| Prompt | Codex lane | DeepSeek lane | Kimi lane |
|---|---|---|---|
| `range-blind-v1` | Codex GPT-5.6 Sol `max` | Pi DeepSeek V4 Flash `max` | Kimi Normal K3 `max` |
| `range-symptom-v1` | Codex GPT-5.6 Sol `max` | Pi DeepSeek V4 Flash `max` | Kimi Normal K3 `max` |
| `range-stale-snapshot-v1` | Codex GPT-5.6 Sol `max` | Pi DeepSeek V4 Flash `max` | Kimi Normal K3 `max` |

This produces nine trials: one selected configuration per provider, crossed with all three information levels. Run the three providers for one prompt concurrently, while keeping each provider lane serial across prompts. Schedule Judges only when the OpenAI lane is idle. Using commit-review durations as a rough bound, the nine pilot trials would take about 110 minutes of trial wall time with ideal three-lane scheduling versus about 206 minutes serially; actual range-review time is unknown.

The pilot is a screening experiment, not a substitute for the 33-cell matrix. It can answer whether prompt information materially changes outcomes for three anchor subjects and whether the range harness behaves under controlled parallelism. It cannot estimate the overall 11-configuration pass rate. After the pilot, the human owner should decide whether to expand all remaining configurations, expand only prompts that separate outcomes, or stop because the expected information gain does not justify the cost.

Before the first formal parallel range batch, run one tiny cross-provider parallel conformance batch and verify unique artifacts, complete per-container network captures, correct authentication writeback, clean container removal, and no same-lane overlap. Keep the harness atomic; use external orchestration rather than adding a run-all scheduler.

## Report update protocol

1. Never delete or mutate raw run, conformance, image, or Judge artifacts.
2. Complete a comparable experimental batch at one frozen test revision before editing this report.
3. Add new results and explicitly state their case, prompt, revision, image, and Judge rubric.
4. Do not aggregate across control-repo commits unless the human owner explicitly accepts the comparison.
5. Separate confirmed observations from proposed next steps and unresolved decisions.
