---
name: blast-radius
description: "Analyze what a code, schema, config, or contract change could break elsewhere before it ships. Use on cross-cutting, migration, public API, auth, or HIGH_RISK changes to map downstream impact, name the core safety assumption, and prove safety with a real check."
---

# Blast Radius

Answer what a change can break outside the edited files before shipping, backed by execution proof instead of prose speculation.

## Workflow

1. **Map ripple surfaces beyond direct callers.**
   Do not stop at `grep` hits for renamed symbols. Trace every downstream surface the change touches:
   - API, RPC, and wire payload shapes (including optional vs. required fields and serialization).
   - Database schemas, migrations, backfills, indexes, and stored data compatibility.
   - Serialization formats, cache keys, queues, webhooks, and persistent config schemas.
   - Auth, authorization, object ownership, and permission inheritance rules.
   - Lifecycle, startup/teardown, and async event ordering.
   - Build, bundle, lint, typecheck, and test consumers.

2. **Apply "One-Fact" discipline.**
   Identify and write down the **single most critical safety assumption** this change relies on not to break callers, stored data, or invariants (for example: "All serialized rows written before v2 already populate `tenant_id`", or "All callers handle `null` return on missing config").

3. **Prove safety with real execution.**
   Never declare safety solely by reading code. Execute a concrete verification against the codebase (a targeted behavioral test, contract test, schema/type check, or read-only diagnostic check) that directly tests the core safety assumption and impacted boundaries.

4. **Report concisely.**
   Within subagent report budgets, state:
   - **Core safety assumption:** the exact assumption verified.
   - **Confirmed risks / broken callers:** concrete `path:line` issues or missing migrations.
   - **Cleared surfaces & proof:** exact commands or tests executed and observed results.
