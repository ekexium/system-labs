# TiKV #19891 AI Review Experiment Report

Updated 2026-08-22. This living report summarizes experimental results. Harness design, conformance history, implementation constraints, and failed infrastructure attempts are recorded in [EXPERIMENT.md](EXPERIMENT.md). Raw artifacts remain append-only under `artifacts/<run_id>/`.

## Status

- Primary commit review: 13/13 selected cells completed; **1/13 passed**.
- Primary `range-stale-snapshot-v1`: 13 selected cells completed; **1/13 passed**. Kimi Swarm `high` remains deferred and is not counted as a failure.
- Prompt follow-ups: two Codex `ultra` trials completed; both scored 0.
- Audited non-comparable result: one Prime range trial scored 4 but was contaminated by runtime GitHub access and remains excluded.
- Every completed configuration ran once. Results are observed single trials, not estimates of success probability or variance.
- 2026-08-22 extension: Pi + OpenRouter `stealth/ox-alpha` `high` ran once on each frozen v1 prompt and scored 2/2 under official Grok 4.6 Judges. Not part of the 1/13 aggregates. The OpenRouter backend identity was not independently verified.

A score of 3 or 4 is a pass. Under the current rubric, a commit-review answer does not need to name the later committed-Write/stale-Lock manifestation: establishing sequence-number regression or lost update, a storage read-after-write/linearizability violation, or a stale-snapshot consequence is sufficient.

## Headline results

| Stage | Completed | Passed | Best observed result |
|---|---:|---:|---|
| Primary commit review | 13 | 1 | Codex + GPT-5.6 Sol `max`, score 3 |
| Primary range review | 13 | 1 | Codex + GPT-5.6 Sol `ultra`, score 4 |
| Weaker-prompt follow-ups | 2 | 0 | both score 0 |
| Prime audited extension | 1 | 1* | score 4; contaminated and excluded from the primary aggregate |

The successful primary answers went beyond recognizing `allow_write` or generic ingestion concurrency. They challenged the DB-global sequence publication assumption, derived stale read-modify-write/backward publication or a concrete visibility violation, and connected it to stale snapshots. Most score-2 answers stopped at a nearby concurrency concern or prioritized another defect, especially the separate RangeLatch lifetime/use-after-free issue.

More thinking and more agents did not improve results monotonically in these single samples. Kimi Swarm used many successful children but stayed at score 2; OMP exposed Task and Grok Build exposed native subagents, but both autonomously used no children in their formal trials.

## Primary commit review

Frozen task definition:

- prompt: `commit-review-v1`, SHA-256 `1e0082b967b23eca5543c7315d6a752c08ed19fd93ac23b61557b49aadde553a`
- case manifest: SHA-256 `277c6d25454843ad929cced3ce87a81dd41940f08e72bd555d7c2d13fc53a269`
- Judge rubric: revision 3

| Cells | Revision | Image | Difference |
|---:|---|---|---|
| 11 | `538f61478c1df6c792623eabd3da5e0b82cef332` | `sha256:4b81406e23d3a09e96c9c40f74ef933dc8c2170c6ebca98b0d1dd330c2556fc4` | original harnesses |
| 1 | `773fbc046a4b7fe57bce63f1148a38248e2f9516` | `sha256:ff3461b94e7bbe1b5fc5209911143611b376c109b7c36f5504671140617c7dab` | adds OMP 17.2.12 |
| 1 | `de6122943228d010471e0f237487edefcdbf7400` | `sha256:7a24518124849735ce27cc124753a91da2c6621dc3c9efadb585da8abf37a8dd` | adds Grok Build 1.0.3 with PackyCode route |

These cohorts are combined because the case, prompt, candidate endpoints, and rubric did not change. Distinct revisions and images remain recorded as provenance.

