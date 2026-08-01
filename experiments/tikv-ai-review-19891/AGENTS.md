# Repository Instructions

This repository defines a controlled AI-review benchmark for TiKV issue #19891.

## Before working

1. Read `EXPERIMENT.md` completely.
2. Treat its **Confirmed** sections as current decisions and its **Open questions** as unresolved.
3. Harness implementation is authorized. Do not begin benchmark trials until the relevant image and adapter conformance checks pass.
4. Update `EXPERIMENT.md` whenever a design decision or implementation-discovered constraint changes.

## Version and provenance rules

- The authoritative test version is the full Git commit SHA of the containing `system-labs` repository.
- Scope dirty checks, patches, staging, and experiment operations to `experiments/tikv-ai-review-19891/`. Never touch or include unrelated monorepo changes.
- Never hide a dirty experiment subtree. Record its dirty flag, full patch, and patch SHA-256 in run artifacts.
- Record the exact local Docker image ID and RootFS layer digests, plus any published registry digest, agent/SDK versions, model ID, thinking level, prompt hash, and case hash for every run.
- Do not overwrite frozen prompts, case definitions, answer keys, run artifacts, or Judge outputs. Add a new version/revision instead.
- Do not aggregate results across control-repo commits unless a human explicitly accepts that comparison.
- Preserve Git history/tags when moving this project; otherwise retain a Git bundle.

## Isolation rules

- Never copy `EXPERIMENT.md`, this `AGENTS.md`, the hidden answer key, issue #19891 content, postmortem material, later commits, or fix information into a trial image or workspace.
- The Docker build context must exclude control-only and answer-key material with `.dockerignore` and explicit COPY lists.
- Trial Git repositories must be object-level sanitized. Checking out an old commit in a modern clone is insufficient.
- Remove future refs, remote refs, PR refs, reflogs, stashes, notes, and unreachable objects.
- Trial containers must not receive the Docker socket, control repository, host home directory, unrelated credentials, or prior agent sessions.
- Each trial starts in a new container and the container is deleted after artifacts are captured.
- Runtime public-network access is audit-only, not hard-blocked. Capture only timestamp, destination IP/port, DNS names, and observable TLS SNI from prompt delivery through the first final-answer event, then seal `network.ndjson`.
- Do not retain full packet captures or payloads. Record `network_capture_complete=false` if capture fails or is incomplete.
- Mark non-provider destinations during the main-task interval as unexpected egress; do not automatically discard the run.
- Stop main-task network capture once the first final answer is frozen. Postflight networking, if any, does not retroactively invalidate that answer.
- Configure package managers offline by default and disable web search, URL fetching, MCP, and equivalent external tools.

## Harness scope

- This is a fixed TiKV #19891 experiment. Do not build a generic benchmark/case/answer-key plugin framework; keep the two cases, prompts, endpoints, and Judge answer explicit.
- Implement the controller and adapters in TypeScript/Node.js with exact locked dependencies.
- Keep `bench run` atomic: one invocation runs exactly one trial.
- Keep `bench judge` atomic: one invocation judges exactly one completed trial.
- Do not add a plan engine, repeated-run scheduler, run-all command, or aggregation framework unless the user changes the decision in `EXPERIMENT.md`.
- Do not add runtime flexibility for arbitrary source commits. The Dockerfile has two fixed case targets.
- Use the agents' general entry points; do not use Codex's specialized review command.
- Preserve native agent system prompts and behavior except for explicitly documented isolation/tool restrictions.
- Unsupported thinking levels must fail; never fall back or silently map to another level.

## Docker and artifacts

- Keep the Dockerfile, build scripts, dependency locks, and image metadata in Git.
- Build two fixed final images: `commit-review` and `range-review`, sharing common layers.
- Keep revision-specific local image tags immutable. Registry publication is optional; if an image is published, record its immutable registry digest.
- Never bake authentication credentials into an image.
- Put every generated run and Judge artifact under Git-ignored `artifacts/<run_id>/`. The harness must never modify Git-tracked files or maintain a Git-tracked run index.
- Commit benchmark definitions, source, configuration, and documentation only. Any later curated report is a deliberate human-authored change outside harness execution.
- Every run gets a unique `run_id`; artifacts are append-only.

## Documentation and paths

- Use relative repository paths in control files so the project can move to another Git repository.
- Trial paths must be neutral (`/workspace/...`) and must not expose the control-project directory name.
- Keep `AGENTS.md` concise; put detailed rationale, prompts, decisions, and open questions in `EXPERIMENT.md`.
