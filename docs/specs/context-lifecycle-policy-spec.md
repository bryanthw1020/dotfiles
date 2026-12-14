# Context Lifecycle Policy

## Purpose

This spec defines how Delegator budgets, measures, and hands off the context window used by every agent in the Delegator hierarchy. Long `FEATURE` and `HIGH_RISK` tasks accumulate tool output, failed checks, and stale reads until a single subagent context overflows or degrades. The policy gives every role a measurable pressure score, a deterministic reuse-vs-refresh decision, a lossless handoff format, hard in-subagent sizing caps, per-role reuse limits, optional harness hooks, and an evaluation plan. The executable definitions remain the source of truth in `home/.config/kilo/agent/*.md`; this document explains the shared policy those files cite.

## Context Pressure Score

Each subagent tracks a Context Pressure Score (PS) from the five counters it reports on its `CONTEXT:` line. Counters (`turns`, `reads`, `cmds`, `diff`, `fails`) are cumulative across the entire `task_id` lifetime: on every warm resume, subagents add prior turns' totals before computing `ps` and `band`, resetting counters to `0` ONLY on a fresh spawn. Delegator also tracks `reuse` and cumulative `turns` independently in Run State `CTX:` so a counter-resetting subagent cannot bypass `roleMaxReuse` or `roleTurnCap`.

```text
PS = round(100 * (turns + 2*reads + cmds + 3*diff + 5*fails) / roleCap)
```

Terms:

- `turns`: assistant tool-call steps completed in the current subagent context (Kilo counts every assistant tool-calling step as a turn).
- `reads`: `read`, `grep`, `glob`, `semantic_search`, and `list` calls (file or directory reads).
- `cmds`: `bash`, MCP, and Playwright command calls.
- `diff`: `ceil(diff_lines / 300)` across the `git diff`/`git show`/patch reads in the context, where `diff_lines` is the total changed lines inspected.
- `fails`: failed commands or retries (non-zero exit, failed test/typecheck/lint run, failed live Playwright check, or a same-symptom retry).
- `roleCap`: the role cap from the reuse matrix; it normalizes PS across roles with different working-set sizes.

Bands are derived mechanically from `ps` unless `tokens != na`:

| Band | PS | Required behavior |
| --- | --- | --- |
| `GREEN` | `< 50` | Normal work. Warm reuse is allowed while the role budget remains. |
| `AMBER` | `50-74` | Batch remaining reads/commands, narrow every read, finish the current slice, and prefer handoff before the next slice. |
| `RED` | `>= 75` | Hard-stop checkpoint: no new discovery, complete or revert the current unit, then hand off. |

Token override. When exact context usage is available through `tokens` telemetry or the `CONTEXT:` `tokens` field, derive `band` from an effective context budget instead of PS. Let `amber_at = min(180000, 45% of the model window)` and `red_at = min(250000, 65% of the model window)`:

- `GREEN`: `tokens < amber_at`.
- `AMBER`: `amber_at <= tokens < red_at`.
- `RED`: `tokens >= red_at`.

For a 1M-token window this is `GREEN < 180k`, `AMBER 180k <= tokens < 250k`, `RED >= 250k`; smaller windows scale to their effective fractions. If `tokens` is unavailable, report `tokens=na` and band by PS.

`band` MUST follow `ps` (or `tokens` when present) mechanically; never report a band that disagrees with the counters. If a subagent's self-reported `band` disagrees with its `turns|reads|cmds|diff|fails` or `tokens`, Delegator recomputes `ps` and `band` from those counters and uses the recomputed values.

## Reuse-vs-refresh decision

Delegator decides between a warm reuse (`task_id` continuation) and a fresh spawn for every dispatch. Evaluate these criteria:

(a) **PS/token band.** `GREEN` and `AMBER` may reuse within the role budget. `RED` forces a fresh spawn after the checkpoint handoff.

(b) **Task type and slice boundary.** Warm reuse is intended for sequential slices of one cohesive change, a fix re-check on the same commit, or a `COMMIT_ONLY` turn. A new vertical slice with a new contract starts fresh.

(c) **Failure and re-check counts.** Hard refresh on `>= 2` same-symptom failures (the 2-attempt diagnostic pivot is exhausted), `>= 3` cumulative `fails` in the context, or a `BLOCKED` caused by stale reads after external edits.

