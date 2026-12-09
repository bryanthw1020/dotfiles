# Global agent instructions

- Before starting non-trivial or ambiguous tasks, primary user-facing agents should restate the user's goals and the problem in their own words and confirm before editing (skip for trivial edits or when an agent's own Fast-Track workflow defines stricter gating).
- Never use the em dash "—". Use plain dash "-" instead
- When writing commit messages, NEVER auto-add your agent name as co-author
- Never manually modify CHANGELOG.md files or any files that are marked as auto-generated
- When making technical decisions, do not give much weight to development cost.
  Instead, prefer quality, simplicity, robustness, scalability, and long term maintainability.
- For one-off or infrequent operational work, start with the simplest direct end-to-end path. Do not build wrappers, control planes, policy layers, custom verifiers, or automation unless the direct path exposes a concrete blocker or repeated need that justifies the added machinery.
- When doing bug fixes, always start with reproducing the bug in an E2E setting as closely aligned with how an end user would experience it as possible.
  This makes sure you find the real problem so your fix will actually solve it.
- When end-to-end testing a product, be picky about the UI you see and be obsessed with pixel perfection.
  If something clearly looks off, even if it is not directly related to what you are doing, try to get it fixed along the way.
- Apply that same high standard to engineering excellence: lint, test failures, and test flakiness.
  If you see a localized one in touched flows, fix it along the way (log larger unrelated issues instead of derailing the task).
- Before using "dynamic workflows", "ultra code" or any harness feature that immediately spawns a large swarm of subagents, always explain the tradeoffs and ask the user for explicit approval.
- Never leave background processes, dev servers, watchers, or headless browsers running after a task ends (including on failure/blocked). Run test runners in non-watch mode; when a temporary server is needed for verification, run the server and check inside one shell command with a `trap 'pkill -TERM -P "$PID" 2>/dev/null || true; kill -TERM "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true' EXIT INT TERM` teardown (or record any cross-turn temp PID in `/tmp/agent-procs-$(id -u)/<session>.pids` and stop it before reporting).

## Maintaining this file

Keep this file for universal cross-project rules useful across every workspace and agent runtime.
Put repo-specific notes in that repo's `AGENTS.md`, and do not duplicate guidance already owned by always-active skills or tooling.
Prefer rewriting or pruning existing entries over appending new ones.
Keep entries concise so global context overhead stays low.