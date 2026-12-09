---
name: maintain-verification-skill
description: "Audit and update an existing project-local verification skill (.agents/skills/verify-<app>/) so launch commands, feature maps, selectors, and helper scripts stay accurate as the codebase changes. Use for /maintain-verification-skill."
disable-model-invocation: true
---

# Maintain Verification Skill

Keep an existing repo-local `.agents/skills/verify-<app>/` skill honest as routes, startup scripts, authentication flows, selectors, and CLI/API surfaces evolve.

## Workflow

1. **Locate the verification skill.**
   - Find `.agents/skills/verify-*/SKILL.md` and read it together with `features/README.md` and helper scripts. If none exists, stop and recommend `/create-verification-skill`.

2. **Audit drift against the current repository.**
   - Compare startup scripts, ports, `.env.example`, routes, API handlers, auth seeding, and Playwright selectors against `SKILL.md` and `features/*.md`.
   - Identify broken commands, stale selectors, removed routes, and newly added user-facing features missing from `features/`.

3. **Run a live doctor and smoke verification pass.**
   - Execute `Launch` -> `Doctor / Health Check` -> smoke `Drive` on mapped features -> `Cleanup`.
   - Record real failures or missing prerequisites in `Gotchas` rather than weakening checks.

4. **Update files and verify hygiene.**
   - Fix stale commands, selectors, feature docs, and helper scripts in `.agents/skills/verify-<app>/`.
   - Re-run the smoke check on the updated instructions, verify cleanup leaves zero background processes or open Playwright sessions, and ensure `.tool-output/` evidence is never staged.
   - Report updated files, verified checks, and any remaining coverage gaps.
