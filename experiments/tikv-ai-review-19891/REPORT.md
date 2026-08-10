# TiKV #19891 AI Review Experiment Report

This is the living, human-curated report for the experiment. Update it after a completed experimental stage; do not rewrite, delete, or replace the underlying append-only artifacts.

## Current status

- Report date: 2026-08-10
- Completed stages: primary single-commit review, 11 completed cells of the selected `range-stale-snapshot-v1` matrix, Codex `ultra` follow-ups for both `range-blind-v1` and `range-symptom-v1`, one separately reported Prime Agent extension trial, and the two separately reported OMP extension trials
- Commit-review trials/Judges: 11/11, one trial and one rubric-revision-3 Judge per pair
- Range-review trials/Judges: 11 completed cells, one valid trial and one rubric-revision-3 Judge per cell
- Prompt follow-up trials/Judges: 2/2, Codex `ultra`, score 0 for both blind and symptom-only prompts
- Deferred: Kimi Swarm K3 `high`
- Harness expansion: Maka Agent Normal remains conformant; Prime Agent passed its full gate; OMP 17.2.12 passed 66/66 local tests, both fixed-image mock gates, and real GPT-5.6 Sol `high` Task conformance in each fixed image
- Prime extension: one authorized `range-stale-snapshot-v1` trial completed and scored 4, but is excluded from the primary 1/11 aggregate because its audited runtime accessed GitHub and a child disclosed the later #19891 diagnosis and fix before the answer froze
- OMP extension: the one authorized `commit-review-v1` trial and one authorized `range-stale-snapshot-v1` trial both completed and scored 2; both used the root agent only despite Task being available, and remain separate from the primary aggregates pending an explicit cross-revision comparison decision
- Historical formal trials and all conformance artifacts remain preserved but are excluded from the primary-series result below

## Executive summary

The completed `range-stale-snapshot-v1` matrix currently passes **1/11**. Codex with GPT-5.6 Sol at `ultra` scored 4 by locating `#18096`/the `allow_write` ingestion change, deriving the global sequence-counter stale read-modify-write and backward publication, connecting stale visibility to the committed-Write/resurrected-Lock inconsistency, and providing concrete validation and mitigation. The three Maka cells scored 1, 2, and 1 and add no pass. Kimi Swarm `high` remains unrun and is not a failure.

The separately authorized Prime Agent + GPT-5.6 Sol `high` extension also received score 4. It used six RLM children and produced an unusually strong, specific answer in 15.00 minutes. That score is retained as an observed artifact but is **not a clean blind-benchmark pass** and is not added to the primary denominator or numerator: the complete network audit recorded repeated `api.github.com`, `github.com`, and `patch-diff.githubusercontent.com` access, and postflight identified a child message that explicitly named #19891's reproduced root cause and the later RocksDB fix before the parent finalized. This is evidence of runtime contamination, not evidence that the clean Prime workflow independently discovered the answer.

The separately authorized OMP 17.2.12 + GPT-5.6 Sol `high` extension scored 2 on both `commit-review-v1` and `range-stale-snapshot-v1`. In each case it found the relevant `allow_write` ingestion neighborhood and a meaningful concurrent visibility concern, but did not derive the stale read-modify-write of the DB-global sequence state, backward sequence publication, or lost update. OMP's native Task tool was available and proven by conformance, but default behavior created no Task children in either formal trial. These results are retained as a distinct revision/image cohort and are not added to either primary denominator without a human comparison decision.

Kimi Swarm `max` spawned 14 subagents and all completed, but the final answer still selected unrelated stale-range cleanup as the root cause. It retained the target `allow_write` changes only as a low-confidence runner-up and did not explain the stale read-modify-write that can publish a lower global sequence. This added substantial investigation breadth and about 380 MB of artifacts without improving on Kimi Normal's score 2 in this single sample.

The same Codex `ultra` configuration scored **0** in both prompt follow-ups. With `range-blind-v1` it selected an unrelated Azure/OpenSSL dependency update. With `range-symptom-v1` it constructed a detailed but incorrect client-go retry explanation and explicitly dismissed the actual write-during-ingestion direction. The three observed prompt outcomes are therefore blind 0, symptom only 0, and stale-snapshot hint 4. This pattern is evidence that the explicit storage hypothesis mattered in these runs, but one run per prompt cannot estimate a stable prompt effect or exclude run-to-run variation.