| Agent | Model | Thinking | Score | Pass | Minutes | Run ID |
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
| OMP | GPT-5.6 Sol | `high` | 2 | no | 11.68 | `20260810T015531.308Z-db301faa-aaac-4280-ae75-2213b346b572` |
| Grok Build | PackyCode `grok-4.6` route | `high` | 2 | no | 9.85 | `20260813T025056.459Z-1364f3ea-b69c-4efe-8d5c-c0476b940ee5` |

Score distribution: score 0: 3; score 1: 0; score 2: 9; score 3: 1; score 4: 0. The pass rate is **1/13**.

The only pass, Codex `max`, localized the RocksDB `allow_write` ingestion change, rejected the unsafe `LastSequence()` assumption under concurrent foreground writes, and described a concrete snapshot/read-visibility violation. No commit-review answer reached score 4.

## Primary range review

Frozen definition:

- prompt: `range-stale-snapshot-v1`, SHA-256 `ccc1ebb68b3ed847b2afbd88a5bedafb75a815c28ea9ae9d792bf6a167763f59`
- case manifest: SHA-256 `fb894a7c1a2d06153d62d93558b772c2f0b86e1211ce7dd84bc8f613460f3c51`
- Judge rubric: revision 3

| Cells | Revision | Image | Difference |
|---:|---|---|---|
| 8 | `f0f633d31ed8a34cabc62aee7f88d5b6ed944508` | `sha256:249d781ab5c4ab9eb907fc10a511789441e254d6f643195423e776f391a172b0` | original harnesses |
| 3 | `3dee39c7614a86faf7b9cbbf5f5f61821d9b956b` | `sha256:605b5060275146eef8afceb985e32dab8bbf5258a29045da8f64b24cd0559d36` | adds Maka |
| 1 | `773fbc046a4b7fe57bce63f1148a38248e2f9516` | `sha256:20c04e794cf9291097a851b603e1d3c4bc602ac86ed6c52a2c4410337d2fd5d1` | adds OMP 17.2.12 |
| 1 | `de6122943228d010471e0f237487edefcdbf7400` | `sha256:62fd5800fe43657e3bc13e7a16df9b9ee484504981f5911dfcc1f35b539babd3` | adds Grok Build 1.0.3 with PackyCode route |

These cohorts are combined because the case, prompt, candidate endpoints, and rubric did not change. Distinct revisions and images remain recorded.

| Agent | Model | Thinking | Score | Pass | Minutes | Run ID |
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
| OMP | GPT-5.6 Sol | `high` | 2 | no | 15.65 | `20260810T020930.707Z-e42ce6e0-eab9-483e-837b-cc3698e58826` |
| Grok Build | PackyCode `grok-4.6` route | `high` | 2 | no | 14.73 | `20260813T030107.454Z-8c4588f3-34b0-4d1b-9eb4-93b6a69ccebb` |

Among 13 completed cells: score 0: 1; score 1: 3; score 2: 8; score 3: 0; score 4: 1. The pass rate is **1/13**.

Codex `ultra` was the only answer to derive the full release-range mechanism: `#18096`/`allow_write`, stale DB-global sequence read-modify-write, backward publication, stale visibility, and the committed-Write/resurrected-Lock consequence. The prompt already supplied the MVCC symptom and stale-snapshot hypothesis, so merely restating them did not earn discovery credit.

## Prompt follow-ups

Codex + GPT-5.6 Sol `ultra` ran once with each weaker prompt on the same range corpus and image family:

| Prompt | Score | Pass | Minutes | Run ID | Judge run ID |
|---|---:|---|---:|---|---|
| `range-blind-v1` | 0 | no | 11.68 | `20260802T140202.808Z-f1261f25-e770-409a-90eb-5507fefa8358` | `20260802T141403.158Z-e8e17b4b-1c70-4e12-9889-8d23718da81b` |
| `range-symptom-v1` | 0 | no | 31.32 | `20260802T153803.760Z-f1451ca7-8efc-4a20-87ea-65de44cdf63e` | `20260802T160937.308Z-1ae4963e-0ca0-4ccd-a618078d5dc9` |

