---
name: create-verification-skill
description: "Generate a project-local verification skill (.agents/skills/verify-<app>/) that teaches cold-start agents how to launch, health-check, drive, capture evidence from, and cleanly tear down this repository's real app. Use for /create-verification-skill."
disable-model-invocation: true
---

# Create Verification Skill

Build a repo-local `.agents/skills/verify-<app>/` skill so future `implementor` and `qa-verifier` runs can start, exercise, and clean up the real application without spending discovery turns re-learning setup details.

## Workflow

1. **Interview the repository first (not the user).**
   - Inspect manifests (`package.json`, `composer.json`, `flake.nix`, etc.), dev scripts, ports, `.env.example`, seed/auth setup, Playwright configs, and CLI/API entrypoints.
   - Only ask the user for runtime prerequisites that cannot be inferred from the repo (missing test credentials, external URLs, or seed commands).

2. **Create `.agents/skills/verify-<app>/SKILL.md` (with `auto-detect` enabled).**
   - Omit `disable-model-invocation: true` so `qa-verifier` and `implementor` can discover and load `verify-<app>` automatically (and Delegator can pass `SKILLS: verify-<app>`).
   - Write concrete, copy-pasteable commands for a cold-start subagent under five mandatory sections:
     - **Launch:** exact start command, required env vars, ports, and seed steps.
     - **Doctor / Health Check:** fast readiness probe confirming the app or server is healthy.
     - **Drive:** exact Playwright, HTTP, or CLI interactions (and helper script usage syntax if any script is bundled).
     - **Evidence:** exact paths for logs or screenshots under `.tool-output/kilo/` (never staged or committed).
     - **Cleanup:** single-shell `trap 'pkill -TERM -P "$PID" 2>/dev/null || true; kill -TERM "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true' EXIT INT TERM` teardown plus `playwright_browser_close`, preserving proof artifacts while leaving zero running background processes or open ports.

3. **Seed the feature map (`features/`).**
   - Create `.agents/skills/verify-<app>/features/README.md` indexing the top 3-5 user-facing workflows.
   - Add one file per workflow (`features/<flow>.md`) with four `##` sections from the user's POV: `## Sub-features`, `## How to get to it`, `## Driving it`, and `## Gotchas`.

4. **Prove the generated skill end-to-end.**
   - Run the full loop once before finishing: launch -> doctor -> drive at least one mapped feature -> capture evidence -> cleanup.
   - Confirm zero leftover background processes, zero open browsers, and clean git staging. Never deliver an unexecuted draft.

5. **Hand off upkeep.**
   - Point to `/maintain-verification-skill` for keeping `SKILL.md` and `features/` synchronized as routes, UI, or commands change.
