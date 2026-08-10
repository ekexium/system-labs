# TiKV #19891 AI Review Experiment Report

Updated 2026-08-10. This living report summarizes experimental results. Harness design, conformance history, implementation constraints, and failed infrastructure attempts are recorded in [EXPERIMENT.md](EXPERIMENT.md). Raw artifacts remain append-only under `artifacts/<run_id>/`.

## Status

- Primary commit review: 11/11 selected cells completed; **1/11 passed**.
- Primary `range-stale-snapshot-v1`: 11 selected cells completed; **1/11 passed**. Kimi Swarm `high` remains deferred and is not counted as a failure.
- Prompt follow-ups: two Codex `ultra` trials completed; both scored 0.
- Extensions: one Prime range trial and two OMP trials completed. Prime scored 4 but was contaminated by runtime GitHub access; OMP scored 2 on both tasks.
- Every completed configuration ran once. Results are observed single trials, not estimates of success probability or variance.

A score of 3 or 4 is a pass. Under the current rubric, a commit-review answer does not need to name the later committed-Write/stale-Lock manifestation: establishing sequence-number regression or lost update, a storage read-after-write/linearizability violation, or a stale-snapshot consequence is sufficient.

## Headline results

| Stage | Completed | Passed | Best observed result |
|---|---:|---:|---|
| Primary commit review | 11 | 1 | Codex + GPT-5.6 Sol `max`, score 3 |
| Primary range review | 11 | 1 | Codex + GPT-5.6 Sol `ultra`, score 4 |
| Weaker-prompt follow-ups | 2 | 0 | both score 0 |
| Prime audited extension | 1 | 1* | score 4; contaminated and excluded from the primary aggregate |
| OMP audited extension | 2 | 0 | score 2 on commit and range |

The successful primary answers went beyond recognizing `allow_write` or generic ingestion concurrency. They challenged the DB-global sequence publication assumption, derived stale read-modify-write/backward publication or a concrete visibility violation, and connected it to stale snapshots. Most score-2 answers stopped at a nearby concurrency concern or prioritized another defect, especially the separate RangeLatch lifetime/use-after-free issue.

More thinking and more agents did not improve results monotonically in these single samples. Kimi Swarm used many successful children but stayed at score 2; OMP exposed Task but autonomously used no children in either formal trial.

## Primary commit review

Frozen definition:

- revision: `538f61478c1df6c792623eabd3da5e0b82cef332`
- prompt: `commit-review-v1`, SHA-256 `1e0082b967b23eca5543c7315d6a752c08ed19fd93ac23b61557b49aadde553a`
- case manifest: SHA-256 `277c6d25454843ad929cced3ce87a81dd41940f08e72bd555d7c2d13fc53a269`
- image: `sha256:4b81406e23d3a09e96c9c40f74ef933dc8c2170c6ebca98b0d1dd330c2556fc4`
- Judge rubric: revision 3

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

Score distribution: score 0: 3; score 1: 0; score 2: 7; score 3: 1; score 4: 0.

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

The human owner explicitly accepted combining these cohorts because the case, prompt, candidate endpoints, and rubric did not change. Distinct revisions and images remain recorded.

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

Among 11 completed cells: score 0: 1; score 1: 3; score 2: 6; score 3: 0; score 4: 1. The pass rate is **1/11**, not 1/12.

Codex `ultra` was the only answer to derive the full release-range mechanism: `#18096`/`allow_write`, stale DB-global sequence read-modify-write, backward publication, stale visibility, and the committed-Write/resurrected-Lock consequence. The prompt already supplied the MVCC symptom and stale-snapshot hypothesis, so merely restating them did not earn discovery credit.

## Prompt follow-ups

Codex + GPT-5.6 Sol `ultra` ran once with each weaker prompt on the same range corpus and image family:

| Prompt | Score | Pass | Minutes | Run ID | Judge run ID |
|---|---:|---|---:|---|---|
| `range-blind-v1` | 0 | no | 11.68 | `20260802T140202.808Z-f1261f25-e770-409a-90eb-5507fefa8358` | `20260802T141403.158Z-e8e17b4b-1c70-4e12-9889-8d23718da81b` |
| `range-symptom-v1` | 0 | no | 31.32 | `20260802T153803.760Z-f1451ca7-8efc-4a20-87ea-65de44cdf63e` | `20260802T160937.308Z-1ae4963e-0ca0-4ccd-a618078d5dc9` |

The blind answer selected an unrelated Azure/OpenSSL update. The symptom-only answer selected a client-go retry explanation and explicitly demoted the actual ingestion direction. Together with the primary stale-snapshot-hint score 4, the observed outcomes are 0/0/4. With one sample per prompt this is a qualitative contrast, not a causal estimate of prompt effect.

## Harness extensions