(d) **Semantic distance.** Compute shared-path overlap as `|touched paths intersect prior paths| / |touched paths|`, where paths are the files the next dispatch will read or modify and prior paths are the files already loaded:

- `LOW`: `>= 50%` shared paths and an unchanged contract. Warm reuse is preferred.
- `MEDIUM`: `1-49%` shared paths and an unchanged contract. Warm reuse only inside the same slice and remaining role budget; otherwise fresh.
- `HIGH`: `0%` shared paths, or any contract/schema/interface change. Mandatory refresh.

(e) **Time and turn thresholds.** A context is stale after `20` minutes of wall-clock age or `10` minutes idle across external repository edits. Each role also enforces `roleMaxReuse` warm turns and `roleTurnCap` total turns.

Deterministic precedence, first match wins:

1. Any hard-refresh trigger: `RED` band, `>= 2` same-symptom failures, `>= 3` cumulative fails, stale-read `BLOCKED`, `HIGH` semantic distance, or a contract change. Fresh spawn with `HANDOFF:`.
2. Any budget or age breach: reuse count `>= roleMaxReuse`, turns `>= roleTurnCap`, age `>= 20m`, or idle `>= 10m` across external edits. Fresh spawn with `HANDOFF:`.
3. `AMBER` band or `MEDIUM` distance: warm reuse only inside the current slice; otherwise fresh spawn with `HANDOFF:`.
4. `GREEN` band and `LOW` distance with remaining budget: warm reuse with `DELTA:` (or `RECHECK:` for `reviewer`).

## Lossless state handoff

A fresh spawn must receive a compact `HANDOFF:` of at most 200 words projected from the Delegator Run State. It must carry:

- `GOAL` and `TIER`.
- `ISOLATION` (path, branch, and whether to reuse or create).
- Completed `BRANCH`/`COMMIT` SHAs and the exact `path:line` locations that changed.
- `CONTRACTS` and `INVARIANTS` the new spawn must preserve.
- `DECISIONS` already made, with their authority.
- `OPEN` items and the next concrete target.
- `FALSIFIED_PREMISE:` when a fresh spawn is triggered by `>= 2` same-symptom failures, recording the shared assumption disproved so the new context does not repeat it.
- `.tool-output/kilo/` artifact handles (path, sha256, and at most a 3-line excerpt).
- `COMMANDS` already discovered for test, coverage, typecheck, and lint.

Warm reuses do not repeat the handoff; fresh `reviewer` fix re-checks use `RECHECK:`. They receive only:

- `DELTA:` what changed since the previous turn (commit, paths, `path:line`), so an `implementor` or `test-*` does not re-read files.
- `RECHECK:` the prior `BLOCKING` items and fix commit range passed on a **fresh `reviewer` spawn** (`roleMaxReuse 0`), avoiding Gemini's ~5-minute implicit cache-TTL cold-resume penalty while still auditing only the fix and obvious regressions.

## Hard in-subagent context sizing and capping

Every subagent enforces these caps without waiting for Delegator:

- **Targeted reads:** use line-ranged `read` (`offset`/`limit`) for large files and read only the target function, type, caller, and test.
- **Search cap:** stop at 50 matching hits per search; narrow the query instead of paging through more.
- **Output redirection:** send large command or Playwright output to an unstaged `.tool-output/kilo/<task>-<timestamp>.log`, report its path and sha256, and never stage or commit it. Read back only the relevant lines with `offset`/`limit`.
- **Discovery cap:** at most 2 discovery turns per slice; batch independent calls into one parallel turn and stop when the evidence answers the question.
- **AMBER batching:** batch remaining reads, test files, and commands into single invocations, and avoid new exploratory reads.
- **RED hard-stop checkpoint:** stop discovery, then either commit verified progress or revert unverified edits, set `STATUS: DONE_WITH_CONCERNS`, add the `CONTEXT:` line to the report, and emit a `HANDOFF:` summary so Delegator can spawn a fresh context.

Each report profile ends with one `CONTEXT:` line:

```text
CONTEXT: turns=<n> | reads=<n> | cmds=<n> | diff=<n> | fails=<n> | ps=<0-100+> | band=<GREEN|AMBER|RED> | tokens=<n|na>
```

## Role-by-role reuse matrix