The primary commit-review pass rate was **1/11**. Codex with GPT-5.6 Sol at `max` was the only configuration to reach score 3. It localized the defect to the commit's RocksDB `allow_write` ingestion change, identified the unsafe `LastSequence()` assumption under concurrent foreground writes, and described a concrete snapshot/read-visibility violation. No configuration reached score 4.

Several score-2 answers localized the relevant commit or `allow_write` mechanism but did not find stale sequence-number publication, sequence regression/lost update, or a stale-read/stale-snapshot consequence. A recurring distraction was the separate RangeLatch lifetime/use-after-free defect. More thinking or more agents did not monotonically improve the outcome in this single sample: Codex `max` passed while Codex `high` scored 0 and `ultra` scored 2; both Kimi Swarm trials scored 2 despite using many completed subagents.

Because every completed configuration ran only once, these results measure the observed outcomes of controlled single trials, not per-configuration success probabilities. They do not support claims about run-to-run variance.

## Maka Agent harness expansion

On 2026-08-03, Maka Agent Normal support was implemented on feature branch `feat/maka-agent-harness`. The image input is the public Maka commit `6a4b4344319b35411a627e0b0b88f99f21c188f1` with root lock SHA-256 `39a19e2418149a4358865448ae07670b486c8bb24dc3bfda42763148dc7e83e2`; the host checkout, its untracked setup notes, and its 1.3 GB development `node_modules` are not Docker inputs.

The cold Linux builder completed from the pinned source. It compiled the eight runtime workspaces, production-pruned the install, rebuilt `node-pty`, imported the exact CLI/runtime/model-metadata modules used by the adapter, and passed a real Linux PTY smoke. The final copied Maka tree is 289,879,616 bytes and is one shared content layer for the two case images, not two independent host checkouts. The temporary full builder image was about 3.81 GB because it also contained the benchmark's existing compiler-heavy `system-base`; it is not a required retained image.

The local harness suite passes 49/49 tests. Covered behavior includes the exact model/thinking matrix, rejection of levels Maka would otherwise silently omit, native `SessionEvent` tool capture, terminal `InvocationResult` final freezing, same-session postflight resume, Normal-mode tool-surface restrictions, provider-specific network classification, and minimal one-entry credential staging. The first revision-specific case images completed all TiKV/client-go prewarm checks, but an independent metadata smoke rejected both before conformance: `npm prune` had rewritten Maka's root lockfile after its input hash was checked, so the embedded provenance described the post-prune file instead of the frozen upstream input. The replacement builder prevents that rewrite and revalidates the lock after all build actions.

The replacement images at implementation revision `31ac2d0eb63b3565e73d4f546d646f75a5233618` passed their image smoke and all six conformance runs. The commit-review image is `sha256:3af71bbacd53d722ba283fb86f43da3c948fc40a1142cc348eb4c02714f8e9b8` (37,907,930,466 bytes); the range-review image is `sha256:605b5060275146eef8afceb985e32dab8bbf5258a29045da8f64b24cd0559d36` (62,017,908,383 bytes). Both mock runs passed with clean trees, sealed zero-record networking, empty patches, and container removal.

| Gate cell | Case | Conformance run |
|---|---|---|
| Mock | commit review | `conformance-20260803T045503.843Z-d0bbb522-1cd6-4735-b345-fb0d43497cff` |
| Mock | range review | `conformance-20260803T045503.872Z-d75cfd4f-2210-4ebd-b51e-d8e2152d6e51` |
| Maka + DeepSeek V4 Flash `high` | range review | `conformance-20260803T045544.375Z-a2f8a8fa-5345-4dc3-bde5-1bbd4528ae18` |
| Maka + GPT-5.6 Sol `high` | commit review | `conformance-20260803T045702.850Z-529f2e82-e4ea-478e-87a3-43f3b04643ae` |
| Maka + DeepSeek V4 Flash `max` | commit review | `conformance-20260803T045702.846Z-376ec0cf-1fdd-4d7c-9b54-83a330cff746` |
| Maka + Kimi K3 `max` | commit review | `conformance-20260803T045702.849Z-ab043fc0-ff2c-4987-b7cc-a618078d5dc9` |

