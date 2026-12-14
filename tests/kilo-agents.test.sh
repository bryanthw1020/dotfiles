#!/usr/bin/env bash
# Contract and parity tests for Kilo Code and Antigravity agent definitions.
#
# Coverage:
# - Kilo frontmatter syntax, descriptions, hex colors, primary/subagent modes,
#   model pinning, and permission containment invariants;
# - 1-to-1 sync between Kilo agent files and delegator permission.task allowlist;
# - Context Lifecycle Policy spec, HANDOFF/CONTEXT contracts, and role reuse caps;
# - Antigravity mirror filename parity, valid tool allowlists, and role containment;
# - Global hygiene (zero em dashes in agent/spec files) and home.nix symlink wiring.
set -euo pipefail

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

KILO_DIR="$ROOT/home/.config/kilo/agent"
KILO_JSONC="$ROOT/home/.config/kilo/kilo.jsonc"
AGY_DIR="$ROOT/home/.gemini/config/agents"
AGY_NOTES="$ROOT/home/.gemini/ANTIGRAVITY-AGENT-NOTES.md"
AGY_SETTINGS="$ROOT/home/.gemini/antigravity-cli/settings.json"
SPEC_DOC="$ROOT/docs/specs/delegator-implementor-agents-spec.md"
CTX_SPEC="$ROOT/docs/specs/context-lifecycle-policy-spec.md"
HOME_NIX="$ROOT/home.nix"

has_valid_frontmatter_fences() {
  awk '
    NR == 1 { if ($0 != "---") exit 1; next }
    $0 == "---" { found = 1; exit 0 }
    END { if (!found) exit 1 }
  ' "$1"
}

extract_frontmatter() {
  awk '
    NR == 1 && $0 == "---" { in_fm = 1; next }
    in_fm && $0 == "---" { exit }
    in_fm { print }
  ' "$1"
}

extract_task_allowlist() {
  awk '
    /^  task:[[:space:]]*$/ { in_task = 1; next }
    in_task && /^  [^[:space:]]/ { in_task = 0 }
    in_task && /^    [^#"][^:]*:[[:space:]]*allow[[:space:]]*$/ {
      line = $0
      sub(/^[[:space:]]+/, "", line)
      sub(/:.*/, "", line)
      print line
    }
  '
}

extract_agy_tools() {
  awk '
    /^tools:[[:space:]]*$/ { in_tools = 1; next }
    in_tools && /^[^[:space:]]/ { in_tools = 0 }
    in_tools && /^[[:space:]]*-[[:space:]]+/ {
      line = $0
      sub(/^[[:space:]]*-[[:space:]]+/, "", line)
      sub(/[[:space:]]*(#.*)?$/, "", line)
      print line
    }
  '
}

assert_fm_matches() {
  local fm=$1 pattern=$2 message=$3
  printf '%s\n' "$fm" | grep -Eq -- "$pattern" || fail "$message"
}

assert_fm_not_matches() {
  local fm=$1 pattern=$2 message=$3
  if printf '%s\n' "$fm" | grep -Eq -- "$pattern"; then
    fail "$message"
  fi
}

assert_fm_literal() {
  local fm=$1 literal=$2 message=$3
  printf '%s\n' "$fm" | grep -Fq -- "$literal" || fail "$message"
}

assert_fm_order() {
  local fm=$1 first=$2 second=$3 message=$4
  local l1 l2
  l1=$(printf '%s\n' "$fm" | grep -Fn -m1 -- "$first" | cut -d: -f1)
  l2=$(printf '%s\n' "$fm" | grep -Fn -m1 -- "$second" | cut -d: -f1)
  [ -n "$l1" ] && [ -n "$l2" ] && [ "$l1" -lt "$l2" ] || fail "$message"
}

assert_mcp_disabled() {
  local block=$1 server=$2
  case "$block" in
    *'"enabled": false'*|*'"disabled": true'*) : ;;
    *) fail "kilo.jsonc mcp.servers.$server must default to disabled (enabled: false or disabled: true)" ;;
  esac
}

