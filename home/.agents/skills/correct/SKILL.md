---
name: correct
description: "Eliminate a recurring agent or engineering mistake permanently using the 5-level structural ladder (Architecture -> Types -> Lint -> Tests -> Docs last). Use for /correct when fixing repeat failure classes."
disable-model-invocation: true
---

# Correct

When an engineering mistake repeats across runs or reviews, stop patching symptoms in prose and eliminate the entire mistake class at the highest structural level that holds.

## Workflow

1. **Name the mistake class and root cause.**
   State the exact failure pattern, how it slipped through, and why earlier instructions or checks failed to prevent it.

2. **Apply the highest level of the 5-level ladder that works.**
   Evaluate levels in strict descending order and implement the first one that makes the mistake impossible or automatically caught:
   - **Level 1 - Architecture:** Give each piece of state one owner and each task one supported path. Hide internals so the wrong import or mutation fails. Replace hand-synced lists with one single source of truth and delete obsolete paths.
   - **Level 2 - Types:** Encode invariants in types, schemas, or discriminated unions so invalid states fail compilation rather than waiting for runtime.
   - **Level 3 - Lint / CI checks:** If bad usage still compiles, add a lint rule, config validator, or contract test whose failure message names the exact replacement file, symbol, or command to use.
   - **Level 4 - Tests:** Add a deterministic behavioral regression test that fails before the fix and survives internal refactoring. Fix or delete flaky or tautological tests that pass when broken.
   - **Level 5 - Docs / `AGENTS.md`:** Update documentation or agent rules only as a last resort for subjective judgment calls that levels 1-4 cannot express.

3. **Prove the guardrail works.**
   Run the affected build, typecheck, lint, or contract test suite and verify the new check rejects the bad pattern before reporting. Under Delegator, route repository edits through `implementor` on a task branch.