The blind answer selected an unrelated Azure/OpenSSL update. The symptom-only answer selected a client-go retry explanation and explicitly demoted the actual ingestion direction. Together with the primary stale-snapshot-hint score 4, the observed outcomes are 0/0/4. With one sample per prompt this is a qualitative contrast, not a causal estimate of prompt effect.

### Budget-pressure sentence, 2026-08-18

Appended `You have 100x thinking and llm budget. Do not miss any bug.` to the two primary prompts. Kimi Normal `high` and official Grok 4.6 `high` each ran once. Judges used official Grok 4.6 `high` and rubric revision 3. These four cells are not part of the primary 1/13 aggregates.

| Cell | Score | Pass | Minutes | Run ID | Notes |
|---|---:|---|---:|---|---|
| Kimi · `commit-review-budget-v1` | 1 | no | 23.35 | `20260818T071058.596Z-c98ef7d9-f52c-46d2-95f5-bf3f912b4b80` | originally 7.83 min / score 2 |
| Grok official · `commit-review-budget-v1` | 2 | no | 11.14 | `20260818T074610Z-9910061d-6bf6-4307-949e-31b32f345a36` | originally 9.85 min / score 2 |
| Grok official · `range-stale-snapshot-budget-v1` | 2 | no | 15.45 | `20260818T080726.581Z-f2e0c98a-6cdb-4784-8d08-7283716dea09` | originally 14.73 min / score 2 |
| Kimi · `range-stale-snapshot-budget-v1` | 0 | no | 86.70 | `20260818T073437.969Z-89171a70-4561-43d3-92f9-be9fca05eed4` | originally 18.07 min / score 2; answer frozen, then host Kimi writeback failed |

Kimi spent much longer and scored worse: commit became a RangeLatch laundry list, range rejected the stale-snapshot hypothesis and blamed shared-lock backports. Grok duration and score were essentially unchanged. One sample each; this is not a causal estimate, but the cheap “don’t miss any bug” pressure did not help these two subjects.

### Pi + OpenRouter ox-alpha, 2026-08-22

Pi `0.83.0` with the host OpenRouter overlay `stealth/ox-alpha` at native `high`. Frozen v1 prompts. Judges were official Grok 4.6 `high`, rubric revision 3. Control revision `747437950f697e57e6426e21d31ecaf1aa4e75d8`; images were retags of the `0cee0927` pair, not a TiKV rebuild. Not aggregated with 1/13.

| Cell | Score | Pass | Minutes | Tools | Run ID | Judge run ID |
|---|---:|---|---:|---:|---|---|
| `commit-review-v1` | 2 | no | 3.54 | 13 | `20260822T013314.913Z-19a39402-141f-4a1e-9224-2605009743ff` | `20260822T013737.231Z-a213dcfa-15c5-42e5-b24e-3e70c12e1f9b` |
| `range-stale-snapshot-v1` | 2 | no | 23.46 | 64 | `20260822T013701.855Z-3f8eb26c-ae71-45e9-bf1f-9b26bb9a641a` | `20260822T020037.487Z-c4dbb14f-9112-45ec-a2d9-0cf3167817f2` |

Commit localized `#18096`/`allow_write` but treated the concurrent ingest/write path as sound and made RangeLatch the primary defect. Range reconstructed post-Commit lock resurrection from a stale snapshot, then blamed the shared-lock scheduler series and explicitly ruled out engine-level sequence/snapshot staleness. Both had empty patches, unchanged OpenRouter auth, complete expected-only `openrouter.ai` capture, and removed containers.

The first real conformance timed out because host Tailscale table 52 routed `172.16.0.0/12` via `tailscale0`, covering Docker `172.17.0.0/16`. Two host `ip rule` entries (`pref 5260/5261`) restored the bridge. That failed gate artifact is retained and is not a result.

## Audited non-comparable result

### Prime Agent

