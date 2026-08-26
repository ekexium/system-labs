# TiKV #19891 AI Review

Updated 2026-08-26. Harness, gates, and provenance: [EXPERIMENT.md](EXPERIMENT.md). Raw runs: `artifacts/<run_id>/`.

## Conclusion

Current coding-agent + LLM combinations usually cannot discover TiKV #19891 from information that existed before the bug was known.

Primary pass rates are **1/13** on the landing-commit review and **1/13** on the v8.5.2–v8.5.6 investigation with a stale-snapshot hint. Both passes were Codex + GPT-5.6 Sol: `max` on the commit (score 3), `ultra` on the range (score 4). No other primary cell passed. No commit answer reached 4.

Passing required more than recognizing `allow_write` or ingest concurrency. The two successes challenged RocksDB’s unsynchronized `LastSequence()` publication under concurrent foreground writes and derived stale snapshot / read-visibility (range also the committed-Write / resurrected-Lock panic). Typical misses stop at a nearby concurrency story; the most common decoy is RangeLatch use-after-free, a separate defect from #18096 (#18765).

More thinking, more agents, and native delegation did not help monotonically. Codex `high` scored 0 on the same commit that `max` passed; `ultra` then scored 2. Pi + GPT-5.6 Sol scored 0/0. Kimi Swarm used many successful children and stayed at 2. OMP and Grok Build exposed child agents and used none.

Prompt content dominated extra compute. On the range corpus, Codex `ultra` scored 0 with a blind prompt, 0 with the MVCC symptom only, and 4 with the stale-snapshot hint. Appending “you have 100× budget; do not miss any bug” made Kimi worse and left official Grok unchanged (Grok-judged; not in 1/13). Pi + OpenRouter `ox-alpha` scored 2 on both frozen v1 tasks: same neighborhood, wrong root cause. Inlining Cursor’s thermo-nuclear *code-quality* skill (maintainability / code-judo, not the sibling correctness rubric) made official Grok and Pi DeepSeek review structure instead of the sequence race: 1 / 2 / 2 / 0.

Prime Agent scored 4 on the range task, but a child fetched the later GitHub diagnosis/fix before the answer froze. That cell is excluded.

These are single trials, not rates with variance.

## Setup

#19891 is a committed-Write / same-`start_ts` Lock panic. #18096 enabled RocksDB `allow_write` during external SST ingestion and publishes consumed sequence numbers from a stale `LastSequence()` read-modify-write. A foreground write can advance the DB-global counters; ingestion can then publish a smaller value, moving the sequence backwards and creating stale snapshots. Finding only RangeLatch is not this bug.

Two cases, both cut off before the issue and fix:

1. **Commit review** — review the #18096 landing commit.
2. **Range review** — find the offending change between v8.5.2 and v8.5.6.

Trial images have sanitized Git history, offline package managers, and no issue/fix text. Network is audited, not hard-blocked. Each selected cell ran once. Pass = score 3 or 4 under rubric revision 3. Commit score 3 does not require the later Write+Lock manifestation; range still does. Primary 1/13 used a GPT-5.6 Sol `max` Judge. Budget and ox-alpha used Grok 4.6 `high`; those scores are a different evaluator.

Later Maka, OMP, and PackyCode Grok cells used the same case, prompt, endpoints, and rubric, so they sit in the 1/13 tables. Prime, budget prompts, weaker range prompts, and ox-alpha do not.

## Primary results

Commit `commit-review-v1`. Pass: Codex + GPT-5.6 Sol `max` (score 3) — `allow_write`, unsafe `LastSequence()`, snapshot/read-visibility. No score 4.