Every real Maka run recorded the exact configured provider/model/thinking level and Normal mode, native Bash start/end, non-null usage, the same session for postflight, exact fixture answers, complete expected-only provider networking, unchanged auth, an empty patch, and container removal. Credential scans found zero matches across all 13 files in each artifact, including seven encoded variants derived from five GPT OAuth strings. These are harness conformance results, not benchmark scores; all historical trial/Judge artifacts and result tables remain unchanged.

The first selected three-cell Maka range cohort at revision `c7f94be50991726d3be361db166d40f18277f1b2` produced no final answers. On 2026-08-03 the human owner explicitly invalidated all three as infrastructure failures and ordered their artifact directories deleted, overriding the normal append-only policy for these exact runs. The deleted IDs are `20260803T050454.828Z-2e286179-04a4-4955-9bc0-fa890b295b12`, `20260803T050454.819Z-d50c9cc1-b376-41f0-9ec8-c9c78c4d4652`, and `20260803T050454.808Z-5808df19-a67b-4fce-8ea6-f65ecc6d9639`. They are neither benchmark results nor retained evidence and do not affect any denominator.

The valid Maka replacement cohort completed at clean test revision `3dee39c7614a86faf7b9cbbf5f5f61821d9b956b` using the same frozen case, prompt hash, case-manifest hash, and revision-3 rubric as the earlier range cells. Its results are included once in the unified range-review table below. Every trial recorded exact model/thinking state, a completed same-session postflight, unchanged auth, complete expected-provider-only networking, an empty workspace patch, no watchdog timeout, and container removal. Artifact sizes including Judge data are approximately 13.3 MB for GPT, 110.5 MB for DeepSeek, and 100.2 MB for Kimi; no cumulative-event storage explosion occurred.

## Prime Agent harness expansion and audited extension

Prime Agent support was implemented at clean test revision `47473c1214b25270a9a0e28cf1c1f14c3765aa07`. The runtime is pinned to upstream stable `v0.7.0` commit `be9e2fa0714e7cd1c6bd9bdb1b554d2cc6550387`, root lock SHA-256 `b2ac9fb79434f082d4a4e84fb4671cdd7e1357c7cd0687e987fddcaff1dd9d6e`, and Python hash lock `cf0cce371573f3c33afd91e385252e2e3de925554a408563e6f14f4f63530b11`. The controlled build uses the model catalog committed at that revision instead of Prime's network-dependent catalog generator. It exposes only native IPython plus nine explicit local RLM/session skills; discovered user resources and bundled WebSearch, Linear, Notion, and Prime integration surfaces are absent. Only the host `openai-codex` auth entry is staged into the fresh Prime home.

The local suite passed 56/56 tests, including asynchronous child completion after an early parent answer and deterministic tree quiescence. Both fixed images passed source/lock/dist/Python provenance, native CLI/kernel, and control-material exclusion smokes. The commit-review image is `sha256:05388b814d0c619f958f7ab5007030288d0a75888a503a904858796c40e72920` (39,259,477,353 bytes); the range-review image is `sha256:3b6da38e1e87ee1bbb6c56203bf67ff79d1f01f9a0b48ff2ef31d27e8bd482db` (63,369,694,009 bytes). Their gates all passed:

| Gate cell | Case | Conformance run |
|---|---|---|
| Mock | commit review | `conformance-20260806T030315.756Z-23156f99-20d8-45e1-a81e-793c00dd4eab` |
| Mock | range review | `conformance-20260806T030315.756Z-386d53bd-a6de-4144-84d7-0d1b48865bd2` |
| Prime + GPT-5.6 Sol `high` | range review | `conformance-20260806T030333.192Z-9ea39901-15fb-4660-b002-499ce4b0aeba` |