test_kilo_frontmatter_and_permissions() {
  local file stem fm denied_tool expected_steps
  local count=0

  for file in "$KILO_DIR"/*.md; do
    [ -f "$file" ] || fail "no Kilo agent files found in $KILO_DIR"
    count=$((count + 1))
    stem=$(basename "$file" .md)

    has_valid_frontmatter_fences "$file" \
      || fail "Kilo $stem.md missing valid opening/closing --- frontmatter fences"
    fm=$(extract_frontmatter "$file")

    assert_fm_matches "$fm" '^description:[[:space:]]+[^[:space:]]+' \
      "Kilo $stem.md missing non-empty description"
    assert_fm_matches "$fm" '^color:[[:space:]]*"#[0-9A-Fa-f]{6}"[[:space:]]*$' \
      "Kilo $stem.md missing valid #RRGGBB hex color"

    if [ "$stem" = "delegator" ]; then
      assert_fm_matches "$fm" '^mode:[[:space:]]+primary[[:space:]]*$' \
        "Kilo delegator.md must have mode: primary"
      assert_fm_not_matches "$fm" '^model:' \
        "Kilo delegator.md must not pin model so it remains user-selectable"
      assert_fm_not_matches "$fm" '^variant:' \
        "Kilo delegator.md must not pin variant so it remains user-selectable"
      assert_fm_matches "$fm" '^  edit:[[:space:]]+deny[[:space:]]*$' \
        "Kilo delegator.md must set edit: deny"
      assert_fm_matches "$fm" '^  bash:[[:space:]]+deny[[:space:]]*$' \
        "Kilo delegator.md must set bash: deny"
      assert_fm_matches "$fm" '^  question:[[:space:]]+allow[[:space:]]*$' \
        "Kilo delegator.md must set question: allow"
      assert_fm_matches "$fm" '^  todowrite:[[:space:]]+allow[[:space:]]*$' \
        "Kilo delegator.md must set todowrite: allow"
      assert_fm_not_matches "$fm" '^[[:space:]]*read:[[:space:]]*deny[[:space:]]*$' \
        "Kilo delegator.md must never set read: deny (leaks via TaskTool inheritance)"
      for denied_tool in agent_manager_models background_process link_pr; do
        assert_fm_matches "$fm" "^  ${denied_tool}:[[:space:]]+deny[[:space:]]*$" \
          "Kilo delegator.md must set ${denied_tool}: deny"
      done
    else
      assert_fm_matches "$fm" '^mode:[[:space:]]+subagent[[:space:]]*$' \
        "Kilo $stem.md must have mode: subagent"
      assert_fm_matches "$fm" '^hidden:[[:space:]]+true[[:space:]]*$' \
        "Kilo $stem.md must have hidden: true"
      case "$stem" in
        architect)
          assert_fm_matches "$fm" '^model:[[:space:]]+kilo/google/gemini-4-neon[[:space:]]*$' \
            "Kilo $stem.md must pin model: kilo/google/gemini-4-neon"
          ;;
        reviewer)
          assert_fm_matches "$fm" '^model:[[:space:]]+kilo/google/gemini-4-hydrogen[[:space:]]*$' \
            "Kilo $stem.md must pin model: kilo/google/gemini-4-hydrogen"
          ;;
        *)
          assert_fm_matches "$fm" '^model:[[:space:]]+deepseek/deepseek-flash[[:space:]]*$' \
            "Kilo $stem.md must pin model: deepseek/deepseek-flash"
          ;;
      esac
      case "$stem" in
        architect|implementor|researcher|reviewer|test-laravel|test-js-ts|test-react-nextjs|test-vue-nuxt)
          assert_fm_matches "$fm" '^variant:[[:space:]]+high[[:space:]]*$' \
            "Kilo $stem.md must pin variant: high"
          ;;
        qa-verifier|merger)
          assert_fm_matches "$fm" '^variant:[[:space:]]+low[[:space:]]*$' \
            "Kilo $stem.md must pin variant: low"
          ;;
        *)
          fail "Unexpected Kilo subagent stem for variant check: $stem"
          ;;
      esac
      case "$stem" in
        architect) expected_steps=40 ;;
        reviewer) expected_steps=60 ;;
        implementor) expected_steps=225 ;;
        qa-verifier) expected_steps=180 ;;
        researcher) expected_steps=55 ;;
        merger) expected_steps=25 ;;
        test-*) expected_steps=130 ;;
        *) fail "Unexpected Kilo subagent stem for steps check: $stem" ;;
      esac
      assert_fm_matches "$fm" "^steps:[[:space:]]+${expected_steps}[[:space:]]*$" \
        "Kilo $stem.md must pin steps: $expected_steps"
      assert_fm_literal "$fm" '"kilo-playwright_*": deny' \
        "Kilo $stem.md must deny kilo-playwright_*"
      assert_fm_matches "$fm" '^  task:[[:space:]]+deny[[:space:]]*$' \
        "Kilo $stem.md must set task: deny"
      assert_fm_matches "$fm" '^  question:[[:space:]]+deny[[:space:]]*$' \
        "Kilo $stem.md must set question: deny"
      assert_fm_matches "$fm" '^  agent_manager:[[:space:]]+deny[[:space:]]*$' \
        "Kilo $stem.md must set agent_manager: deny"
      for denied_tool in agent_manager_models background_process schedule_wakeup cancel_wakeup cron_create cron_list cron_delete goal goal_report link_pr; do
        assert_fm_matches "$fm" "^  ${denied_tool}:[[:space:]]+deny[[:space:]]*$" \
          "Kilo $stem.md must set ${denied_tool}: deny"
      done
      assert_fm_matches "$fm" '^  todowrite:[[:space:]]+deny[[:space:]]*$' \
        "Kilo $stem.md must set todowrite: deny"

      case "$stem" in
        architect|researcher|reviewer|qa-verifier)
          assert_fm_matches "$fm" '^  edit:[[:space:]]+deny[[:space:]]*$' \
            "Read-only Kilo $stem.md must set edit: deny"
          assert_fm_matches "$fm" '^  write:[[:space:]]+deny[[:space:]]*$' \
            "Read-only Kilo $stem.md must set write: deny"
          if [ "$stem" = "architect" ]; then
            assert_fm_matches "$fm" '^  bash:[[:space:]]+deny[[:space:]]*$' \
              "Kilo architect.md must set bash: deny"
          else
            assert_fm_literal "$fm" '"git commit *": deny' \
              "Read-only Kilo $stem.md must deny git commit *"
            assert_fm_literal "$fm" '"git push*": deny' \
              "Read-only Kilo $stem.md must deny git push*"
            assert_fm_literal "$fm" '"rm *": deny' \
              "Read-only Kilo $stem.md must deny rm *"
            assert_fm_literal "$fm" '"*>*": deny' \
              "Read-only Kilo $stem.md must deny *>* redirection"
          fi
          case "$stem" in
            architect|reviewer)
              for denied_tool in '"laravel-boost_*": deny' '"nuxt_*": deny' '"nuxt-ui_*": deny'; do
                assert_fm_literal "$fm" "$denied_tool" \
                  "Kilo $stem.md must deny $denied_tool"
              done
              ;;
          esac
          ;;
        implementor|test-*)
          assert_fm_literal "$fm" '"git switch main*": deny' \
            "Write Kilo $stem.md must deny git switch main*"
          assert_fm_literal "$fm" '"git switch master*": deny' \
            "Write Kilo $stem.md must deny git switch master*"
          assert_fm_literal "$fm" '"git push*": deny' \
            "Write Kilo $stem.md must deny git push*"
          assert_fm_literal "$fm" '"git reset --hard*": deny' \
            "Write Kilo $stem.md must deny git reset --hard*"
          assert_fm_literal "$fm" '"*>*": deny' \
            "Write Kilo $stem.md must deny *>* redirection"
          if [ "$stem" = "implementor" ]; then
            assert_fm_literal "$fm" '"rea_*": deny' \
              "Kilo implementor.md must deny rea_*"
            assert_fm_literal "$fm" '"github_*": deny' \
              "Kilo implementor.md must deny github_*"
            assert_fm_literal "$fm" '"playwright_*": allow' \
              "Kilo implementor.md must allow playwright_*"
          fi
          ;;
        merger)
          for denied_tool in edit write grep glob list semantic_search webfetch websearch; do
            assert_fm_matches "$fm" "^  ${denied_tool}:[[:space:]]+deny[[:space:]]*$" \
              "Kilo merger.md must set ${denied_tool}: deny"
          done
          assert_fm_not_matches "$fm" '"\\*":[[:space:]]*deny' \
            "Kilo merger.md must not set \"*\": deny (inherits kilo.jsonc ask baseline)"
          for broken_glob in '"git switch *-f*"' '"git switch *-c*"' '"git switch *-C*"' '"git switch *-d*"'; do
            assert_not_contains "$fm" "$broken_glob" \
              "Kilo merger.md must not use unspaced switch flag glob $broken_glob"
          done
          for allow_rule in \
            '"echo *": allow' \
            '"printf *": allow' \
            '"git symbolic-ref *": allow' \
            '"git switch *": allow' \
            '"git merge *": allow' \
            '"git commit -m *": allow' \
            '"git branch -d *": allow' \
            '"git branch -D *": allow' \
            '"git merge --abort": allow' \
            '"git reset --merge": allow'
          do
            assert_fm_literal "$fm" "$allow_rule" \
              "Kilo merger.md must allow $allow_rule"
          done
          for deny_rule in \
            '"git branch -d main": deny' \
            '"git branch -d master": deny' \
            '"git branch -D main": deny' \
            '"git branch -D master": deny' \
            '"git branch * main": deny' \
            '"git branch * master": deny' \
            '"git switch -f *": deny' \
            '"git switch * -f *": deny' \
            '"git switch -c *": deny' \
            '"git switch -d *": deny' \
            '"git push*": deny' \
            '"git reset --hard*": deny' \
            '"git rebase *": deny' \
            '"gh *": deny' \
            '"rm *": deny' \
            '"php artisan *": deny' \
            '"XDEBUG_MODE=off *": deny' \
            '"pnpm build*": deny' \
            '"vendor/bin/pest*": deny' \
            '"no-mistakes *": deny' \
            '"*>*": deny'
          do
            assert_fm_literal "$fm" "$deny_rule" \
              "Kilo merger.md must deny $deny_rule"
          done
          assert_fm_order "$fm" '"git switch *": allow' '"git switch -f *": deny' \
            "Kilo merger.md must place git switch -f * deny after git switch * allow"
          assert_fm_order "$fm" '"git switch *": allow' '"git switch * -f *": deny' \
            "Kilo merger.md must place git switch * -f * deny after git switch * allow"
          assert_fm_order "$fm" '"git branch -d *": allow' '"git branch -d main": deny' \
            "Kilo merger.md must place git branch -d main deny after git branch -d * allow"
          assert_fm_order "$fm" '"git branch -D *": allow' '"git branch -D main": deny' \
            "Kilo merger.md must place git branch -D main deny after git branch -D * allow"
          assert_fm_order "$fm" '"git branch -D *": allow' '"git branch -D master": deny' \
            "Kilo merger.md must place git branch -D master deny after git branch -D * allow"
          python3 - "$KILO_JSONC" "$file" <<'PY' || fail "Kilo merger.md merged bash glob evaluation failed"
import fnmatch, json, re, sys

def strip_jsonc(text):
    out = []
    i, n = 0, len(text)
    in_str = False
    esc = False
    while i < n:
        c = text[i]
        if in_str:
            out.append(c)
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                in_str = False
            i += 1
        else:
            if c == '"':
                in_str = True
                out.append(c)
                i += 1
            elif c == "/" and i + 1 < n and text[i + 1] == "/":
                while i < n and text[i] != "\n":
                    i += 1
            elif c == "/" and i + 1 < n and text[i + 1] == "*":
                i += 2
                while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                    i += 1
                i += 2
            else:
                out.append(c)
                i += 1
    return "".join(out)

with open(sys.argv[1], encoding="utf-8") as fh:
    global_cfg = json.loads(strip_jsonc(fh.read()))
rules = list(global_cfg["permission"]["bash"].items())

with open(sys.argv[2], encoding="utf-8") as fh:
    lines = fh.read().splitlines()

in_fm = False
in_bash = False
for line in lines:
    if line == "---":
        if not in_fm:
            in_fm = True
            continue
        break
    if not in_fm:
        continue
    if re.match(r"^  bash:\s*$", line):
        in_bash = True
        continue
    if in_bash:
        if re.match(r"^  \S", line):
            break
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        m = re.match(r'^"((?:[^"\\]|\\.)*)"\s*:\s*(allow|ask|deny)\s*(?:#.*)?$', stripped)
        assert m, f"unparsed merger bash rule: {line}"
        rules.append((bytes(m.group(1), "utf-8").decode("unicode_escape"), m.group(2)))

def eval_cmd(cmd):
    action = None
    for pat, act in rules:
        if fnmatch.fnmatchcase(cmd, pat):
            action = act
    return action

expected_allow = [
    'echo "---STATUS---"',
    "printf '\\nEXIT_CODE=%s\\n' \"$?\"",
    "git status --porcelain",
    "git switch main",
    "git switch feat/add-feature",
    "git switch feat/fix-config",
    "git switch feat/dark-mode",
    "git merge --squash feat/add-feature",
    "git merge --abort",
    "git reset --merge",
    'git commit -m "feat: add feature"',
    "git branch -d feat/add-feature",
    "git branch -D feat/add-feature",
]
expected_deny = [
    "git branch -d main",
    "git branch -d master",
    "git branch -D main",
    "git branch -D master",
    "git branch -D -- main",
    "git branch -D feat/x main",
    "git switch -f main",
    "git switch main -f",
    "git switch -c feat/new",
    "git switch -d HEAD~1",
    "git push origin main",
    "git reset --hard HEAD~1",
    "git rebase main",
    'git commit --amend -m "x"',
    'git commit --no-verify -m "x"',
    'git commit -n -m "x"',
    "php artisan migrate",
    "pnpm build",
    "rm -f foo",
    "git status > out.txt",
]
for cmd in expected_allow:
    got = eval_cmd(cmd)
    assert got == "allow", f"expected allow for {cmd!r}, got {got!r}"
for cmd in expected_deny:
    got = eval_cmd(cmd)
    assert got == "deny", f"expected deny for {cmd!r}, got {got!r}"
PY
          ;;
        *)
          fail "Unclassified Kilo agent stem in test_kilo_frontmatter_and_permissions: $stem"
          ;;
      esac
      if [ "$stem" = "researcher" ]; then
        assert_fm_literal "$fm" '"playwright_*": deny' \
          "Kilo researcher.md must deny playwright_*"
      fi
    fi
  done

  [ "$count" -eq 11 ] || fail "expected 11 Kilo agents, found $count"
  pass "Kilo frontmatter, hex colors, model pins, and permission contracts verified across $count agents"
}

extract_jsonc_block() {
  local key=$1 file=$2
  awk -v k="\"$key\": {" '
    index($0, k) && !found {
      found = 1
      depth = 0
    }
    found {
      print
      line = $0
      for (i = 1; i <= length(line); i++) {
        c = substr(line, i, 1)
        if (c == "{") depth++
        else if (c == "}") depth--
      }
      if (depth == 0) exit
    }
  ' "$file"
}

test_kilo_jsonc_and_mcp_optimization() {
  local kilo_jsonc compaction_block github_block rea_block orchestrator_block explore_block kilo_lines agy_lines deny_rule spec_doc_file
  [ -f "$KILO_JSONC" ] || fail "missing $KILO_JSONC"
  kilo_jsonc=$(cat "$KILO_JSONC")

  compaction_block=$(extract_jsonc_block "compaction" "$KILO_JSONC")
  [ -n "$compaction_block" ] || fail "kilo.jsonc missing compaction block"
  assert_contains "$compaction_block" '"auto": true' \
    "kilo.jsonc compaction must set auto: true"
  assert_contains "$compaction_block" '"prune": false' \
    "kilo.jsonc compaction must set prune: false to preserve prompt cache"

  for spec_doc_file in "$KILO_JSONC" "$SPEC_DOC"; do
    if grep -Fq '7.8.8' "$spec_doc_file"; then
      fail "$spec_doc_file still references stale Kilo version 7.8.8"
    fi
  done

  for cmd in "git diff" "git status" "pnpm run lint" "pnpm run typecheck" "vendor/bin/pint"; do
    assert_contains "$kilo_jsonc" "\"$cmd\": \"allow\"" \
      "kilo.jsonc must allowlist bare command \"$cmd\""
  done

  for cmd in "vendor/bin/pest*" "vendor/bin/paratest*"; do
    assert_contains "$kilo_jsonc" "\"$cmd\": \"allow\"" \
      "kilo.jsonc must allowlist Laravel test command \"$cmd\""
  done

  assert_contains "$kilo_jsonc" '"model": "deepseek/deepseek-flash"' \
    "kilo.jsonc default model must pin deepseek/deepseek-flash"

  assert_contains "$kilo_jsonc" '"agent": {' \
    "kilo.jsonc must use V1 singular agent key so Kilo preserves variant"

  orchestrator_block=$(extract_jsonc_block "orchestrator" "$KILO_JSONC")
  [ -n "$orchestrator_block" ] || fail "kilo.jsonc missing agent.orchestrator block"
  assert_contains "$orchestrator_block" '"disable": true' \
    "kilo.jsonc agent.orchestrator must set disable: true under V1 agent key"

  explore_block=$(extract_jsonc_block "explore" "$KILO_JSONC")
  [ -n "$explore_block" ] || fail "kilo.jsonc missing agent.explore block"
  assert_contains "$explore_block" '"model": "deepseek/deepseek-flash"' \
    "kilo.jsonc agent.explore must pin model: deepseek/deepseek-flash"
  assert_contains "$explore_block" '"variant": "low"' \
    "kilo.jsonc agent.explore must set variant: low under V1 agent key"
  assert_contains "$explore_block" '"steps": 60' \
    "kilo.jsonc agent.explore must set steps: 60 under V1 agent key"
  for deny_rule in \
    '"edit": "deny"' \
    '"write": "deny"' \
    '"nuxt_*": "deny"' \
    '"nuxt-ui_*": "deny"' \
    '"laravel-boost_*": "deny"' \
    '"rea_*": "deny"' \
    '"playwright_*": "deny"' \
    '"kilo-playwright_*": "deny"' \
    '"github_*": "deny"' \
    '"php artisan *": "deny"' \
    '"XDEBUG_MODE=off *": "deny"' \
    '"vendor/bin/pest*": "deny"' \
    '"vendor/bin/paratest*": "deny"'
  do
    assert_contains "$explore_block" "$deny_rule" \
      "kilo.jsonc agent.explore must enforce $deny_rule"
  done

  github_block=$(extract_jsonc_block "github" "$KILO_JSONC")
  [ -n "$github_block" ] || fail "kilo.jsonc missing mcp.servers.github block"
  assert_mcp_disabled "$github_block" "github"

  rea_block=$(extract_jsonc_block "rea" "$KILO_JSONC")
  [ -n "$rea_block" ] || fail "kilo.jsonc missing mcp.servers.rea block"
  assert_mcp_disabled "$rea_block" "rea"

  kilo_lines=$(wc -l < "$KILO_DIR/delegator.md" | tr -d ' ')
  agy_lines=$(wc -l < "$AGY_DIR/delegator.md" | tr -d ' ')
  [ "$kilo_lines" -le 320 ] \
    || fail "Kilo delegator.md exceeded 320 lines ($kilo_lines)"
  [ "$agy_lines" -le 320 ] \
    || fail "Antigravity delegator.md exceeded 320 lines ($agy_lines)"

  local delegator_file
  for delegator_file in "$KILO_DIR/delegator.md" "$AGY_DIR/delegator.md"; do
    if grep -Fq 'Default to `SKILLS: none`' "$delegator_file"; then
      fail "$delegator_file must not blindly default to SKILLS: none"
    fi
    grep -Fq 'auto-detect' "$delegator_file" \
      || fail "$delegator_file must default domain tasks to auto-detect skills"
    grep -Fq 'EXPECTED INVARIANTS' "$delegator_file" \
      || fail "$delegator_file missing EXPECTED INVARIANTS handoff guidance"
  done

  grep -Fq 'NEVER emit the Final Report while' "$KILO_DIR/delegator.md" \
    || fail "Kilo delegator.md missing hard pre-report todowrite sync guard"
  grep -Fqi 'Mandatory pre-report' "$KILO_DIR/delegator.md" \
    || fail "Kilo delegator.md missing Mandatory pre-report todowrite rule"
  grep -Fq 'todowrite' "$KILO_DIR/delegator.md" \
    || fail "Kilo delegator.md missing todowrite lifecycle rules"

  pass "kilo.jsonc bare allows, MCP disables, and delegator budgets/guardrails ($kilo_lines/$agy_lines <= 320) verified"
}

test_laravel_parallel_contracts() {
  local implementor test_laravel delegator home_nix marker
  implementor=$(cat "$KILO_DIR/implementor.md")
  test_laravel=$(cat "$KILO_DIR/test-laravel.md")
  delegator=$(cat "$KILO_DIR/delegator.md")
  home_nix=$(cat "$HOME_NIX")

  assert_contains "$home_nix" 'pcov.enabled = 1' \
    "home.nix must enable pcov.enabled = 1 so ParaTest workers inherit PCOV"

  for marker in \
    'brianium/paratest' \
    '--parallel' \
    'single-file inner-loop runs serial' \
    'XDEBUG_MODE=off php artisan test --parallel --coverage' \
    'pcov.enabled = 1' \
    'pcov.enabled = 0'
  do
    assert_contains "$implementor" "$marker" \
      "Kilo implementor.md must document Laravel parallel/PCOV marker $marker"
  done

  for marker in \
    'brianium/paratest' \
    '--parallel' \
    'single-file inner-loop runs serial' \
    'XDEBUG_MODE=off php artisan test --parallel --coverage' \
    'XDEBUG_MODE=off vendor/bin/pest --parallel --coverage' \
    'pcov.enabled = 1' \
    'pcov.enabled = 0' \
    '--passthru-php' \
    '"vendor/bin/paratest*": allow' \
    '"php -d pcov.enabled=1 vendor/bin/paratest*": allow' \
    '"XDEBUG_MODE=off vendor/bin/paratest*": allow'
  do
    assert_contains "$test_laravel" "$marker" \
      "Kilo test-laravel.md must document/allowlist $marker"
  done

  for marker in 'brianium/paratest' '--parallel' 'XDEBUG_MODE=off'; do
    assert_contains "$delegator" "$marker" \
      "Kilo delegator.md must include $marker in COMMANDS guidance"
  done

  pass "Laravel ParaTest parallel execution, native PCOV inheritance, serial inner loops, and permission allowlists verified"
}

assert_agent_lifecycle_caps() {
  local stem=$1 role_cap=$2 turn_cap=$3 content
  content=$(cat "$KILO_DIR/$stem.md")
  assert_contains "$content" "roleCap $role_cap" "Kilo $stem.md roleCap must be $role_cap"
  assert_contains "$content" "roleTurnCap $turn_cap" "Kilo $stem.md roleTurnCap must be $turn_cap"
  assert_contains "$content" 'at most 200-word `HANDOFF`' \
    "Kilo $stem.md must state the 200-word HANDOFF budget"
}

test_context_lifecycle_contracts() {
  local file stem spec delegator row context_lines
  [ -f "$CTX_SPEC" ] || fail "missing context lifecycle spec: $CTX_SPEC"
  spec=$(cat "$CTX_SPEC")
  delegator=$(cat "$KILO_DIR/delegator.md")

  assert_contains "$spec" 'PS = round(100 * (turns + 2*reads + cmds + 3*diff + 5*fails) / roleCap)' \
    "context spec must document the calibrated PS formula"
  for row in \
    '`GREEN` | `< 50`' \
    '`AMBER` | `50-74`' \
    '`RED` | `>= 75`' \
    'min(180000, 45% of the model window)' \
    'min(250000, 65% of the model window)' \
    'roleMaxReuse' \
    'roleTurnCap' \
    'HANDOFF:' \
    'tokens' \
    '## Empirical Calibration'
  do
    assert_contains "$spec" "$row" "context spec missing band/term marker: $row"
  done
  for row in \
    '| `explore` | 100 | 0 | 40 |' \
    '| `researcher` | 140 | 1 | 55 |' \
    '| `architect` | 180 | 0 | 40 |' \
    '| `test-js-ts` | 200 | 2 + 1 warm `COMMIT_ONLY` unless `RED` | 90 |' \
    '| `test-laravel` | 200 | 2 + 1 warm `COMMIT_ONLY` unless `RED` | 90 |' \
    '| `test-react-nextjs` | 200 | 2 + 1 warm `COMMIT_ONLY` unless `RED` | 90 |' \
    '| `test-vue-nuxt` | 200 | 2 + 1 warm `COMMIT_ONLY` unless `RED` | 90 |' \
    '| `implementor` | 220 | 1 | 100 |' \
    '| `reviewer` | 220 | 0 (fresh `RECHECK:` on fix commit range) | 60 |' \
    '| `qa-verifier` | 360 | 1 same-mode / 0 cross-mode (`REPRO` to `CERTIFY` always fresh) | 180 |' \
    '| `merger` | 80 | 0 | 25 |'
  do
    assert_contains "$spec" "$row" "context spec role matrix missing row: $row"
  done

  assert_contains "$spec" 'cumulative across the entire `task_id` lifetime' \
    "context spec must require cumulative task_id lifetime counters"

  for row in 'HANDOFF:' 'CONTEXT:' 'roleMaxReuse' 'roleTurnCap' 'semantic distance' 'Context Pressure'; do
    assert_contains "$delegator" "$row" "Kilo delegator.md missing context lifecycle marker: $row"
  done
  assert_contains "$delegator" 'PS = round(100 * (turns + 2*reads + cmds + 3*diff + 5*fails) / roleCap)' \
    "Kilo delegator.md must document the calibrated PS formula"
  assert_contains "$delegator" 'recompute `ps`/`band`' \
    "Kilo delegator.md must require deterministic ps/band recomputation"
  assert_contains "$delegator" 'CTX: reuse=<n>|turns=<cum>|ps=<band>|elapsed=<m>m' \
    "Kilo delegator.md Run State TASKS line must record CTX reuse/turns/ps/elapsed"
  assert_contains "$delegator" 'explore` 0 reuse/40 turn cap' \
    "Kilo delegator.md must record the explore reuse cap"
  for row in \
    '`architect` 0/40' \
    '`researcher` 1/55' \
    '`qa-verifier` 1 same-mode or 0 cross-mode (`REPRO` to `CERTIFY` always fresh)/180' \
    '`implementor` 1/100' \
    '`test-*` 2+1 warm `COMMIT_ONLY` unless `RED`/90' \
    '`reviewer` 0 (fresh `RECHECK`)/60' \
    '`merger` 0/25' \
    'accumulate `turns`' \
    'Before dispatching `architect`' \
    'Batch `qa-verifier` (`CERTIFY`) once per cohesive feature'
  do
    assert_contains "$delegator" "$row" "Kilo delegator.md role cap or optimization mismatch: $row"
  done

  context_lines=$(grep -Fc 'CONTEXT: turns=' "$KILO_DIR/delegator.md")
  [ "$context_lines" -ge 2 ] \
    || fail "Kilo delegator.md must include CONTEXT in both explore report contracts (found $context_lines)"

  for file in "$KILO_DIR"/*.md; do
    stem=$(basename "$file" .md)
    if [ "$stem" = "delegator" ]; then
      continue
    fi
    grep -Fq 'HANDOFF:' "$file" \
      || fail "Kilo $stem.md must document HANDOFF fresh-spawn handling"
    grep -Fq 'CONTEXT: turns=' "$file" \
      || fail "Kilo $stem.md report profile must include the CONTEXT line"
    grep -Fq 'roleCap ' "$file" \
      || fail "Kilo $stem.md must document its roleCap"
    grep -Fq 'under 60 lines and 400 words' "$file" \
      || fail "Kilo $stem.md must retain the 60-line / 400-word report cap"
  done

  assert_agent_lifecycle_caps architect 180 40
  assert_agent_lifecycle_caps implementor 220 100
  assert_agent_lifecycle_caps reviewer 220 60
  assert_agent_lifecycle_caps qa-verifier 360 180
  assert_agent_lifecycle_caps merger 80 25
  assert_agent_lifecycle_caps researcher 140 55
  assert_agent_lifecycle_caps test-js-ts 200 90
  assert_agent_lifecycle_caps test-laravel 200 90
  assert_agent_lifecycle_caps test-react-nextjs 200 90
  assert_agent_lifecycle_caps test-vue-nuxt 200 90

  for stem in implementor qa-verifier researcher test-js-ts test-laravel test-react-nextjs test-vue-nuxt; do
    assert_contains "$(cat "$KILO_DIR/$stem.md")" 'across the entire `task_id` lifetime' \
      "Kilo $stem.md must enforce cumulative task_id lifetime CONTEXT counters"
    assert_contains "$(cat "$KILO_DIR/$stem.md")" 'never reset' \
      "Kilo $stem.md must forbid resetting cumulative CONTEXT counters"
  done
  assert_contains "$(cat "$KILO_DIR/qa-verifier.md")" 'batched `playwright_browser_run_code` scripts' \
    "Kilo qa-verifier.md must enforce batched playwright_browser_run_code verification"
  assert_contains "$(cat "$KILO_DIR/implementor.md")" 'batched `playwright_browser_run_code` smoke check' \
    "Kilo implementor.md must enforce lean batched playwright_browser_run_code smoke check"
  assert_contains "$(cat "$KILO_DIR/reviewer.md")" 'Inspect `--stat` first' \
    "Kilo reviewer.md must require --stat inspection before scoped diffs"

  assert_contains "$(cat "$SPEC_DOC")" '## Context Lifecycle' \
    "architecture spec must document the Context Lifecycle section"
  assert_contains "$(cat "$SPEC_DOC")" 'context-lifecycle-policy-spec.md' \
    "architecture spec must link to the context lifecycle spec"

  pass "Context Lifecycle Policy spec, calibrated role caps, numeric parity, HANDOFF/CONTEXT contracts, and empirical calibration verified"
}

test_delegator_task_allowlist_parity() {
  local fm allowed_list expected_list file stem
  fm=$(extract_frontmatter "$KILO_DIR/delegator.md")
  allowed_list=$(printf '%s\n' "$fm" | extract_task_allowlist | LC_ALL=C sort)

  expected_list=$(
    {
      printf 'explore\n'
      for file in "$KILO_DIR"/*.md; do
        stem=$(basename "$file" .md)
        [ "$stem" = "delegator" ] || printf '%s\n' "$stem"
      done
    } | LC_ALL=C sort
  )

  [ "$allowed_list" = "$expected_list" ] \
    || fail "delegator permission.task allowlist mismatch: got [$allowed_list] vs expected [$expected_list]"

  pass "delegator permission.task allowlist matches explore + all 10 custom subagents 1-to-1"
}

test_antigravity_mirror_parity() {
  local kilo_names agy_names file stem fm tools tool
  local valid_tools="|view_file|write_to_file|edit_file|multi_replace_file_content|grep_search|find_by_name|list_dir|run_command|search_web|read_url_content|skill_search|ask_question|invoke_subagent|send_message|manage_inbox|manage_subagents|manage_task|"

  kilo_names=$(for f in "$KILO_DIR"/*.md; do basename "$f"; done | LC_ALL=C sort)
  agy_names=$(for f in "$AGY_DIR"/*.md; do basename "$f"; done | LC_ALL=C sort)

  [ "$kilo_names" = "$agy_names" ] \
    || fail "Antigravity filename parity mismatch: Kilo [$kilo_names] vs Antigravity [$agy_names]"

  for file in "$AGY_DIR"/*.md; do
    stem=$(basename "$file" .md)
    has_valid_frontmatter_fences "$file" \
      || fail "Antigravity $stem.md missing valid opening/closing --- frontmatter fences"
    fm=$(extract_frontmatter "$file")

    assert_fm_matches "$fm" "^name:[[:space:]]+$stem[[:space:]]*$" \
      "Antigravity $stem.md must set name: $stem"
    assert_fm_matches "$fm" '^model:[[:space:]]+inherit[[:space:]]*$' \
      "Antigravity $stem.md must set model: inherit"
    assert_fm_not_matches "$fm" '^color:' \
      "Antigravity $stem.md must not contain color key"
    assert_fm_not_matches "$fm" '^variant:' \
      "Antigravity $stem.md must not contain Kilo-only variant key"

    tools=$(printf '%s\n' "$fm" | extract_agy_tools)
    [ -n "$tools" ] || fail "Antigravity $stem.md has empty tools list"
    for tool in $tools; do
      case "$valid_tools" in
        *"|$tool|"*) : ;;
        *) fail "Antigravity $stem.md uses non-validated runtime tool: $tool" ;;
      esac
    done

    if [ "$stem" = "delegator" ]; then
      assert_fm_matches "$fm" '^mainAgent:[[:space:]]+true[[:space:]]*$' \
        "Antigravity delegator.md must set mainAgent: true"
      assert_fm_matches "$fm" '^subagent:[[:space:]]+false[[:space:]]*$' \
        "Antigravity delegator.md must set subagent: false"

      for forbidden in view_file run_command write_to_file edit_file multi_replace_file_content define_subagent; do
        printf '%s\n' "$tools" | grep -Fxq "$forbidden" \
          && fail "Antigravity delegator.md must omit forbidden tool: $forbidden"
      done
    else
      assert_fm_matches "$fm" '^mainAgent:[[:space:]]+false[[:space:]]*$' \
        "Antigravity $stem.md must set mainAgent: false"
      assert_fm_matches "$fm" '^subagent:[[:space:]]+true[[:space:]]*$' \
        "Antigravity $stem.md must set subagent: true"
      assert_fm_matches "$fm" '^hidden:[[:space:]]+true[[:space:]]*$' \
        "Antigravity $stem.md must set hidden: true"

      for forbidden in ask_question invoke_subagent; do
        printf '%s\n' "$tools" | grep -Fxq "$forbidden" \
          && fail "Antigravity subagent $stem.md must omit forbidden tool: $forbidden"
      done

      case "$stem" in
        architect|researcher|reviewer|qa-verifier)
          for forbidden in write_to_file edit_file multi_replace_file_content; do
            printf '%s\n' "$tools" | grep -Fxq "$forbidden" \
              && fail "Antigravity read-only $stem.md must omit write tool: $forbidden"
          done
          if [ "$stem" = "architect" ]; then
            printf '%s\n' "$tools" | grep -Fxq "run_command" \
              && fail "Antigravity architect.md must omit run_command"
          fi
          ;;
        merger)
          printf '%s\n' "$tools" | grep -Fxq "run_command" \
            || fail "Antigravity merger.md must allow run_command"
          for forbidden in write_to_file edit_file multi_replace_file_content view_file grep_search find_by_name list_dir; do
            printf '%s\n' "$tools" | grep -Fxq "$forbidden" \
              && fail "Antigravity merger.md must omit forbidden tool: $forbidden"
          done
          ;;
      esac
    fi
  done

  pass "Antigravity mirror parity, runtime tool allowlists, and containment invariants verified"
}

test_global_hygiene_and_nix_wiring() {
  local em_dash file home_nix_content
  em_dash=$(printf '\342\200\224')

  for file in "$KILO_DIR"/*.md "$AGY_DIR"/*.md "$AGY_NOTES" "$SPEC_DOC" "$CTX_SPEC"; do
    [ -f "$file" ] || fail "missing expected file: $file"
    if grep -Fq "$em_dash" "$file"; then
      fail "forbidden em dash found in $file"
    fi
  done

  home_nix_content=$(cat "$HOME_NIX")
  assert_contains "$home_nix_content" 'home/.config/kilo/agent' \
    "home.nix missing symlink for home/.config/kilo/agent"
  assert_contains "$home_nix_content" 'home/.gemini/config/agents' \
    "home.nix missing symlink for home/.gemini/config/agents"

  pass "Global em-dash hygiene and home.nix symlink wiring verified"
}

test_antigravity_settings_permissions() {
  local agy_settings
  [ -f "$AGY_SETTINGS" ] || fail "missing Antigravity settings: $AGY_SETTINGS"
  python3 -m json.tool "$AGY_SETTINGS" >/dev/null \
    || fail "Antigravity settings.json is not valid JSON"
  agy_settings=$(cat "$AGY_SETTINGS")

  assert_not_contains "$agy_settings" '"command(regex:git branch .*-D.*)"' \
    "Antigravity settings.json must not blanket-deny git branch -D across feature branches"
  assert_not_contains "$agy_settings" '"command(regex:git (diff|status|ls-files|rev-parse|log|branch|show).*)"' \
    "Antigravity settings.json must not blanket-allow mutating git branch flags"
  assert_contains "$agy_settings" '"command(regex:git branch($| (--list|--show-current|-[arv]|-vv)( .*)?))"' \
    "Antigravity settings.json must allowlist only read-only git branch inspection"

  python3 - "$AGY_SETTINGS" <<'PY' || fail "Antigravity settings.json missing default-branch delete deny or ask fallback"
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    data = json.load(fh)
perms = data.get("permissions", {})
deny = perms.get("deny", [])
ask = perms.get("ask", [])
assert any("git branch" in rule and "(main|master)" in rule for rule in deny), "missing main/master delete deny"
assert "command(*)" in ask, "missing command(*) ask fallback"
PY

  pass "Antigravity settings.json read-only branch allow, main/master delete deny, and ask fallback verified"
}

test_kilo_skills_and_pstack_contracts() {
  local skills_dir home_nix_content skill_file fm skill_name em_dash gemini_skills_lines
  local delegator implementor architect reviewer qa_verifier ctx_spec unslop_md global_skills_md
  skills_dir="$ROOT/home/.agents/skills"
  home_nix_content=$(cat "$HOME_NIX")
  em_dash=$(printf '\342\200\224')

  local manual_skills="in-your-own-words unslop correct create-verification-skill maintain-verification-skill"
  local auto_skills="persist-artifacts technical-writing typescript-best-practices benchmark-checklist blast-radius"

  for skill_name in $manual_skills $auto_skills; do
    skill_file="$skills_dir/$skill_name/SKILL.md"
    [ -f "$skill_file" ] || fail "missing skill file: $skill_file"
    has_valid_frontmatter_fences "$skill_file" \
      || fail "Skill $skill_name/SKILL.md missing valid frontmatter fences"
    fm=$(extract_frontmatter "$skill_file")
    assert_fm_matches "$fm" "^name:[[:space:]]+$skill_name[[:space:]]*$" \
      "Skill $skill_name/SKILL.md frontmatter name must match $skill_name"
    assert_fm_matches "$fm" '^description:[[:space:]]+[^[:space:]]+' \
      "Skill $skill_name/SKILL.md missing non-empty description"

    if grep -Fq "$em_dash" "$skill_file"; then
      fail "forbidden em dash found in $skill_file"
    fi

    assert_contains "$home_nix_content" "\".agents/skills/$skill_name\"" \
      "home.nix missing .agents/skills/$skill_name symlink"
  done

  for skill_name in $manual_skills; do
    fm=$(extract_frontmatter "$skills_dir/$skill_name/SKILL.md")
    assert_fm_matches "$fm" '^disable-model-invocation:[[:space:]]+true[[:space:]]*$' \
      "Manual skill $skill_name/SKILL.md must set disable-model-invocation: true"
  done

  for skill_name in $auto_skills; do
    fm=$(extract_frontmatter "$skills_dir/$skill_name/SKILL.md")
    assert_fm_not_matches "$fm" '^disable-model-invocation:' \
      "Auto-detect skill $skill_name/SKILL.md must not set disable-model-invocation"
  done

  # Verify no new .gemini/ skill symlinks were added beyond persist-artifacts (2).
  gemini_skills_lines=$(printf '%s\n' "$home_nix_content" | grep -Ec 'home\.file\."\.gemini/(config|antigravity-cli)/skills/')
  [ "$gemini_skills_lines" -eq 2 ] \
    || fail "home.nix must keep exactly 2 .gemini skill symlinks (persist-artifacts only), got $gemini_skills_lines"
  assert_contains "$home_nix_content" 'home.file.".gemini/config/skills/persist-artifacts"' \
    "home.nix missing existing .gemini/config/skills/persist-artifacts symlink"
  assert_contains "$home_nix_content" 'home.file.".gemini/antigravity-cli/skills/persist-artifacts"' \
    "home.nix missing existing .gemini/antigravity-cli/skills/persist-artifacts symlink"

  global_skills_md="$ROOT/docs/global-skills.md"
  [ -f "$global_skills_md" ] || fail "missing $global_skills_md"
  if grep -Fq "$em_dash" "$global_skills_md"; then
    fail "forbidden em dash found in $global_skills_md"
  fi

  delegator=$(cat "$KILO_DIR/delegator.md")
  implementor=$(cat "$KILO_DIR/implementor.md")
  architect=$(cat "$KILO_DIR/architect.md")
  reviewer=$(cat "$KILO_DIR/reviewer.md")
  qa_verifier=$(cat "$KILO_DIR/qa-verifier.md")
  ctx_spec=$(cat "$CTX_SPEC")
  unslop_md=$(cat "$skills_dir/unslop/SKILL.md")

  assert_contains "$delegator" 'FALSIFIED_PREMISE:' "Kilo delegator.md missing FALSIFIED_PREMISE:"
  assert_contains "$implementor" 'FALSIFIED_PREMISE:' "Kilo implementor.md missing FALSIFIED_PREMISE:"
  assert_contains "$ctx_spec" 'FALSIFIED_PREMISE:' "context-lifecycle-policy-spec.md missing FALSIFIED_PREMISE:"
  assert_contains "$delegator" 'verify-*' "Kilo delegator.md missing verify-* routing"
  assert_contains "$qa_verifier" 'verify-*' "Kilo qa-verifier.md missing verify-* loading"
  assert_contains "$architect" 'blast-radius' "Kilo architect.md missing blast-radius"
  assert_contains "$reviewer" 'blast-radius' "Kilo reviewer.md missing blast-radius"
  assert_contains "$architect" 'subtract before adding' "Kilo architect.md missing subtract-before-adding slicing guidance"
  assert_contains "$implementor" 'subtract before adding' "Kilo implementor.md missing subtract-before-adding guidance"
  assert_contains "$reviewer" 'parallel legacy paths' "Kilo reviewer.md missing leftover parallel legacy paths check"
  local principle_slug agent_text
  for principle_slug in \
    subtract-before-you-add \
    migrate-callers-then-delete-legacy-apis \
    explain-the-number \
    model-the-domain \
    boundary-discipline \
    make-operations-idempotent \
    minimize-reader-load
  do
    for agent_text in "$delegator" "$architect" "$implementor" "$reviewer"; do
      assert_not_contains "$agent_text" "\`$principle_slug\`" \
        "Kilo agent prompt must not backtick non-skill principle $principle_slug"
    done
  done
  assert_contains "$implementor" 'benchmark-checklist' "Kilo implementor.md missing benchmark-checklist"
  assert_contains "$unslop_md" 'Use a plain dash "-"' "unslop/SKILL.md Rule 13 must allow plain dash -"

  pass "Kilo skills, disable-model-invocation policy, home.nix wiring, and pstack prompt contracts verified"
}

test_kilo_frontmatter_and_permissions
test_kilo_jsonc_and_mcp_optimization
test_laravel_parallel_contracts
test_context_lifecycle_contracts
test_delegator_task_allowlist_parity
test_antigravity_mirror_parity
test_antigravity_settings_permissions
test_global_hygiene_and_nix_wiring
test_kilo_skills_and_pstack_contracts
