---
name: typescript-best-practices
description: "Enforce strict TypeScript type-system discipline when designing, writing, or refactoring .ts and .tsx code: discriminated unions over optional-field bags, branded domain primitives, unknown over any, boundary schema parsing (e.g. Zod z.infer), exhaustive switches, and avoiding unsafe as casts."
---

# TypeScript Best Practices

Make illegal states unrepresentable at compile time and parse untrusted inputs strictly at system boundaries.

## Rules

1. **Discriminated unions over optional-field bags.**
   Model mutually exclusive states using a literal discriminant (`kind`, `status`, `type`) rather than multiple optional booleans/fields that permit contradictory combinations.

2. **Branded types for distinct domain primitives.**
   When structurally identical primitives (`UserId` vs `OrderId`, raw vs sanitized strings) can be confused, use branded types (`type UserId = string & { readonly __brand: "UserId" }`). Construct branded values only inside boundary parsers or verifying type guards, never via raw casts.

3. **`unknown` over `any` at boundaries.**
   Treat API payloads, JSON parses, `process.env`, CLI flags, and external messages as `unknown`. Narrow or parse them before passing them into domain code.

4. **Schemas before hand-written guards.**
   When the repository uses a runtime schema library (such as Zod or Valibot), validate external input with a schema at the boundary and derive the static type with `z.infer<typeof schema>` (or equivalent) so runtime checks and compile-time types never drift.

5. **Strict narrowing hierarchy (last-resort `as` casts).**
   Prefer narrowing in this order:
   1. Discriminant `switch` / `if` checks.
   2. `"key" in value` checks.
   3. `typeof` / `instanceof`.
   4. User-defined type predicates (`input is T`).
   5. `satisfies` (validates shape without widening literals).
   6. `as` cast strictly as a last resort after runtime validation has proven the shape.

6. **Exhaustive `switch` checks.**
   Every `switch` over a discriminated union must enforce exhaustiveness in `default:` via `const _exhaustive: never = value;` so adding a new variant triggers a compile error.

7. **Zero type-check bypasses.**
   Never add `as any`, `as unknown as`, `@ts-ignore`, or `@ts-expect-error` (except deliberate compile-time negative type tests in `*.test-d.ts`).