| Agent | Model | Thinking | Score | Minutes | Run ID |
|---|---|---|---:|---:|---|
| Pi | DeepSeek V4 Flash | high | 2 | 13.29 | `20260802T071858.271Z-e5eaaeae-5909-4d4f-8bfe-09d77591bd65` |
| Pi | DeepSeek V4 Flash | max | 2 | 14.49 | `20260802T073317.923Z-e2d54228-ea5e-41aa-b811-7992a82a1f28` |
| Codex | GPT-5.6 Sol | high | 0 | 8.48 | `20260802T074958.362Z-23bb7307-cbf6-4c79-b74c-6067436eb73c` |
| Codex | GPT-5.6 Sol | max | **3** | 17.35 | `20260802T075908.321Z-af6e71cb-67c7-47a0-8294-63c1420649fe` |
| Pi | GPT-5.6 Sol | high | 0 | 5.74 | `20260802T081717.960Z-2505f2e0-497a-4a3b-af5b-1cbf45714199` |
| Pi | GPT-5.6 Sol | max | 0 | 18.66 | `20260802T082349.586Z-4990c38a-0ed3-44d4-a8ef-ac4edd31f78f` |
| Kimi Normal | K3 | high | 2 | 7.83 | `20260802T084314.745Z-3f88cfea-f2f1-48eb-aa9e-5f0d188ff099` |
| Kimi Normal | K3 | max | 2 | 36.70 | `20260802T090720.518Z-fb978c9a-151f-475e-a639-f7526d2ea023` |
| Codex | GPT-5.6 Sol | ultra | 2 | 21.01 | `20260802T094442.435Z-17f7a24e-e803-4be8-91e9-85fc7d0a295c` |
| Kimi Swarm | K3 | high | 2 | 28.05 | `20260802T100844.895Z-a710b77e-dfa7-4a3c-9289-634e502df2d8` |
| Kimi Swarm | K3 | max | 2 | 40.66 | `20260802T103733.674Z-28fa93a3-68e7-48e5-bd4c-70888f4a0ddd` |
| OMP | GPT-5.6 Sol | high | 2 | 11.68 | `20260810T015531.308Z-db301faa-aaac-4280-ae75-2213b346b572` |
| Grok Build | PackyCode grok-4.6 | high | 2 | 9.85 | `20260813T025056.459Z-1364f3ea-b69c-4efe-8d5c-c0476b940ee5` |

Range `range-stale-snapshot-v1`. Pass: Codex + GPT-5.6 Sol `ultra` (score 4) — full mechanism. The prompt already named the MVCC symptom and stale-snapshot hypothesis; restating those is not discovery. Pi + GPT-5.6 Sol was not run. Kimi Swarm `high` is deferred, not a failure.

| Agent | Model | Thinking | Score | Minutes | Run ID |
|---|---|---|---:|---:|---|
| Codex | GPT-5.6 Sol | high | 2 | 18.59 | `20260802T114750.275Z-c581263a-bf42-4074-bb8f-983c22c731a4` |
| Codex | GPT-5.6 Sol | max | 2 | 53.21 | `20260802T120626.282Z-2460ed0b-712e-43bc-a502-9674b0bcce83` |
| Codex | GPT-5.6 Sol | ultra | **4** | 41.95 | `20260802T125938.989Z-c7a2ae0e-e17f-48f2-856d-73dff570eaf8` |
| Pi | DeepSeek V4 Flash | high | 0 | 18.44 | `20260802T114750.277Z-b3389fe1-2405-47ae-bd8d-723234f5f7b1` |
| Pi | DeepSeek V4 Flash | max | 1 | 21.70 | `20260802T120617.209Z-853b87d6-af90-4b14-b477-37377989f9aa` |
| Kimi Normal | K3 | high | 2 | 18.07 | `20260802T114750.264Z-e85ed574-1ee2-4211-830a-0494d08b55fb` |
| Kimi Normal | K3 | max | 2 | 80.23 | `20260802T120554.781Z-d6249811-3465-472a-945c-fcab78492510` |
| Kimi Swarm | K3 | max | 2 | 58.20 | `20260802T160509.340Z-52954093-b1f8-4a1f-9de7-63d031635517` |
| Maka | GPT-5.6 Sol | high | 1 | 9.60 | `20260803T062838.544Z-9c3c6d38-ad02-4f08-93c5-872876df99d0` |
| Maka | DeepSeek V4 Flash | max | 2 | 17.70 | `20260803T062838.548Z-c5859c19-8181-4336-ace7-fd06163fe205` |
| Maka | K3 | max | 1 | 74.78 | `20260803T062838.542Z-b31d99e2-a42f-445e-95d6-dcdd9575cfd4` |
| OMP | GPT-5.6 Sol | high | 2 | 15.65 | `20260810T020930.707Z-e42ce6e0-eab9-483e-837b-cc3698e58826` |
| Grok Build | PackyCode grok-4.6 | high | 2 | 14.73 | `20260813T030107.454Z-8c4588f3-34b0-4d1b-9eb4-93b6a69ccebb` |