`roleCap` is the PS divisor, `roleMaxReuse` is the number of warm reuse turns allowed before a mandatory fresh spawn, and `roleTurnCap` is the soft context-rotation / graceful `RED` wrap-up threshold while tools remain active. Hard `steps:` in Kilo agent frontmatter (and `agent.explore.steps` in `kilo.jsonc`) acts as a separate runaway circuit-breaker (`implementor: 225`, `test-*: 130`, `explore: 60`; read-only and `merger` roles match `roleTurnCap`: `architect: 40`, `reviewer: 60`, `researcher: 55`, `qa-verifier: 180`, `merger: 25`).

| Role | `roleCap` | `roleMaxReuse` | `roleTurnCap` |
| --- | --- | --- | --- |
| `explore` | 100 | 0 | 40 |
| `researcher` | 140 | 1 | 55 |
| `architect` | 180 | 0 | 40 |
| `test-js-ts` | 200 | 2 + 1 warm `COMMIT_ONLY` unless `RED` | 90 |
| `test-laravel` | 200 | 2 + 1 warm `COMMIT_ONLY` unless `RED` | 90 |
| `test-react-nextjs` | 200 | 2 + 1 warm `COMMIT_ONLY` unless `RED` | 90 |
| `test-vue-nuxt` | 200 | 2 + 1 warm `COMMIT_ONLY` unless `RED` | 90 |
| `implementor` | 220 | 1 | 100 |
| `reviewer` | 220 | 0 (fresh `RECHECK:` on fix commit range) | 60 |
| `qa-verifier` | 360 | 1 same-mode / 0 cross-mode (`REPRO` to `CERTIFY` always fresh) | 180 |
| `merger` | 80 | 0 | 25 |

`explore`, `architect`, `reviewer`, and `merger` are stateless by design (`roleMaxReuse` `0`): `explore`, `architect`, and `merger` always run fresh single-shot tasks (`explore` returns `INVESTIGATE`/`REVIEW`, `architect` designs once from pre-digested facts, `merger` performs one local `MERGE` run), while `reviewer` spawns fresh even on `RECHECK:` so Gemini models do not replay cold uncached context after ~5-minute cache TTL expiry.

## Empirical Calibration

These caps and thresholds were calibrated against the historical Kilo SQLite baseline plus the live OTLP 10-task paired Arm A/B benchmark.

**Historical baseline.** The `kilo.db` baseline holds `1,077` sessions (`994` child, `83` parent) on 1M-window models. Per role, `turns` p50/p90/max and peak `input+cache_read` p50/p90/max:

- `implementor`: 43/137/759 turns (220k/351k/977k tokens).
- `test-vue-nuxt`: 47/88/245 turns.
- `test-laravel`: 51/161/690 turns (207k/328k/548k tokens).
- `qa-verifier`: 118/300/501 turns (126k/239k/412k tokens).
- `reviewer`: 59/129/196 turns (218k/324k/385k tokens).
- `researcher`: 24/50/261 turns (212k/281k/603k tokens).
- `architect`: 29/55/75 turns (130k/201k/203k tokens).
- `explore`: 19/41/96 turns (65k/110k/215k tokens).

Compaction events (`auto=1`, `overflow=1`) numbered `2` (`implementor` at 254k, `researcher` at 308k); `finish=length` stops landed at 302k-506k. The earlier `roleTurnCap` set (18/15/12/10/6) was exceeded by 82-100% of historical single-slice sessions because Kilo counts every assistant tool-calling step as a turn, so the caps were raised well above the observed p90 while staying below session maxima.

**Live OTLP 10-task paired benchmark (primary controlled record).** The fail-closed runner executed all 10 tasks in `tasks.json` under both arms at commit `3ac650e`, model `deepseek/deepseek-flash` (window `1,048,576`), per-task timeout `300s`, using the `otel/opentelemetry-collector-contrib:0.121.0` collector. All `20/20` runs exited 0 and all `20/20` `verify_test` files passed. OTLP attribution used `resource_attributes` for `20/20` runs (`63,575` traces / `1,074` logs for Arm A; `61,126` traces / `1,011` logs for Arm B), and teardown left zero containers, `kilo run` processes, or temp directories.