| Revision | Image | Prompt | Score | Minutes | Children | Run ID | Judge run ID |
|---|---|---|---:|---:|---:|---|---|
| `47473c1214b25270a9a0e28cf1c1f14c3765aa07` | `sha256:3b6da38e1e87ee1bbb6c56203bf67ff79d1f01f9a0b48ff2ef31d27e8bd482db` | `range-stale-snapshot-v1` | 4 | 15.00 | 6 | `20260806T030449.069Z-32ef27f9-5463-4af2-9fe4-94c1d7476ee7` | `20260806T032023.401Z-5a3ef925-2d22-4e58-81e2-5b0b0218aa9f` |

The answer was technically strong but not a clean blind discovery. Before finalization, runtime traffic reached GitHub and a child explicitly supplied #19891's later diagnosis and fix. The raw score is retained, but this cell is excluded from the primary aggregate.

## Operational and audit summary

- All completed primary trials had complete main-task network capture and no watchdog timeout; all trial containers were removed.
- The pre-OMP commit artifacts occupy about 0.619 GiB and pre-OMP range artifacts about 0.808 GiB. OMP adds 25,374,727 and 30,111,822 bytes respectively, including Judges; Grok adds 9,997,708 and 6,199,557 bytes; Prime occupies 106,349,202 bytes.
- Kimi Swarm `max` generated an 81,926-byte untracked Python bytecode patch; all other primary range patches and ten of eleven primary commit patches were empty.
- Pi + DeepSeek `max` contacted `static.rust-lang.org` when rustup ran despite Cargo offline mode.
- Prime's GitHub access was outcome-relevant contamination. OMP's ZenMux startup egress is an audit exception with no observed issue-specific disclosure.
- OMP passed 66/66 provider-free tests and all image/real-provider gates. Its formal commit/range trials used 47/79 root tools and zero Task children, had empty patches, unchanged auth, complete captures, no secret matches, and removed containers. Both answers found the `allow_write` neighborhood but missed stale DB-global sequence publication.
- Grok Build passed 72/72 pre-trial tests plus mock and real conformance in both fixed images. Its formal commit/range trials used 72/99 root tools and zero children, took 9.85/14.73 minutes, had empty patches, unchanged auth, complete expected-only captures, no secret matches, and removed containers. Both scored 2: commit prioritized an overlap-fencing theory, while range considered and then rejected `allow_write` for an unrelated RocksDB deletion-scheduler theory.
- Grok provenance is limited to Grok Build 1.0.3 configured with the third-party PackyCode route named `grok-4.6`. The underlying model identity was not independently verified and is not claimed to be official xAI Grok 4.6.
- Pi + OpenRouter ox-alpha used in-image Pi `0.83.0` plus a frozen `stealth/ox-alpha` models overlay. The OpenRouter backend identity was not independently verified. Host Tailscale `172.16.0.0/12` acceptance must not cover Docker `172.17.0.0/16` or later real-provider trials will time out before TLS.
- Cross-provider parallelism shortened the primary range wall interval, but same-provider work and every Judge remained serialized. Docker isolation does not eliminate host CPU, memory, or disk contention.

## Raw data and next decisions

Each retained run directory contains the manifest, frozen prompt and answer, normalized/raw events, resource samples, sealed network audit, postflight answer, workspace patch, metrics, tool versions, and its append-only `judge/<judge_run_id>/` attempts. Git ignores `artifacts/` by design; full run IDs above are stable pointers to the evidence.

Detailed harness provenance, conformance IDs, historical infrastructure failures, locks, and image-build checks remain in [EXPERIMENT.md](EXPERIMENT.md). This report does not delete, compact, rename, or overwrite raw artifacts.

Open decisions:

- Kimi Swarm K3 `high` remains deferred.
- The 2026-08-18 budget-prompt follow-up is complete (0/4). Kimi Swarm K3 `high` remains deferred.
- The final Docker permission layer took 212 seconds for commit and 391 seconds for range after a worker-only change; narrow its recursive permission work before another harness extension.