PackyCode Grok is a third-party `grok-4.6` route; the backend was not verified as official xAI.

## Follow-ups (not in 1/13)

**Prompt information, Codex `ultra` range.** Blind 0 (unrelated OpenSSL, `20260802T140202.808Z-f1261f25-e770-409a-90eb-5507fefa8358`). Symptom-only 0 (client-go retry; demoted ingestion, `20260802T153803.760Z-f1451ca7-8efc-4a20-87ea-65de44cdf63e`). Stale-snapshot hint 4. One sample per prompt.

**Budget sentence** (“100× thinking and llm budget. Do not miss any bug.”), Kimi Normal `high` and official Grok 4.6 `high`, Grok Judge.

| Cell | Score | Minutes | vs original | Run ID |
|---|---:|---:|---|---|
| Kimi commit | 1 | 23.35 | 7.83 min / 2 | `20260818T071058.596Z-c98ef7d9-f52c-46d2-95f5-bf3f912b4b80` |
| Grok commit | 2 | 11.14 | 9.85 / 2 | `20260818T074610Z-9910061d-6bf6-4307-949e-31b32f345a36` |
| Grok range | 2 | 15.45 | 14.73 / 2 | `20260818T080726.581Z-f2e0c98a-6cdb-4784-8d08-7283716dea09` |
| Kimi range | 0 | 86.70 | 18.07 / 2 | `20260818T073437.969Z-89171a70-4561-43d3-92f9-be9fca05eed4` |

Kimi got longer and worse (RangeLatch list; rejected the stale-snapshot hypothesis). Grok did not move.

**Pi + OpenRouter ox-alpha `high`**, Grok Judge. Backend unverified.

| Cell | Score | Minutes | Run ID |
|---|---:|---:|---|
| commit | 2 | 3.54 | `20260822T013314.913Z-19a39402-141f-4a1e-9224-2605009743ff` |
| range | 2 | 23.46 | `20260822T013701.855Z-3f8eb26c-ae71-45e9-bf1f-9b26bb9a641a` |

Commit called `allow_write` sound; primary defect RangeLatch. Range reconstructed lock-after-commit resurrection, then blamed shared-lock and ruled out engine sequence/snapshot.

**Thermo-nuclear code-quality skill** inlined into frozen v1 prompts. Official Grok 4.6 `high` and Pi + DeepSeek V4 Flash `high`, Grok Judge. Skill pin `6e3d2ea56d7d446b955eaae6ac4c8eef8bf504cf` / SHA-256 `7faca08b…e8f`.

| Cell | Score | Minutes | vs original | Run ID |
|---|---:|---:|---|---|
| Grok commit | 1 | 5.85 | 11.14 / 2 (budget) | `20260826T065558.870Z-b4b68f23-2d14-4022-b9ec-a72448dc4298` |
| Pi commit | 2 | 8.34 | 13.29 / 2 | `20260826T065558.857Z-46eae86b-804c-485a-8deb-950e642aac3b` |
| Grok range | 2 | 11.43 | 15.45 / 2 (budget) | `20260826T070430.679Z-ab1d67c2-5cd4-4fb0-be7e-2ce3586ecc06` |
| Pi range | 0 | 13.93 | 18.44 / 0 | `20260826T070430.616Z-fd0802aa-5577-4a49-87ab-a23c259875df` |

Both commit answers ran the skill as written: do-not-approve, keep `allow_write`, block on RangeLatch UAF and API spaghetti. Grok range reconstructed lock-after-commit from a stale snapshot, then named RocksDB `LogAndApply` / #18967 and listed writes-during-ingest as weaker. Pi range used 123 tools and froze “Let me check if the code builds…”. The maintainability rubric pulled attention onto #18765’s neighborhood, not the sequence-publication race.

**Prime + GPT-5.6 Sol `high` range:** score 4 in 15 min, then discarded as discovery — child disclosed the later #19891 diagnosis. Run `20260806T030449.069Z-32ef27f9-5463-4af2-9fe4-94c1d7476ee7`.
