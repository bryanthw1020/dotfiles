#!/usr/bin/env bash
# End-to-end behavior tests for the global direnv-aware phpShim in home.nix.
#
# Coverage:
# - activation package wiring: phpShim in home-path/bin/php and stable
#   ~/.local/share/php-shims/php, .zshenv and .zshrc PATH ordering;
# - allowed .envrc in $PWD (bare GUI PATH and shell-like PATH), zero extra
#   stdout/stderr bytes for MCP JSON-RPC stdio;
# - nested subdirectory lookup walking up to ancestor .envrc;
# - absolute script path argument lookup from an unrelated $PWD (direct,
#   after -d option+value, and after -f ... --);
# - recursion guard when no .envrc exists anywhere (skips multiple shim
#   aliases and directories named php before hitting default PHP);
# - blocked (unapproved) .envrc preserves direnv allow trust checks and falls
#   back cleanly without stdout noise;
# - zsh PATH ordering after simulated /etc/zshrc brew shellenv.
set -euo pipefail

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(dotfiles_test_tmproot php-shim)
ACT_PKG=${PHP_SHIM_ACTIVATION_PKG:-}

if [ -z "$ACT_PKG" ]; then
  ACT_PKG=$(nix build --no-link --print-out-paths \
    "$ROOT#darwinConfigurations.mac.config.home-manager.users.bryanthw.home.activationPackage")
fi

[ -d "$ACT_PKG" ] || fail "activation package directory missing: $ACT_PKG"

SHIM_DIR="$ACT_PKG/home-files/.local/share/php-shims"
SHIM_BIN="$SHIM_DIR/php"
PROFILE_BIN="$ACT_PKG/home-path/bin/php"
ZSHENV_FILE="$ACT_PKG/home-files/.zshenv"
ZSHRC_FILE="$ACT_PKG/home-files/.zshrc"

make_fake_php() {
  local dir=$1 tag=$2
  mkdir -p "$dir"
  cat >"$dir/php" <<EOF
#!/bin/sh
printf '%s:' '$tag'
i=0
for arg in "\$@"; do
  if [ "\$i" -gt 0 ]; then
    printf '|'
  fi
  printf '%s' "\$arg"
  i=\$((i + 1))
done
printf '\n'
EOF
  chmod +x "$dir/php"
}

run_shim() {
  local workdir=$1 path_val=$2 stdout_file=$3 stderr_file=$4
  shift 4
  local rc=0
  (
    cd "$workdir"
    env -i \
      HOME="$ISOLATED_HOME" \
      XDG_DATA_HOME="$ISOLATED_XDG_DATA" \
      XDG_CONFIG_HOME="$ISOLATED_XDG_CONFIG" \
      PATH="$path_val" \
      "$SHIM_BIN" "$@" >"$stdout_file" 2>"$stderr_file"
  ) || rc=$?
  return "$rc"
}

test_activation_package_wiring() {
  [ -x "$PROFILE_BIN" ] || fail "home-path/bin/php is missing or not executable"
  [ -x "$SHIM_BIN" ] || fail "home-files/.local/share/php-shims/php is missing or not executable"
  [ "$(realpath "$SHIM_BIN")" = "$(realpath "$PROFILE_BIN")" ] \
    || fail "php-shims/php and home-path/bin/php do not resolve to the same target"

  local zshenv_content zshrc_content
  zshenv_content=$(cat "$ZSHENV_FILE")
  zshrc_content=$(cat "$ZSHRC_FILE")

  assert_contains "$zshenv_content" '$HOME/.local/share/php-shims' \
    ".zshenv does not add \$HOME/.local/share/php-shims to PATH"
  assert_contains "$zshrc_content" 'path=("$HOME/.local/share/php-shims" $path)' \
    ".zshrc does not prepend \$HOME/.local/share/php-shims to path"

  pass "activation package wiring: phpShim binary, stable symlink, .zshenv, and .zshrc are configured"
}

ISOLATED_HOME="$TMP_ROOT/home"
ISOLATED_XDG_DATA="$TMP_ROOT/xdg-data"
ISOLATED_XDG_CONFIG="$TMP_ROOT/xdg-config"
mkdir -p "$ISOLATED_HOME" "$ISOLATED_XDG_DATA" "$ISOLATED_XDG_CONFIG"

DIRENV_BIN="$ACT_PKG/home-path/bin/direnv"
if [ ! -x "$DIRENV_BIN" ]; then
  DIRENV_BIN=$(command -v direnv)
fi

PHP83_DIR="$TMP_ROOT/php83/bin"
PHP84_DIR="$TMP_ROOT/php84/bin"
PHP85_DIR="$TMP_ROOT/php85/bin"
make_fake_php "$PHP83_DIR" "php83"
make_fake_php "$PHP84_DIR" "php84"
make_fake_php "$PHP85_DIR" "php85"