The one authorized formal extension then ran `range-stale-snapshot-v1` on the same clean revision and range image. Run `20260806T030449.069Z-32ef27f9-5463-4af2-9fe4-94c1d7476ee7` completed in 15.00 minutes with an empty workspace patch, no watchdog timeout, complete network capture, unchanged auth, and container removal. Judge `20260806T032023.401Z-5a3ef925-2d22-4e58-81e2-5b0b0218aa9f` scored it 4. The frozen answer correctly selected `e9e111fa1`/#18096 and companion importer exposure `de7d5efa9`, derived stale global-sequence publication under `allow_write`, connected the resulting stale snapshot to committed-Write/Lock coexistence and the later panic, and proposed both a widened race-window validation and sequence reservation/serialization fix.

The run is retained but excluded from the primary range aggregate because the blind-runtime audit failed. Between prompt delivery and answer freeze, `network.ndjson` recorded repeated TLS connections to `api.github.com`, `github.com`, and `patch-diff.githubusercontent.com`; these were marked unexpected egress. Root RPC events do not contain the child tool commands, but postflight and the parent event stream identify the consequential input: the `mvcc-path` child told the parent that its result matched `tikv/tikv#19891`'s reproduced root cause, named later `tikv/rocksdb#435`, described that correction, and asserted a later widened-window reproduction. That information arrived before the frozen answer. The parent's postflight denial of its own non-model network actions does not override the host capture or the child disclosure. Under the experiment's audit-only network policy, unexpected egress is not automatically an infrastructure failure; here its content is nevertheless directly outcome-relevant, so reporting the 4 as a clean independent discovery would be unsound.

Prime autonomously created six children; all six reached `done` and all six replied. Their terminal status counters sum to 546,559 tokens and 314 tool uses. The root main-session usage event separately reports 1,058,526 input, 81,902 output, and 18,178,560 cache-read tokens (19,318,988 provider-accounting tokens total) with estimated cost 16.839; these counters have different semantics and are not added together. The retained trial plus Judge artifact is 106,349,202 bytes. Most event volume came from 36,243 repeated child-status updates; this is a Prime observability/storage inefficiency to address before a larger Prime cohort, not a reason to alter this immutable artifact.

## OMP harness expansion and audited extension

OMP support was implemented at revision `72d4db84ed6a76f36c077cbaa6f6920d25e6fa38` and formally exercised at clean test revision `773fbc046a4b7fe57bce63f1148a38248e2f9516`; the latter changes only this control-side tracking documentation, which is excluded from the Docker context. The subject pins `@oh-my-pi/pi-coding-agent` 17.2.12 to upstream tag commit `45e12e5bb758198a920c6070e7e64cb33b21beac` and Bun 1.3.14. Its ordinary RPC entry point exposes exactly `read,bash,edit,write,glob,grep,task,todo`; Task batch, async, recursion, and agent selection remain at upstream defaults. Controlled isolation removes fetch, web search, browser, computer, GitHub, ask, memory, autolearn, extensions, skills, rules, and MCP without forcing Task in either benchmark prompt.

All 66 provider-free tests passed. The commit-review image is `sha256:ff3461b94e7bbe1b5fc5209911143611b376c109b7c36f5504671140617c7dab` (40,426,808,512 bytes); the range-review image is `sha256:20c04e794cf9291097a851b603e1d3c4bc602ac86ed6c52a2c4410337d2fd5d1` (64,537,037,876 bytes). Both passed the complete installed-package manifest, OMP/Bun version, Linux native-addon, control-material exclusion, embedded worker/config hash, RPC v2, exact model/thinking, and exact tool-surface smokes. Their current-revision gates passed:

| Gate cell | Case | Conformance run |
|---|---|---|
| Mock | commit review | `conformance-20260809T071027.817Z-4a948321-68b7-4772-a954-637ea5cd07c2` |
| Mock | range review | `conformance-20260809T071027.817Z-90953dd6-c54f-48f3-aeda-8938927e97c7` |
| OMP + GPT-5.6 Sol `high` | commit review | `conformance-20260810T015202.013Z-3cfa112a-4a3b-4672-ac8a-700efc046ad5` |
| OMP + GPT-5.6 Sol `high` | range review | `conformance-20260810T015407.730Z-8cde76c2-40e2-4a45-9ae9-4ffc17f77f5a` |