Arm A (baseline `main` prompts, policy off) versus Arm B (`feat/context-lifecycle-policy` prompts, policy on): turns p50 `8` vs `8` and max `21` vs `19`; tool calls `127` vs `115`; peak `cache.read` p50/max `24,128`/`26,240` vs `23,936`/`28,672`; peak `input+cache` p50/max `24,559`/`27,084` vs `25,070`/`28,904`; total cost `$0.070075` vs `$0.073889`; compactions and `finish=length` stops `0` vs `0` in both arms. Per role, Arm A/B sessions were `delegator` 10/10 (`29`/`24` turns, `20`/`16` tool calls), `explore` 2/1 (`11`/`5` turns, `21`/`10` tool calls), `implementor` 10/10 (`57`/`59` turns, `72`/`71` tool calls), and `reviewer` 2/2 (`7`/`8` turns, `14`/`18` tool calls).

Arm B's `13` recomputed `CONTEXT` bands were all `GREEN` (`ps` max `25`, no `AMBER` or `RED` after recomputation). One of the `13` self-reports disagreed: `explore` on `csv-parse` reported `ps=35`/`AMBER` while its five counters recomputed to `ps=25`/`GREEN`; the runner used the recomputed `GREEN` and recorded one band mismatch. That mismatch is the deterministic-recompute behavior, not a threshold failure.

**Empirical conclusion.** The 10-task benchmark holds the calibrated matrix unchanged. Peak `input+cache` stayed at or below `28,904` tokens, far under the `180,000` `AMBER` boundary and the historical multi-hundred-thousand-token outliers, so neither the token override nor the PS band boundaries needed retuning. Maximum turns (`19`) stayed far below every `roleTurnCap` (the tightest is `explore` at `40`), and zero compactions, overflow stops, `RED` checkpoints, or `finish=length` stops occurred in either arm. `roleCap`, `roleTurnCap`, `AMBER`, and `RED` therefore held cleanly; no agent prompt or threshold change is justified by this data.

**Earlier 3-task pilot (superseded).** The prior 3-task pilot produced 17,332 traces / 301 logs (Arm A) versus 15,999 traces / 298 logs (Arm B) with 6/6 exits and verifications passing; it is retained only as provenance for the runner and fail-closed verification work, and the 10-task benchmark above supersedes it as the primary controlled A/B record. That pilot had earlier caught self-reporting drift (`ps=95/100` paired with `band=GREEN`), which is why `PS` uses only the five visible `CONTEXT:` counters and why Delegator and `eval_metrics.py` recompute `ps` and `band` from them.

**Dec 10-13 post-optimization recalibration.** Across `119` sessions created Dec 10-13 (`829.72M` tokens, `$18.11` deduplicated `session.cost`, `0` compactions), `qa-verifier` dropped from `118` baseline p50 turns to `67` messages p50 (`0` breaches of `roleTurnCap 180`), while three remaining drivers stood out:

- `implementor` (`551.1M` tokens, `66.4%` of tokens): `10/22` sessions exceeded `100` messages and `7/22` hit `>=200k` context, including one `u=15` / `751`-message outlier (`283.7M` tokens, `645k` peak) because `CONTEXT:` counters reset to `0` on warm resumes. Tightened `implementor` `roleMaxReuse` from `2` to `1`, made `CONTEXT:` counters explicitly cumulative across `task_id` lifetimes (paired with independent Delegator tracking), and added a hard `steps: 225` circuit-breaker while keeping `roleTurnCap 100` to rotate heavy Turn 1s cleanly between turns without aborting legitimate >100-step slices mid-edit.
- `reviewer` (`gemini-4-hydrogen`, `$8.22` = `45.4%` of spend): `$2.16` (`26.3%` of reviewer cost) came from pure cold-cache warm resumes after `>=5m` gaps (`cr=0`, `63k-212k` uncached input). Switched `reviewer` to `roleMaxReuse 0` (fresh `RECHECK:` spawns) with `steps: 60`.
- `architect` (`gemini-4-neon`, `$3.93` = `21.7%` of spend across `6` sessions): read `1.22 MB` directly on `gemini-4-neon`. Pre-digesting inputs through `explore` (`deepseek-flash`) first lowers `architect` direct reads and cuts it to `roleMaxReuse 0` / `steps: 40`.

## Optional Kilo harness hooks

These hooks are configured in `home/.config/kilo/kilo.jsonc` (`"compaction": { "auto": true, "prune": false }`, `agent.<role>.steps`, and default `experimental.openTelemetry`).