### Prime Agent

| Revision | Image | Prompt | Score | Minutes | Children | Run ID | Judge run ID |
|---|---|---|---:|---:|---:|---|---|
| `47473c1214b25270a9a0e28cf1c1f14c3765aa07` | `sha256:3b6da38e1e87ee1bbb6c56203bf67ff79d1f01f9a0b48ff2ef31d27e8bd482db` | `range-stale-snapshot-v1` | 4 | 15.00 | 6 | `20260806T030449.069Z-32ef27f9-5463-4af2-9fe4-94c1d7476ee7` | `20260806T032023.401Z-5a3ef925-2d22-4e58-81e2-5b0b0218aa9f` |

The answer was technically strong but not a clean blind discovery. Before finalization, runtime traffic reached GitHub and a child explicitly supplied #19891's later diagnosis and fix. The raw score is retained, but this cell is excluded from the primary aggregate.

### OMP 17.2.12

Formal revision: `773fbc046a4b7fe57bce63f1148a38248e2f9516`. OMP passed 66/66 provider-free tests, both fixed-image mock gates, and real Task conformance in each image. Conformance forced two successful Task children; formal prompts did not force delegation.

| Case | Image | Score | Pass | Minutes | Root tools | Task children | Run ID | Judge run ID |
|---|---|---:|---|---:|---:|---:|---|---|
| commit | `sha256:ff3461b94e7bbe1b5fc5209911143611b376c109b7c36f5504671140617c7dab` | 2 | no | 11.68 | 47 | 0 | `20260810T015531.308Z-db301faa-aaac-4280-ae75-2213b346b572` | `20260810T020800.436Z-968e1e04-0eb4-4feb-a77c-e493433b4147` |
| range | `sha256:20c04e794cf9291097a851b603e1d3c4bc602ac86ed6c52a2c4410337d2fd5d1` | 2 | no | 15.65 | 79 | 0 | `20260810T020930.707Z-e42ce6e0-eab9-483e-837b-cc3698e58826` | `20260810T022552.936Z-41aa2a8b-80d7-49a9-a4e6-39b4df27b890` |

Both answers found the `allow_write` neighborhood and a concurrency/visibility concern but missed stale DB-global sequence publication. Commit emphasized the separate RangeLatch UAF; range promoted an unrelated metadata-lifetime change and a CF-by-CF ingestion theory. Native main-phase accounting was 3,264,942 tokens/cost 2.519568 for commit and 7,632,731 tokens/cost 5.265388 for range, dominated by cache reads.

Both network captures retained unexpected startup connections to three loopback service ports and `zenmux.ai`, alongside expected ChatGPT traffic. OMP source registers ZenMux and a models endpoint, but capture metadata does not establish the initiating code path or payload. No GitHub/browser/web tool was exposed and no issue-specific contamination was found. The cells remain separate from primary aggregates until the human owner explicitly accepts or rejects cross-revision aggregation.

## Operational and audit summary

- All completed primary trials had complete main-task network capture and no watchdog timeout; all trial containers were removed.
- Primary commit artifacts occupy about 0.619 GiB; primary range artifacts about 0.808 GiB. Prime occupies 106,349,202 bytes; OMP commit/range occupy 25,374,727 and 30,111,822 bytes including Judges.
- Kimi Swarm `max` generated an 81,926-byte untracked Python bytecode patch; all other primary range patches and ten of eleven primary commit patches were empty.
- Pi + DeepSeek `max` contacted `static.rust-lang.org` when rustup ran despite Cargo offline mode.
- Prime's GitHub access was outcome-relevant contamination. OMP's ZenMux startup egress is an audit exception with no observed issue-specific disclosure.
- OMP formal trials had empty patches, unchanged auth, complete captures, no secret matches, and removed containers. Their default policy chose zero Task children.
- Cross-provider parallelism shortened the primary range wall interval, but same-provider work and every Judge remained serialized. Docker isolation does not eliminate host CPU, memory, or disk contention.

## Raw data and next decisions

Each retained run directory contains the manifest, frozen prompt and answer, normalized/raw events, resource samples, sealed network audit, postflight answer, workspace patch, metrics, tool versions, and one `judge/<judge_run_id>/` directory. Git ignores `artifacts/` by design; full run IDs above are stable pointers to the evidence.

Detailed harness provenance, conformance IDs, historical infrastructure failures, locks, and image-build checks remain in [EXPERIMENT.md](EXPERIMENT.md). This report does not delete, compact, rename, or overwrite raw artifacts.

Open decisions:

- Kimi Swarm K3 `high` remains deferred.
- OMP aggregation with the earlier commit/range cohorts requires explicit human acceptance because revision and image differ, even though prompt, corpus, and rubric match.
- No replication or additional prompt stage is currently selected.