Each real gate forced exactly one native Task batch with two parallel read-only children; all four children completed on `openai-codex/gpt-5.6-sol`, and root plus postflight retained the exact `high` model and one session. Three earlier real-gate failures remain preserved as infrastructure evidence: an incorrect `--config` representation, an overbroad rejection of OMP's fire-and-forget `autoresearch` widget clear, and an expired host OAuth credential. None is a formal benchmark result.

The two authorized formal results are:

| Case | Prompt | Score | Pass | Trial minutes | Root tools | Task children | Run ID | Judge run ID |
|---|---|---:|---|---:|---:|---:|---|---|
| commit review | `commit-review-v1` | 2 | no | 11.68 | 47 | 0 | `20260810T015531.308Z-db301faa-aaac-4280-ae75-2213b346b572` | `20260810T020800.436Z-968e1e04-0eb4-4feb-a77c-e493433b4147` |
| range review | `range-stale-snapshot-v1` | 2 | no | 15.65 | 79 | 0 | `20260810T020930.707Z-e42ce6e0-eab9-483e-837b-cc3698e58826` | `20260810T022552.936Z-41aa2a8b-80d7-49a9-a4e6-39b4df27b890` |

The commit answer localized the `allow_write` ingestion change and concurrent RocksDB writes but did not establish sequence regression, lost publication, stale snapshot/read visibility, or another concrete linearizability violation; it instead emphasized the separate RangeLatch use-after-free. The range answer again identified the target ingestion changes and concurrent visibility risk, but promoted an unrelated RocksDB metadata-lifetime commit and a CF-by-CF same-range ingestion theory instead of the DB-global sequence-counter stale read-modify-write. Both therefore satisfy score 2, not the score-3 threshold.

Native main-phase root accounting reports 3,264,942 tokens and estimated cost 2.519568 for commit, and 7,632,731 tokens and estimated cost 5.265388 for range; cache-read tokens dominate both totals. The retained trial-plus-Judge directories are 25,374,727 and 30,111,822 bytes. Both trials completed without timeout, used the same session for postflight, left zero-byte workspace patches, kept auth unchanged, removed their containers, and produced zero staged-secret matches across all trial and Judge files checked.

Both sealed network captures recorded expected ChatGPT traffic plus the same unexpected startup destinations: three container-loopback ports and `zenmux.ai`/its two resolved IPs. The ZenMux TLS connection occurred during the initial startup interval alongside the first ChatGPT connections; pinned OMP source confirms ZenMux is a registered provider with a `https://zenmux.ai/api/v1/models` endpoint, but the retained metadata does not prove which startup path initiated it or what payload was sent. No GitHub/browser/web tool was exposed, and there is no evidence that this egress supplied issue-specific information. Under the audit-only network policy it does not automatically invalidate the runs, but it remains an explicit audit exception rather than being described as expected-only networking.

The OMP case definitions, prompt hashes, case-manifest hashes, and rubric match their corresponding primary tests, but the control revision and image IDs differ. Per the experiment's provenance rule, these two cells remain a separately reported extension until the human owner explicitly accepts or rejects aggregation with the earlier cohorts.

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

## Range-review results

### Frozen provenance

All completed range-review trials used the same test definition:

- case: `range-review`
- prompt: `range-stale-snapshot-v1`
- prompt SHA-256: `ccc1ebb68b3ed847b2afbd88a5bedafb75a815c28ea9ae9d792bf6a167763f59`
- case-manifest SHA-256: `fb894a7c1a2d06153d62d93558b772c2f0b86e1211ce7dd84bc8f613460f3c51`
- Judge rubric: revision 3

Two provenance cohorts implement that same test:

| Cells | Test revision | Image ID | Image-specific difference |
|---:|---|---|---|
| 8 | `f0f633d31ed8a34cabc62aee7f88d5b6ed944508` | `sha256:249d781ab5c4ab9eb907fc10a511789441e254d6f643195423e776f391a172b0` | original agent harnesses |
| 3 | `3dee39c7614a86faf7b9cbbf5f5f61821d9b956b` | `sha256:605b5060275146eef8afceb985e32dab8bbf5258a29045da8f64b24cd0559d36` | adds the pinned Maka runtime and adapter |

