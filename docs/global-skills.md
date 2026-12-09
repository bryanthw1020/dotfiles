# Global Skills

## Repo-managed skills (`home/.agents/skills/`, wired via `home.nix`)

### Multi-harness skills (Kilo, Claude, Gemini)
- `persist-artifacts`: Portable workspace artifact conventions (`docs/artifacts/`, `docs/specs/`, `docs/adr/`).

### Kilo Code auto-detect skills (`~/.agents/skills/`)
- `technical-writing`: Layered documentation standard (Diataxis, Google developer style, STE, Global English) for docs, READMEs, specs, ADRs, RFCs, PR descriptions, and commit prose.
- `blast-radius`: Downstream impact mapping, one-fact safety assumption, and execution proof for cross-cutting, migration, public API, auth, and `HIGH_RISK` changes.
- `typescript-best-practices`: Strict TypeScript discipline (discriminated unions, branded domain primitives, `unknown` over `any`, boundary schema parsing, exhaustive switches, zero unsafe casts).
- `benchmark-checklist`: Controlled performance verification (production flags, interleaved A/B runs, warmup + 5+ samples, median/range, `explain-the-number`, bottleneck naming).

### Kilo Code manual / explicit skills (`disable-model-invocation: true`)
- `in-your-own-words`: Restate the user's goals and problem mid-session (`/in-your-own-words`).
- `unslop`: Remove AI writing tells from prose (applied explicitly or via `technical-writing`).
- `correct`: Eliminate recurring mistake classes using the 5-level structural ladder (`Architecture -> Types -> Lint -> Tests -> Docs last`).
- `create-verification-skill`: Generate a repo-local `.agents/skills/verify-<app>/` verification skill and feature map, and prove it end-to-end.
- `maintain-verification-skill`: Audit and update an existing repo-local `.agents/skills/verify-<app>/` skill against codebase drift.

## Externally installed skills (`npx skills` / global directories)
- Understand Anything: `npx skills add https://github.com/egonex-ai/understand-anything --skill understand`
- Reverse Engineer Anything: `npx skills add https://github.com/morluto/rea --skill reverse-engineer-anything`
- Design Taste Frontend (`design-taste-frontend`): installed in `~/.agents/skills/` and linked to `~/.kilocode/skills/` and `~/.claude/skills/`.
- No Mistakes (`no-mistakes`): installed in `~/.agents/skills/` and `~/.claude/skills/`.
- Find Skills (`find-skills`): installed in `~/.agents/skills/`.