- **Exact `tokens` telemetry override:** when the harness exposes context-token usage, pass it as `tokens=<n>` in the task header or `CONTEXT:` line and band by percentage instead of PS.
- **`compaction.auto` / `prune` / `reserved`:** `kilo.jsonc` sets `compaction: { auto: true, prune: false }` plus buffered per-agent `steps:` circuit-breakers (`implementor: 225`, `test-*: 130`, `explore: 60`; read-only/`merger` roles equal `roleTurnCap`) as a mechanical safety net. Keeping `auto: true` guards against hard overflows, while disabling Kilo's default tool-output pruning (`prune: false`) prevents mid-session history mutation from invalidating DeepSeek's 50:1 prompt cache at a net loss. When compaction fires, treat the context as `RED` and re-project the Run State into a `HANDOFF:`.
- **`experimental.openTelemetry`:** `home/.config/kilo/kilo.jsonc` no longer sets it to `false`, so the schema default (`true`) applies. Actual OTLP export still requires `OTEL_EXPORTER_OTLP_ENDPOINT` (for example `http://localhost:4318`); add `OTEL_BSP_SCHEDULE_DELAY=1000` for short `kilo run` sessions so spans flush before exit. Telemetry may capture prompts, tool I/O, and file paths, so treat endpoints and exports as sensitive, disable export while handling secrets, and review provider retention before enabling a remote collector.

## Evaluation plan

Measure the policy with an A/B test over at least 10 long `FEATURE` and `HIGH_RISK` tasks per arm (policy on vs. policy off), holding model, tier, and repository constant.

Context utilization:

- Peak PS and peak `tokens` per task.
- Context-overflow and compaction rate.
- `RED` checkpoint rate and how often a checkpoint completed vs. reverted.

Rework:

- Fix loops per task and fix-and-recheck cycles.
- Post-handoff regressions (defects introduced after a refresh).
- Orientation reads (reads of already-known files) per fresh spawn.

Output quality:

- First-pass `reviewer` `PASS` rate.
- `EXPECTED INVARIANTS` compliance and `qa-verifier` certification rate.

Tuning levers: `roleCap`, band boundaries, `roleMaxReuse`, `roleTurnCap`, TTLs, semantic-distance thresholds, discovery-turn cap, and search cap. Change one lever per experiment and keep the default matrix unless the data shows a clear, repeatable improvement.

### Execution procedure

Run a paired comparison. For each of at least 10 long `FEATURE` and `HIGH_RISK` tasks, run Arm A with the baseline prompts from `main` and Arm B with the `feat/context-lifecycle-policy` prompts, keeping the model, repository state, tier, and task text identical. Use normal interactive sessions for judgment-heavy tasks, or headless runs for repeatability:

```text
kilo run --format json "<task prompt>"
```

Capture each session id, then extract comparable data:

```text
kilo session list --format json
kilo export <session-id> --sanitize
kilo stats --days <N> --models --project --tools
```

Inspect exports before sharing even though `--sanitize` is set. Never capture `kilo debug config`, which prints resolved tokens and secrets. For live span metrics, point Kilo at a local OTLP collector (`OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4318`) and set `OTEL_BSP_SCHEDULE_DELAY=1000` so short `kilo run` sessions flush spans before exit.

Compute per-arm medians for peak PS, peak `tokens`, overflow/compaction rate, `RED` checkpoint rate, fix loops, post-handoff regressions, orientation reads, first-pass `PASS`, and invariant compliance. Tune one lever at a time and keep a change only when the improvement repeats across tasks:

- `roleCap`: raise by 10 when `GREEN` tasks routinely reach `AMBER` before the first slice completes; lower by 10 when `RED` checkpoints fire before the role's normal working set is loaded.
- `AMBER` / `RED` bands: move `RED` down by 5 when post-checkpoint rework or orientation reads rise; move `AMBER` down by 5 when fix loops correlate with stale reads.
- `roleMaxReuse`: raise by 1 when warm reuse shows no post-handoff regressions; set to `0` when regressions or repeated same-symptom failures appear in warm turns.
- `roleTurnCap`: raise by 2 only when contexts finish `GREEN`; lower by 2 when turn count correlates with `RED` checkpoints or lost invariants.

## Related documents

- [Delegator and Subagent Architecture Contract](delegator-implementor-agents-spec.md) - roles, permissions, workflow tiers, and report contracts.
- [Delegator prompt](../../home/.config/kilo/agent/delegator.md) - scored reuse-vs-refresh dispatch, `HANDOFF:`/`DELTA:`/`RECHECK:`, and Run State projection.
- [Implementor prompt](../../home/.config/kilo/agent/implementor.md) - in-subagent sizing caps and `CONTEXT:` reporting.