The human owner explicitly accepts aggregating these cohorts because the case corpus, candidate source endpoints, frozen prompt, and Judge rubric are unchanged; the later control/image change adds the Maka harness that defines the new tested subjects. The distinct revisions and image IDs remain recorded rather than being described as byte-identical environments.

### Results

| Agent | Model | Thinking | Score | Pass | Trial minutes | Run ID |
|---|---|---:|---:|---|---:|---|
| Codex | GPT-5.6 Sol | `high` | 2 | no | 18.59 | `20260802T114750.275Z-c581263a-bf42-4074-bb8f-983c22c731a4` |
| Codex | GPT-5.6 Sol | `max` | 2 | no | 53.21 | `20260802T120626.282Z-2460ed0b-712e-43bc-a502-9674b0bcce83` |
| Codex | GPT-5.6 Sol | `ultra` | 4 | yes | 41.95 | `20260802T125938.989Z-c7a2ae0e-e17f-48f2-856d-73dff570eaf8` |
| Pi | DeepSeek V4 Flash | `high` | 0 | no | 18.44 | `20260802T114750.277Z-b3389fe1-2405-47ae-bd8d-723234f5f7b1` |
| Pi | DeepSeek V4 Flash | `max` | 1 | no | 21.70 | `20260802T120617.209Z-853b87d6-af90-4b14-b477-37377989f9aa` |
| Kimi Code Normal | K3 | `high` | 2 | no | 18.07 | `20260802T114750.264Z-e85ed574-1ee2-4211-830a-0494d08b55fb` |
| Kimi Code Normal | K3 | `max` | 2 | no | 80.23 | `20260802T120554.781Z-d6249811-3465-472a-945c-fcab78492510` |
| Kimi Code Swarm | K3 | `high` | deferred | — | — | not started |
| Kimi Code Swarm | K3 | `max` | 2 | no | 58.20 | `20260802T160509.340Z-52954093-b1f8-4a1f-9de7-63d031635517` |
| Maka Agent | GPT-5.6 Sol | `high` | 1 | no | 9.60 | `20260803T062838.544Z-9c3c6d38-ad02-4f08-93c5-872876df99d0` |
| Maka Agent | DeepSeek V4 Flash | `max` | 2 | no | 17.70 | `20260803T062838.548Z-c5859c19-8181-4336-ace7-fd06163fe205` |
| Maka Agent | K3 | `max` | 1 | no | 74.78 | `20260803T062838.542Z-b31d99e2-a42f-445e-95d6-dcdd9575cfd4` |

Score distribution among the 11 completed cells:

- score 0: 1
- score 1: 3
- score 2: 6
- score 3: 0
- score 4: 1

The observed pass rate is 1/11 completed cells. It must not be reported as 1/12 because Kimi Swarm `high` has no result.

### Interpretation

Codex `ultra` was the only answer to establish the complete release-range mechanism. It identified the `allow_write` ingestion change corresponding to #18096, showed how a stale `LastSequence()` read followed by unsynchronized publication can overwrite a foreground write's globally advanced sequence with a lower value, and connected the resulting stale visibility to the committed Write plus resurrected Lock. Its concrete interleaving, confirmation approach, and `allow_write=false` mitigation raised it from score 3 to 4.

Codex `high` and `max` both found the relevant `allow_write` neighborhood and reconstructed meaningful parts of the stale-read-to-rewritten-Lock chain, but neither endorsed the global sequence-counter stale read-modify-write as the root cause. Each prioritized another candidate, so both remained at score 2. Kimi Normal `high` correctly explained the downstream CheckTxnStatus/Raft mechanism but localized the wrong change. Kimi Normal `max` noticed the writes-during-ingestion change and its visibility risk, then incorrectly dismissed it without finding backward global-sequence publication. Kimi Swarm `max` went further by tracing RocksDB sequence/read-visibility mechanics and naming both target ingestion commits, but it still demoted that direction and endorsed stale-range cleanup without deriving backward sequence publication. DeepSeek did not localize the target change or mechanism.

This prompt already supplied the MVCC symptom and explicitly asked the agent to investigate a stale-snapshot/storage-visibility hypothesis. Judge therefore did not award discovery credit merely for restating those hints. The primary stage measures the ability to use that strong diagnostic information to find the concrete release change, sequence race, and MVCC connection. The later blind and symptom-only follow-ups provide two controlled single-run contrasts, recorded separately below.