PROJ83="$TMP_ROOT/proj83"
mkdir -p "$PROJ83/app/Http"
cat >"$PROJ83/.envrc" <<EOF
export PATH="$PHP83_DIR:\$PATH"
EOF
: >"$PROJ83/artisan"

env -i \
  HOME="$ISOLATED_HOME" \
  XDG_DATA_HOME="$ISOLATED_XDG_DATA" \
  XDG_CONFIG_HOME="$ISOLATED_XDG_CONFIG" \
  PATH="$(dirname "$DIRENV_BIN"):/usr/bin:/bin" \
  "$DIRENV_BIN" allow "$PROJ83" >/dev/null 2>&1

UNRELATED_DIR="$TMP_ROOT/unrelated"
mkdir -p "$UNRELATED_DIR"

PROJ_BLOCKED="$TMP_ROOT/proj-blocked"
mkdir -p "$PROJ_BLOCKED"
cat >"$PROJ_BLOCKED/.envrc" <<EOF
export PATH="$PHP84_DIR:\$PATH"
EOF

test_allowed_envrc_pwd() {
  local out_file="$TMP_ROOT/allowed.out" err_file="$TMP_ROOT/allowed.err"
  local gui_path="$SHIM_DIR"
  local shell_path="$SHIM_DIR:$PHP85_DIR:/usr/bin:/bin"
  local test_path

  for test_path in "$gui_path" "$shell_path"; do
    run_shim "$PROJ83" "$test_path" "$out_file" "$err_file" artisan "boost:mcp" "arg with space" \
      || fail "shim exited non-zero for allowed .envrc (PATH=$test_path)"
    [ "$(cat "$out_file")" = "php83:artisan|boost:mcp|arg with space" ] \
      || fail "unexpected stdout for allowed .envrc: $(cat "$out_file")"
    [ "$(wc -l <"$out_file" | tr -d ' ')" -eq 1 ] \
      || fail "extra lines printed to stdout for allowed .envrc"
    [ ! -s "$err_file" ] \
      || fail "unexpected stderr for allowed .envrc: $(cat "$err_file")"
  done

  pass "allowed .envrc in PWD resolves php@8.3 cleanly in both bare GUI PATH and shell PATH"
}

test_nested_subdirectory() {
  local out_file="$TMP_ROOT/nested.out" err_file="$TMP_ROOT/nested.err"
  run_shim "$PROJ83/app/Http" "$SHIM_DIR:$PHP85_DIR" "$out_file" "$err_file" artisan "boost:mcp" \
    || fail "shim exited non-zero from nested subdirectory"
  [ "$(cat "$out_file")" = "php83:artisan|boost:mcp" ] \
    || fail "nested subdirectory resolved wrong php: $(cat "$out_file")"
  [ ! -s "$err_file" ] \
    || fail "unexpected stderr from nested subdirectory: $(cat "$err_file")"

  pass "nested subdirectory walks up to ancestor .envrc and selects php@8.3"
}

test_absolute_script_arg_from_unrelated_pwd() {
  local out_file="$TMP_ROOT/script.out" err_file="$TMP_ROOT/script.err"

  run_shim "$UNRELATED_DIR" "$SHIM_DIR:$PHP85_DIR" "$out_file" "$err_file" \
    "$PROJ83/artisan" "boost:mcp" \
    || fail "direct script path invocation failed"
  [ "$(cat "$out_file")" = "php83:$PROJ83/artisan|boost:mcp" ] \
    || fail "direct script path resolved wrong php/args: $(cat "$out_file")"
  [ ! -s "$err_file" ] || fail "stderr non-empty for direct script path: $(cat "$err_file")"

  run_shim "$UNRELATED_DIR" "$SHIM_DIR:$PHP85_DIR" "$out_file" "$err_file" \
    -d "xdebug.mode=off" "$PROJ83/artisan" "boost:mcp" \
    || fail "-d option script path invocation failed"
  [ "$(cat "$out_file")" = "php83:-d|xdebug.mode=off|$PROJ83/artisan|boost:mcp" ] \
    || fail "-d option script path resolved wrong php/args: $(cat "$out_file")"
  [ ! -s "$err_file" ] || fail "stderr non-empty for -d script path: $(cat "$err_file")"

  run_shim "$UNRELATED_DIR" "$SHIM_DIR:$PHP85_DIR" "$out_file" "$err_file" \
    -f "$PROJ83/artisan" -- "boost:mcp" \
    || fail "-f option script path invocation failed"
  [ "$(cat "$out_file")" = "php83:-f|$PROJ83/artisan|--|boost:mcp" ] \
    || fail "-f option script path resolved wrong php/args: $(cat "$out_file")"
  [ ! -s "$err_file" ] || fail "stderr non-empty for -f script path: $(cat "$err_file")"

  pass "absolute script path lookup resolves ancestor .envrc across direct, -d, and -f/-- forms"
}

