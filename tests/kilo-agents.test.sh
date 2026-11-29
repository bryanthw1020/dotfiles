#!/usr/bin/env bash
# Contract and parity tests for Kilo Code and Antigravity agent definitions.
#
# Coverage:
# - Kilo frontmatter syntax, descriptions, hex colors, primary/subagent modes,
#   model pinning, and permission containment invariants;
# - 1-to-1 sync between Kilo agent files and delegator permission.task allowlist;
# - Antigravity mirror filename parity, valid tool allowlists, and role containment;
# - Global hygiene (zero em dashes in agent/spec files) and home.nix symlink wiring.
set -euo pipefail

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

KILO_DIR="$ROOT/home/.config/kilo/agent"
KILO_JSONC="$ROOT/home/.config/kilo/kilo.jsonc"
AGY_DIR="$ROOT/home/.gemini/config/agents"
AGY_NOTES="$ROOT/home/.gemini/ANTIGRAVITY-AGENT-NOTES.md"
SPEC_DOC="$ROOT/docs/specs/delegator-implementor-agents-spec.md"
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

test_kilo_frontmatter_and_permissions() {
  local file stem fm denied_tool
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
      assert_fm_matches "$fm" '^model:[[:space:]]+deepseek/deepseek-flash[[:space:]]*$' \
        "Kilo $stem.md must pin model: deepseek/deepseek-flash"
      case "$stem" in
        architect|reviewer)
          assert_fm_matches "$fm" '^variant:[[:space:]]+max[[:space:]]*$' \
            "Kilo $stem.md must pin variant: max"
          ;;
        implementor|researcher|test-laravel|test-js-ts|test-react-nextjs|test-vue-nuxt)
          assert_fm_matches "$fm" '^variant:[[:space:]]+high[[:space:]]*$' \
            "Kilo $stem.md must pin variant: high"
          ;;
        qa-verifier)
          assert_fm_matches "$fm" '^variant:[[:space:]]+low[[:space:]]*$' \
            "Kilo $stem.md must pin variant: low"
          ;;
        *)
          fail "Unexpected Kilo subagent stem for variant check: $stem"
          ;;
      esac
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
            assert_fm_literal "$fm" '"playwright_*": deny' \
              "Kilo implementor.md must deny playwright_*"
          fi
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

  [ "$count" -eq 10 ] || fail "expected 10 Kilo agents, found $count"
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
  local kilo_jsonc github_block rea_block orchestrator_block explore_block kilo_lines agy_lines deny_rule spec_doc_file
  [ -f "$KILO_JSONC" ] || fail "missing $KILO_JSONC"
  kilo_jsonc=$(cat "$KILO_JSONC")

  for spec_doc_file in "$KILO_JSONC" "$SPEC_DOC"; do
    if grep -Fq '7.8.8' "$spec_doc_file"; then
      fail "$spec_doc_file still references stale Kilo version 7.8.8"
    fi
  done

  for cmd in "git diff" "git status" "pnpm run lint" "pnpm run typecheck" "vendor/bin/pint"; do
    assert_contains "$kilo_jsonc" "\"$cmd\": \"allow\"" \
      "kilo.jsonc must allowlist bare command \"$cmd\""
  done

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
  for deny_rule in \
    '"edit": "deny"' \
    '"write": "deny"' \
    '"nuxt_*": "deny"' \
    '"nuxt-ui_*": "deny"' \
    '"laravel-boost_*": "deny"' \
    '"rea_*": "deny"' \
    '"playwright_*": "deny"' \
    '"github_*": "deny"' \
    '"php artisan *": "deny"' \
    '"XDEBUG_MODE=off *": "deny"'
  do
    assert_contains "$explore_block" "$deny_rule" \
      "kilo.jsonc agent.explore must enforce $deny_rule"
  done

  github_block=$(extract_jsonc_block "github" "$KILO_JSONC")
  [ -n "$github_block" ] || fail "kilo.jsonc missing mcp.servers.github block"
  assert_contains "$github_block" '"enabled": false' \
    "kilo.jsonc mcp.servers.github must default to enabled: false"

  rea_block=$(extract_jsonc_block "rea" "$KILO_JSONC")
  [ -n "$rea_block" ] || fail "kilo.jsonc missing mcp.servers.rea block"
  assert_contains "$rea_block" '"enabled": false' \
    "kilo.jsonc mcp.servers.rea must default to enabled: false"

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

  pass "delegator permission.task allowlist matches explore + all 9 custom subagents 1-to-1"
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
      esac
    fi
  done

  pass "Antigravity mirror parity, runtime tool allowlists, and containment invariants verified"
}

test_global_hygiene_and_nix_wiring() {
  local em_dash file home_nix_content
  em_dash=$(printf '\342\200\224')

  for file in "$KILO_DIR"/*.md "$AGY_DIR"/*.md "$AGY_NOTES" "$SPEC_DOC"; do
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

test_kilo_frontmatter_and_permissions
test_kilo_jsonc_and_mcp_optimization
test_delegator_task_allowlist_parity
test_antigravity_mirror_parity
test_global_hygiene_and_nix_wiring