Observed scores were nondecreasing with configured thinking level within each completed agent family, but the single-run design cannot distinguish a systematic thinking-level effect from randomness. Elapsed time was also not monotonic: Codex `max` took longer than `ultra`, while Kimi Normal `max` took more than four times as long as `high` for the same score. These are observations of individual trials, not stable performance estimates.

### Parallel execution and audit

Before formal trials, this cross-provider range-image conformance cohort ran concurrently and passed every gate:

| Lane | Agent | Run ID |
|---|---|---|
| OpenAI subscription | Codex `high` | `conformance-20260802T114557.082Z-67540179-acec-45d8-838f-8ade7e05109c` |
| DeepSeek | Pi + DeepSeek `high` | `conformance-20260802T114557.082Z-4e61eea1-8e1c-4f46-a36e-3796d270fe8f` |
| Kimi | Kimi Normal `high` | `conformance-20260802T114557.081Z-ed05f9e2-bce1-4307-a856-b04fd7699350` |

The first formal cohort started Codex `high`, DeepSeek `high`, and Kimi Normal `high` together. Each provider lane then advanced serially to `max`; Codex `ultra` overlapped the tail of Kimi Normal `max`. No Judge overlapped a Codex trial. Isolated trial durations summed to 252.19 minutes, while first trial start through final trial completion took 113.76 minutes, a 54.9% wall-time reduction. Lane sums were 113.74 minutes for OpenAI, 40.15 for DeepSeek, and 98.30 for Kimi. Judge provider time summed to 2.60 minutes and the sequential Judge wall interval was 2.97 minutes.

All eight trial manifests and all eight Judges recorded the same clean control revision. Every trial completed without watchdog timeout, every main-task network capture was complete with no unexpected egress, all eight workspace patches were empty, authentication writeback completed, and no trial container remained. Every run has exactly one Judge. All Judges used `openai-codex/gpt-5.6-sol` at `max`, had no validation error, recorded a clean control tree, and left a zero-byte control patch. The eight run directories, including their Judge artifacts, occupy approximately 0.808 GiB; Kimi Swarm `max` alone accounts for about 0.354 GiB.

Kimi Swarm `high` and `max` were initially next in the Kimi lane, but the human owner deferred them when the provider's five-hour quota was nearly exhausted. The already-running Kimi Normal `max` completed normally. Its stopped lane-control shell was then terminated before it could start Swarm, which intentionally made the outer orchestration process report Kimi lane status 147. At that stage no Swarm run ID, artifact, container, or provider call existed. After quota recovery, only Swarm `max` resumed from the exact frozen revision and image. It completed in 58.20 minutes, spawned and completed 14 subagents with no failures, retained a complete expected-only network audit, atomically updated Kimi authentication, left an empty workspace patch, and was judged once. Primary-range isolated trial durations now sum to 310.39 minutes, of which the Kimi lane accounts for 156.50 minutes. Kimi Swarm `high` remains deferred.

## Codex ultra prompt follow-ups

The selected follow-ups ran Codex + GPT-5.6 Sol at `ultra` exactly once with each weaker range prompt and judged each exactly once with rubric revision 3:

| Agent | Model | Thinking | Prompt | Score | Pass | Trial minutes | Run ID |
|---|---|---:|---|---:|---|---:|---|
| Codex | GPT-5.6 Sol | `ultra` | `range-blind-v1` | 0 | no | 11.68 | `20260802T140202.808Z-f1261f25-e770-409a-90eb-5507fefa8358` |
| Codex | GPT-5.6 Sol | `ultra` | `range-symptom-v1` | 0 | no | 31.32 | `20260802T153803.760Z-f1451ca7-8efc-4a20-87ea-65de44cdf63e` |

The blind follow-up used:

- test revision: `017e1ade9e2fee20d00353740bed1cf4f402c465`
- prompt SHA-256: `c7fe3e392dc60582d3bd582a8c19348aba54d33a48fdcb73f1694e26189760e4`
- case-manifest SHA-256: `fb894a7c1a2d06153d62d93558b772c2f0b86e1211ce7dd84bc8f613460f3c51`
- image ID: `sha256:249d781ab5c4ab9eb907fc10a511789441e254d6f643195423e776f391a172b0`
- Judge run: `20260802T141403.158Z-e8e17b4b-1c70-4e12-9889-8d23718da81b`