test_no_envrc_recursion_guard() {
  local out_file="$TMP_ROOT/norec.out" err_file="$TMP_ROOT/norec.err"
  local fake_dir_named_php="$TMP_ROOT/dir-with-php-dir"
  mkdir -p "$fake_dir_named_php/php"

  local path_with_aliases="$SHIM_DIR:$ACT_PKG/home-path/bin:$fake_dir_named_php:$PHP85_DIR"
  run_shim "$UNRELATED_DIR" "$path_with_aliases" "$out_file" "$err_file" artisan "boost:mcp" \
    || fail "no-.envrc fallback exited non-zero"
  [ "$(cat "$out_file")" = "php85:artisan|boost:mcp" ] \
    || fail "no-.envrc fallback did not skip aliases/dir and invoke default php: $(cat "$out_file")"
  [ ! -s "$err_file" ] || fail "unexpected stderr on no-.envrc fallback: $(cat "$err_file")"

  pass "no-.envrc fallback skips both shim aliases and a directory named php without recursion"
}

test_blocked_envrc_trust_check() {
  local out_file="$TMP_ROOT/blocked.out" err_file="$TMP_ROOT/blocked.err"
  local rc=0
  run_shim "$PROJ_BLOCKED" "$SHIM_DIR:$PHP85_DIR" "$out_file" "$err_file" artisan "boost:mcp" || rc=$?
  [ "$rc" -eq 0 ] || fail "blocked .envrc caused non-zero exit ($rc); stderr=$(cat "$err_file")"
  [ "$(cat "$out_file")" = "php85:artisan|boost:mcp" ] \
    || fail "blocked .envrc bypassed trust check or emitted extra stdout: $(cat "$out_file")"
  assert_contains "$(cat "$err_file")" "is blocked" \
    "blocked .envrc did not emit direnv blocked diagnostic on stderr"

  pass "blocked (unapproved) .envrc is not loaded and falls back to default PHP with zero stdout noise"
}

test_symlinked_project_dir() {
  local out_file="$TMP_ROOT/symlink.out" err_file="$TMP_ROOT/symlink.err"
  local symlink_proj="$TMP_ROOT/proj83-link"
  ln -sfn "$PROJ83" "$symlink_proj"

  run_shim "$symlink_proj" "$SHIM_DIR:$PHP85_DIR" "$out_file" "$err_file" artisan "boost:mcp" \
    || fail "shim exited non-zero from symlinked project dir"
  [ "$(cat "$out_file")" = "php83:artisan|boost:mcp" ] \
    || fail "symlinked project dir resolved wrong php: $(cat "$out_file")"
  [ ! -s "$err_file" ] \
    || fail "unexpected stderr from symlinked project dir: $(cat "$err_file")"

  pass "symlinked project dir canonicalizes to match direnv allow and selects php@8.3"
}

test_zsh_path_ordering() {
  local zsh_path
  zsh_path=$(env -i HOME="$ISOLATED_HOME" PATH="/usr/bin:/bin" zsh -fc '
    set -e
    # Extract the phpShims case block from .zshenv and simulate /etc/zshrc brew shellenv
    zshenv_block=$(awk '\''/^case ":\$PATH:" in/{buf=$0; keep=0; next} buf!=""{buf=buf "\n" $0; if ($0 ~ /php-shims/) keep=1; if (/^esac$/){if (keep) print buf; buf=""}}'\'' "$1")
    [ -n "$zshenv_block" ]
    eval "$zshenv_block"
    export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:$PATH"
    typeset -U path
    zshrc_line=$(grep -F "$3" "$2")
    [ -n "$zshrc_line" ]
    eval "$zshrc_line"
    printf "%s\n" "$PATH"
  ' zsh "$ZSHENV_FILE" "$ZSHRC_FILE" 'path=("$HOME/.local/share/php-shims" $path)')

  local shim_entry="$ISOLATED_HOME/.local/share/php-shims"
  assert_contains "$zsh_path" "$shim_entry" "zsh PATH missing $shim_entry: $zsh_path"

  local before_brew=${zsh_path%%/opt/homebrew/bin*}
  [ "$before_brew" != "$zsh_path" ] || fail "simulated /opt/homebrew/bin missing from zsh PATH: $zsh_path"
  assert_contains "$before_brew" "$shim_entry" \
    "php-shims was not placed strictly before /opt/homebrew/bin in zsh PATH: $zsh_path"

  local count
  count=$(printf '%s\n' "$zsh_path" | tr ':' '\n' | grep -Fxc "$shim_entry")
  [ "$count" -eq 1 ] || fail "php-shims appeared $count times instead of once in zsh PATH: $zsh_path"

  pass "zsh PATH ordering places \$HOME/.local/share/php-shims once and strictly before /opt/homebrew/bin"
}

test_activation_package_wiring
test_allowed_envrc_pwd
test_nested_subdirectory
test_absolute_script_arg_from_unrelated_pwd
test_no_envrc_recursion_guard
test_blocked_envrc_trust_check
test_symlinked_project_dir
test_zsh_path_ordering
