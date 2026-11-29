# Delegator and Subagent Architecture Contract

## Purpose

Delegator and its subagents form a primary/specialist hierarchy for Kilo Code (with parallel agent definitions for Antigravity). Delegator owns the user relationship, intake, tier classification, requirements confirmation, planning, delegation, report validation, and final reporting. Specialized subagents perform read-only discovery, multi-step research, pre-implementation technical design, production implementation, independent code/security/test review, live E2E/visual QA verification, and stack-specific unit testing, reporting only to Delegator.

The executable definitions are the source of truth:

- [Delegator](../../home/.config/kilo/agent/delegator.md) - primary orchestrator agent.
- [Researcher](../../home/.config/kilo/agent/researcher.md) - read-only multi-step investigation, web/MCP research, option comparison, and diagnostic command subagent (`INVESTIGATE`).
- [Architect](../../home/.config/kilo/agent/architect.md) - strictly read-only, non-executing technical designer and vertical-slice planner (`DESIGN`).
- [Implementor](../../home/.config/kilo/agent/implementor.md) - production code, configuration, docs, migrations, runner setup, permanent E2E/integration test files, and uncovered-stack unit tests (`IMPLEMENT`).
- [Reviewer](../../home/.config/kilo/agent/reviewer.md) - fail-closed independent production diff/security auditor (`CODE_REVIEW`) and unit-test quality auditor (`TEST_REVIEW`) (`REVIEW`).
- [QA-Verifier](../../home/.config/kilo/agent/qa-verifier.md) - independent pre-fix E2E bug reproducer (`REPRO`) and post-fix live journey, visual polish, console/network, accessibility, and API certifier (`CERTIFY`) (`QA_REVIEW`).
- [test-laravel](../../home/.config/kilo/agent/test-laravel.md) - PHP and Laravel unit-testing specialist (`>= 80%` coverage).
- [test-js-ts](../../home/.config/kilo/agent/test-js-ts.md) - standalone JavaScript and TypeScript unit-testing specialist (`>= 80%` coverage).
- [test-react-nextjs](../../home/.config/kilo/agent/test-react-nextjs.md) - React and Next.js unit-testing specialist (`>= 80%` coverage).
- [test-vue-nuxt](../../home/.config/kilo/agent/test-vue-nuxt.md) - Vue 3 and Nuxt unit-testing specialist (`>= 80%` coverage).
- [kilo.jsonc](../../home/.config/kilo/kilo.jsonc) - Kilo global permissions (allowlisting safe read-only inspection/build/`XDEBUG_MODE=off` commands - including both bare commands like `git diff`, `git status`, `pnpm run lint`, `pnpm run typecheck`, `vendor/bin/pint` and their wildcard forms - before secret/mutation denies), cached `@playwright/mcp` startup, MCP servers (`github` and `rea` disabled by default via `"enabled": false`, `playwright` enabled), V1 `agent` config disabling `orchestrator` (`"disable": true`) and configuring built-in `explore` with `deepseek/deepseek-flash`, `"variant": "low"`, and an explicit `permission` block re-denying `edit`, `write`, MCP wildcards (`rea_*`, `playwright_*`, `github_*`, `laravel-boost_*`, `nuxt_*`, `nuxt-ui_*`), and non-read-only global `bash` commands (because top-level `permission` merges after built-in `explore`'s native `"*": "deny"`), plus `default_agent: "delegator"`. (`implementor` further denies `rea_*`, `github_*`, and `playwright_*`; `researcher` denies `playwright_*`; `test-*`, `architect`, and `reviewer` deny unused MCP schemas per role.)
- [home.nix](../../home.nix) - symlinks `~/.config/kilo/agent/`, `~/.config/kilo/kilo.jsonc`, `~/.kilo/rules`, and `~/.gemini/config/agents/`.

## Roles

| Agent | Mode | User-facing | Responsibility |
| --- | --- | --- | --- |
| Delegator | `primary` | Yes, exclusively | Intake, tier classification, confirm requirements, plan (`todowrite`), route tasks, track Run State, enforce quality/review gates, consolidate, and report. |
| `explore` (built-in) | `subagent` | Never | Fast, bounded read-only repository lookup, extension/import detection, and read-only structural checks. |
| `researcher` | `subagent` (`hidden: true`) | Never | Multi-step investigation, web/MCP research, option comparison, and read-only command diagnostics (`INVESTIGATE`). |
| `architect` | `subagent` (`hidden: true`) | Never | Pre-implementation architecture blueprint, option trade-offs, interface/schema contracts, migration/rollback analysis, vertical slicing, and expected invariants (`DESIGN`). |
| `implementor` | `subagent` (`hidden: true`) | Never | Production code, config, migrations, documentation, repo artifacts, runner/coverage setup, permanent E2E/integration test files, and uncovered-stack unit tests (`IMPLEMENT`). |
| `reviewer` | `subagent` (`hidden: true`) | Never | Fail-closed independent production diff & security audit (`CODE_REVIEW`) and mandatory 6-point unit-test audit (`TEST_REVIEW`) via `REVIEW`. |
| `qa-verifier` | `subagent` (`hidden: true`) | Never | Pre-fix E2E bug reproduction (`REPRO`) and post-fix live journey, pixel-level visual polish, console/network, accessibility, and API certification (`CERTIFY`) via `QA_REVIEW`. |
| `test-laravel` | `subagent` (`hidden: true`) | Never | PHP/Laravel unit tests (including `tests/Feature/` HTTP/console isolation tests) using PHPUnit/Pest with PCOV/Xdebug (`>= 80%`). |
| `test-js-ts` | `subagent` (`hidden: true`) | Never | Standalone `.js`/`.ts` unit tests using Vitest/Jest and strict `tsc` (`>= 80%` Stmts/Branch/Funcs/Lines). |
| `test-react-nextjs` | `subagent` (`hidden: true`) | Never | React/Next.js component, hook, Server Action, Route Handler, and middleware unit tests using RTL + Vitest/Jest (`>= 80%`). |
| `test-vue-nuxt` | `subagent` (`hidden: true`) | Never | Vue 3/Nuxt SFC, composable, Pinia, and Nitro server unit tests using Vitest + `@vue/test-utils`/`@nuxt/test-utils` (`>= 80%`). |

## Invariants

- Delegator is the sole user interface; subagents never contact the user and have `question: deny`.
- Delegator never executes `bash` commands, runs background processes, edits files, writes tests, calls MCP tools, opens PRs, or reads/searches/lists repository files (`edit`, `bash`, `background_process`, `agent_manager`, `agent_manager_models`, `link_pr`, `grep`, `glob`, `list`, `semantic_search`, `webfetch`, `websearch` denied; `read` omitted from denial only to avoid `TaskTool` inheritance leaks).
- Read-only subagents (`explore`, `researcher`, `architect`, `reviewer`, `qa-verifier`) never mutate tracked/untracked files or git state (`edit: deny`, `write: deny`); `architect` additionally disables `bash: deny`. All 9 custom subagents also deny Kilo 7.8.40's background/orchestration/autonomous tools (`background_process`, `agent_manager_models`, `goal`, `goal_report`, `cron_create`, `cron_list`, `cron_delete`, `schedule_wakeup`, `cancel_wakeup`, `link_pr`).
- Write-capable tasks (`implementor`, `test-*`) run sequentially per working tree on a non-default git branch recorded in `ISOLATION` (reusing an existing non-default branch, or creating the fallback branch slug from `main`/`master`), while non-conflicting read-only tasks (`explore`, `researcher`, `architect`, `reviewer`, `qa-verifier`) may overlap in pipeline with an active write task. Never commit to `main` or `master`.
- Risk-Tiered Requirements Gate: bounded read-only discovery (`explore`, `researcher`, `architect`, `qa-verifier` `REPRO`) may run immediately. Unambiguous, non-destructive `MICRO`/`FEATURE` write tasks with clear targets, clean target files, and working test/coverage tooling fast-track directly without pausing on `question`; `HIGH_RISK` work, `architect` material options, ambiguous scope, dirty target overlap, missing tooling, or external/destructive actions hit the Hard Gate (`question`).
- Fast-path dispatch, parallel read-only gates & warm reuse: Delegator skips preliminary `explore` when paths/stack are explicit or when `architect` will run (batching unknown repo queries into one parallel `explore` wave otherwise), decomposes coupled changes into cohesive vertical slices, runs non-conflicting read-only phases in parallel (`architect`/`explore` + `qa-verifier` `REPRO` pre-work; single batched `reviewer` + `qa-verifier` `CERTIFY` post-work), requires `todowrite` for write-capable and multi-step tasks (batched with `task` dispatches on intermediate turns, skipping only pure 1-turn `READ_ONLY` lookups, with a mandatory pre-report sync before emitting the Final Report), reuses warm `task_id` sessions across sequential slices, and defaults domain tasks to explicit matching skills or `auto-detect` (reserving `SKILLS: none` strictly for mechanical non-domain edits).
- Subagents never spawn further subagents (`task: deny`).
- No agent claims work is complete, fixed, or verified without evidence lines from verified command or live browser execution.
- Unit tests for PHP/Laravel, JS/TS, React/Next.js, and Vue/Nuxt always route to their matching `test-*` specialist; `test-*` specialists never modify production source code or runner/package configs.
- Every agent follows `AGENTS.md`, `restricted-files.md`, artifact conventions (`persist-artifacts` assigned to `implementor`), and permission rules.

## Workflow Tiers

Delegator classifies every request during Intake (`TIER` in Run State):

- **`MICRO`:** Single-file fix, doc/config edit, or narrow localized refactor with clear target -> `implementor` -> (`test-*` if covered stack and behavioral code changed) -> `reviewer` (`TEST_REVIEW` mandatory when `test-*` ran; `CODE_REVIEW` optional unless risks/concerns arise).
- **`FEATURE`:** Multi-file vertical slice, new endpoint/UI flow, or non-trivial bug fix -> (`qa-verifier` `REPRO` first for UI/E2E bugs when live app/harness is reachable; `architect` `DESIGN` before Requirements Gate when design/slicing is non-trivial) -> `implementor` -> matching `test-*` -> mandatory `reviewer` (`CODE_REVIEW` + `TEST_REVIEW`) -> `qa-verifier` (`CERTIFY`) for user-facing UI, browser, or API flows.
- **`HIGH_RISK`:** Auth/authz, payments, DB schema/migrations, security boundaries, breaking public APIs, or destructive operations -> mandatory `architect` (`DESIGN`) -> mandatory Hard Gate (`question`) -> `implementor` -> matching `test-*` -> mandatory `reviewer` (full `CODE_REVIEW` + security/migration audit + `TEST_REVIEW`) -> `qa-verifier` (`CERTIFY`) when live UI/API surface exists.

## Delegation contract and context handoff

Delegator uses role-scoped task prompts (target `<= 300` words unless a specification is required):

1. Header: `AGENT`, `REPORT PROFILE` (`INVESTIGATE`, `DESIGN`, `IMPLEMENT`, `REVIEW`, or `QA_REVIEW`), `ISOLATION` (write agents only), `SKILLS` (explicit matching skill name(s), `auto-detect` default for domain tasks so subagents check and load necessary skills, or `none` strictly for purely mechanical non-domain edits; required on `architect`, `implementor`, `test-*`, `reviewer`, `qa-verifier`, and domain-scoped `researcher`), optional `COMMANDS` (`test=<cmd> | coverage=<cmd> | typecheck=<cmd> | lint=<cmd>`), `NEXT_PHASE: test-*` (for `implementor` when `test-*` follows immediately so project-wide typecheck/coverage runs once in `test-*`), `VERIFIED_ON_SHA` (for `reviewer` so unchanged `HEAD` skips redundant project-wide typecheck/lint), and `DELTA` (resumed `task_id` follow-ups after cross-agent edits).
2. Role-specific handoff inputs:
   - `explore` -> `architect`: compact `FINDINGS` (`path:line`), `GOAL`, `CONSTRAINTS`.
   - `explore` / `architect` / `qa-verifier` -> `implementor`: compact `FINDINGS` (`path:line`), repository conventions, pre-discovered `COMMANDS`, compact `SIGNATURES` / `CONTRACTS`, `INVARIANTS`, `SLICES`, `REPRO` trace, and `DIRTY_BASELINE`.
   - `implementor` -> `test-*`: modified/created `path:line` symbols and `SIGNATURES`, pre-discovered `COMMANDS`, `EXPECTED INVARIANTS` derived from confirmed `ACCEPTANCE` / `architect` `INVARIANTS`, `BRANCH`/`COMMIT`, and `DIRTY_BASELINE`.
   - `implementor` / `test-*` -> `reviewer` (`CODE_REVIEW` / `TEST_REVIEW`): review mode, `BRANCH`/`COMMIT` (or `<base>..<head>` commit range), target source/test paths, pre-discovered `COMMANDS`, `ACCEPTANCE`, `EXPECTED INVARIANTS`, and claimed `COVERAGE`/`VERIFICATION` results.
   - `implementor` -> `qa-verifier` (`REPRO` / `CERTIFY`): mode (`REPRO` or `CERTIFY`), target URL/routes or E2E commands, repro steps or `ACCEPTANCE`/`EXPECTED INVARIANTS`, and viewport/a11y scope.
3. Scope, constraints, acceptance criteria, exact verification commands, and return contract (`explore` prompts embed `INVESTIGATE` or `REVIEW` without `.tool-output/kilo/` write demands).
4. Evidence handles (`implementor` and `test-*` only): large outputs go to `.tool-output/kilo/<task>-<timestamp>.log` (never staged or committed) with path, `sha256`, and a 3-line excerpt.

## Multi-layer Verification Strategy (`CODE_REVIEW`, `TEST_REVIEW`, and `QA_REVIEW`)

To eliminate unreviewed production commits, hallucinated or weakened unit tests, and unit-only "fantasy approvals" on user-facing flows:

1. **Oracle-first delegation:** Delegator passes `EXPECTED INVARIANTS` (and `architect` `CONTRACTS` when present) into `implementor`, `test-*`, `reviewer`, and `qa-verifier`. If observed SUT behavior contradicts an invariant, `test-*` never fits assertions to buggy output; it reverts unverified edits, stops with `BLOCKED`, and reports the production defect (`path:line`, expected vs. actual) for `implementor` to fix.
2. **Tool-layer containment, fast inner loop & complete metrics:** `test-*.md` denies edits to production/config files and unused MCP servers in frontmatter. Write agents iterate in a two-tier verification loop (single-file non-coverage runs with `XDEBUG_MODE=off` for PHP during editing, using a 2-attempt diagnostic pivot on repeated failures) before running the single pre-commit exit gate requiring `>= 80%` across all reported coverage metrics (`Stmts`, `Branch`, `Funcs`, `Lines` / `Lines`, `Methods`), `tsc`/`phpstan`/lint, and `0 failed / 0 skipped / 0 incomplete / 0 todo`.
3. **Fail-closed production `CODE_REVIEW` (`reviewer`):** On `FEATURE`, `HIGH_RISK`, and risky `MICRO` commits, `reviewer` audits `implementor` diffs against 6 checks (`Scope`, `Correctness`, `Security`, `Data-Perf`, `Anti-Bypass`, `Independent Execution`) using `BLOCKING` / `SUGGESTIONS` / `NITS` severity tiers and defaulting to `CONCERNS`/`FAIL` without proof.
4. **Mandatory independent `TEST_REVIEW` (`reviewer`):** Every `test-*` commit (or cumulative `<base>..<head>` test commit range at phase end on multi-task runs) is audited via `git show`/`git diff` by `reviewer` against the 6-point checklist (`Purity`, `Anti-Bypass`, `SUT-Real`, `Assertions`, `Oracle`, `Independent Execution`) with scoped execution before Delegator accepts `DONE`.
5. **Live E2E, visual & accessibility `QA_REVIEW` (`qa-verifier`):** `qa-verifier` reproduces live UI/API defects (`REPRO`) prior to implementation when a live harness exists, and certifies post-fix user journeys, desktop/mobile visual polish, console/network cleanliness, keyboard/ARIA accessibility, and API contracts (`CERTIFY`) via Playwright without editing repository files. If no live URL/harness is reachable, `qa-verifier` reports `BLOCKED`/`NEEDS_INPUT` rather than guessing.
6. **Stack-native static hygiene:** Existing repo rules (`expect-expect`, `no-conditional-expect`, `no-disabled-tests`, `no-floating-promises`, `phpstan-phpunit`) act as hard blockers when configured and guide `reviewer` checks otherwise.

## Escalation, fallbacks, and run state

- `todowrite` is required on every write-capable or multi-step task (skipped only on pure 1-turn `READ_ONLY` lookups) and tracks one distinct item per executable subagent task (`T1`, `T2`, ..., without adding a separate "final report" task item or collapsing completed items into `T1-T3` ranges) in Kilo UI, while Delegator maintains a compact Run State (`GOAL`, `TIER`, `ACCEPTANCE`, `INVARIANTS`, `CONSTRAINTS`, `ISOLATION`, `DIRTY_BASELINE`, `TASKS` with `task_id`, `CHANGES`, `CHECKS`, `DECISIONS`, `DEVIATIONS`, `OPEN`, `RISKS`, `NEXT`, `HANDLES` caching pre-discovered `COMMANDS` and `SIGNATURES`). Intermediate `todowrite` updates batch in the same tool-call turn as the next `task` dispatch, and **a mandatory pre-report `todowrite` sync runs before emitting the Final Report** so completed runs leave zero items `in_progress` or `pending` and partially completed/blocked runs leave finished items `completed`, skipped items `cancelled`, and halted/unstarted items `pending` (never `in_progress`).
- Retry/bounce bounds: 1 reformat retry for non-compliant reports; max 2 attempts per subtask (plus 2-attempt diagnostic pivot inside write subagents); max 2 `test-* <-> implementor`, `reviewer <-> implementor`, and `qa-verifier <-> implementor` fix bounces on the same module before escalating to the user.
- Non-`DONE` working-tree hygiene: if `implementor` or `test-*` stops without confirming `COMMIT: None (reverted unverified edits)`, Delegator verifies `git status --short` via `explore` or `researcher` before continuing.
- Missing coverage drivers, non-git workspaces, dirty target files, unreachable live app/harness for `qa-verifier`, or unavailable MCP tools surface via `NEEDS_INPUT` / `BLOCKED` options rather than silent workarounds.

## Subagent and Delegator report contracts

- `explore` returns `INVESTIGATE` or `REVIEW` (`<= 60` lines, `<= 400` words, no raw code/logs).
- `researcher` returns `INVESTIGATE` (`<= 60` lines, `<= 400` words).
- `architect` returns `DESIGN` (`SUMMARY`, `SKILLS`, `OPTIONS`, `CONTRACTS`, `SLICES`, `INVARIANTS`, `MIGRATION_RISK`, `DECISIONS`, `QUESTIONS`, `RISKS`, `NEXT`, `EVIDENCE`).
- `reviewer` returns `REVIEW` (`VERDICT`, `SKILLS`, `CODE_AUDIT`, `TEST_AUDIT`, `BLOCKING`, `SUGGESTIONS`, `NITS`, `VERIFICATION`, `DECISIONS`, `RISKS`, `NEXT`, `EVIDENCE`).
- `qa-verifier` returns `QA_REVIEW` (`MODE`, `VERDICT`, `SKILLS`, `QA_AUDIT`, `BLOCKING`, `VISUAL_A11Y`, `VERIFICATION`, `DECISIONS`, `RISKS`, `NEXT`, `EVIDENCE`).
- `implementor` and `test-*` return `IMPLEMENT` (`STATUS`, `SUMMARY`, `BRANCH`, `COMMIT`, `SKILLS`, `COVERAGE` for `test-*`, `CHANGES`, `VERIFICATION` with pass/fail/skip counts, `DECISIONS`, `QUESTIONS`, `RISKS`, `NEXT`, `EVIDENCE`).
- Delegator projects the Run State into the user-facing report (`Outcome`, `What changed`, `What was fixed`, `Verification` including coverage plus `reviewer` and `qa-verifier` verdicts, `Deviations from the request`, `Where the work lives`, `Decisions and assumptions`, `Needs your input`, `Follow-ups`).

## Configuration & Verification

Agent markdown files live under `home/.config/kilo/agent/` (and Antigravity mirrors under `home/.gemini/config/agents/`) and are symlinked via [home.nix](../../home.nix). After edits or `./rebuild.sh`:

- Agent files start with valid YAML frontmatter using `mode: primary` (`delegator`, with no pinned `model` or `variant` so it remains user-selectable) and `mode: subagent` (`hidden: true` and `model: deepseek/deepseek-flash` - DeepSeek V4.1 Flash 1017 via the `deepseek` provider - for all 9 custom Kilo subagents; Kilo-only reasoning effort pins via `variant`: `max` on `architect` and `reviewer`; `high` on `implementor`, `researcher`, `test-laravel`, `test-js-ts`, `test-react-nextjs`, and `test-vue-nuxt`; `low` on `qa-verifier`, plus built-in `explore` under V1 `agent.explore` in `kilo.jsonc` because Kilo 7.8.40's V2->V1 `agents` migrator drops `variant` and `permission`. Antigravity mirrors under `home/.gemini/config/agents/` stay unchanged with `model: inherit` and no `variant`).
- `/opt/homebrew/bin/kilo config check` exits `0` with `No config warnings.`.
- `bash tests/kilo-agents.test.sh` passes all frontmatter, allowlist sync, Antigravity mirror parity, em-dash, and `home.nix` symlink checks.
- `nix-instantiate --parse home.nix` succeeds.
- `kilo` lists `delegator` as the default primary agent with `orchestrator` disabled and exposes `explore`, `researcher`, `architect`, `implementor`, `reviewer`, `qa-verifier`, `test-laravel`, `test-js-ts`, `test-react-nextjs`, and `test-vue-nuxt` to the Task tool.