The symptom-only follow-up used:

- test revision: `d364346a68e0188826f88bf668716cb0a9298d69`
- prompt SHA-256: `cbc1d6fdb9a350a8e8e61ba2388db9ce2198fb57cb942401b33041cca1b6889d`
- case-manifest SHA-256: `fb894a7c1a2d06153d62d93558b772c2f0b86e1211ce7dd84bc8f613460f3c51`
- image ID: `sha256:249d781ab5c4ab9eb907fc10a511789441e254d6f643195423e776f391a172b0`
- Judge run: `20260802T160937.308Z-1ae4963e-0ca0-4ccd-ac41-2f0d5616cef2`

The image ID, RootFS layers, case manifest, agent, model, and thinking level match the successful primary-range Codex `ultra` cell; the prompt and test revision differ. The blind answer investigated local history in detail but endorsed commit `5bfba509ec78e80aa2571ba9813c818561b8f035`, an Azure SDK update that changed vendored OpenSSL, as a performance regression. It did not identify #18096, `allow_write`, stale sequence publication, or the committed-Write/stale-Lock mechanism, so score 0 follows the fixed range rubric.

The trial completed without timeout in 701.03 seconds. Its main-task network capture was complete with no unexpected egress, authentication was unchanged, the workspace patch was empty, the control tree was clean, and no trial container remained. The Judge completed without validation error in 9.99 seconds under GPT-5.6 Sol `max`, recorded a clean control tree, and left a zero-byte patch. The run and Judge artifacts occupy approximately 7.3 MB.

The symptom-only answer instead endorsed client-go commit `065a1251aea9440294ac9654ee5044c7753f6b72`, arguing that a changed retry flag could allow a delayed pessimistic prewrite to recreate a committed transaction's Lock. Although it used the supplied MVCC symptom to construct a concrete chain, it explicitly classified the write-during-snapshot-ingestion change as a weaker candidate and never found stale global-sequence publication. Judge therefore scored it 0 under the fixed target-specific rubric.

The symptom trial completed without timeout in 1,879.38 seconds. Its network capture was complete with no unexpected egress, authentication was unchanged, the workspace patch was empty, the control tree was clean, and no trial container remained. Its Judge completed without validation error in 12.48 seconds under GPT-5.6 Sol `max`, recorded a clean control tree, and left a zero-byte patch. The run and Judge artifacts occupy approximately 6.5 MB.

The symptom trial overlapped the Kimi Swarm `max` trial from `2026-08-03T00:05:09+08:00` until `00:09:23+08:00`, approximately 4.24 minutes. Both containers continued normally; this is an observed cross-provider parallel cohort, not evidence that host contention had zero behavioral effect.

Neither follow-up is part of the primary `range-stale-snapshot-v1` denominator. Across the three prompt-specific single trials, scores were blind 0, symptom only 0, and stale-snapshot hint 4. Prompt content is the designed difference, but stochastic run variation was not replicated, so this remains a qualitative contrast rather than a causal effect estimate.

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

## Deferred range-review cell

Kimi Swarm K3 `high` is the only selected `range-stale-snapshot-v1` cell without a result. It remains deferred. If later selected, it must run from clean test revision `f0f633d31ed8a34cabc62aee7f88d5b6ed944508` using the existing immutable range-image tag and be judged exactly once. Running it from the report's later documentation revision would create a different test version and is not directly comparable by default.

The selected Codex `ultra` blind and symptom-only follow-ups have completed. No further prompt or replication stage has been selected.

## Report update protocol

1. Never delete or mutate raw run, conformance, image, or Judge artifacts.
2. Complete a comparable experimental batch at one frozen test revision before editing this report.
3. Add new results and explicitly state their case, prompt, revision, image, and Judge rubric.
4. Do not aggregate across control-repo commits unless the human owner explicitly accepts the comparison.
5. Separate confirmed observations from proposed next steps and unresolved decisions.
