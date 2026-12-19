{ config, pkgs, user, ... }:

let
  dotfiles = "${config.home.homeDirectory}/.dotfiles";
  # Homebrew prefix for this CPU. safe-chain's formula has no post-install
  # hook, so its zsh integration has to be sourced from the keg. The `opt`
  # symlink follows upgrades, unlike the copy that `safe-chain setup` drops
  # in ~/.safe-chain/scripts.
  brewPrefix = if pkgs.stdenv.hostPlatform.isAarch64 then "/opt/homebrew" else "/usr/local";
  # Xdebug settings installed into every Homebrew PHP keg (see
  # configuration.nix). Kept in its own file because the tap formula rewrites
  # *xdebug*.ini in each conf.d on install/upgrade, and named without
  # "xdebug" so it is not caught by that glob.
  phpXdebugIni = pkgs.writeText "php-xdebug.ini" ''
    [xdebug]
    ; yes makes breakpoints work with no trigger. Switch to trigger if CLI
    ; startup latency matters, then export XDEBUG_TRIGGER=1 to debug.
    xdebug.mode = debug,develop
    xdebug.start_with_request = trigger
    xdebug.client_host = 127.0.0.1
    xdebug.client_port = 9003
    xdebug.idekey = VSCODE
  '';
  # PCOV settings installed into every Homebrew PHP keg (see
  # configuration.nix). Kept in its own file and named without "pcov" so the
  # tap formula's *pcov*.ini rewrite on install/upgrade does not clobber it.
  # Enabled so ParaTest worker child processes inherit PCOV from this conf.d
  # file; `XDEBUG_MODE=off` still avoids Xdebug overhead on test runs.
  phpPcovIni = pkgs.writeText "php-coverage.ini" ''
    [pcov]
    pcov.enabled = 1
    pcov.exclude = "~vendor~"
  '';
  safeChainHook = "${brewPrefix}/opt/safe-chain/libexec/lib/node_modules/@aikidosec/safe-chain/src/shell-integration/startup-scripts/init-posix.sh";
  # mise owns Node version management (see programs.mise below). Non-interactive
  # shells do not source .zshrc, so expose mise's shims dir from .zshenv
  # (envExtra). The check keeps nested shells from stacking PATH entries.
  miseShims = ''
    case ":$PATH:" in
      *":$HOME/.local/share/mise/shims:"*) ;;
      *) export PATH="$HOME/.local/share/mise/shims:$PATH" ;;
    esac
  '';
  # Agent and other non-interactive processes never load .zshrc, so the zsh
  # functions from safe-chain's init hook cannot reach them. `safe-chain
  # setup-ci` writes executable shims here; putting this dir ahead of mise in
  # .zshenv makes every child shell inherit them. Order matters: this entry is
  # prepended after miseShims above so safe-chain wins, then each shim strips
  # its own dir before calling safe-chain so the real package manager resolves.
  safeChainShims = ''
    case ":$PATH:" in
      *":$HOME/.safe-chain/shims:"*) ;;
      *) export PATH="$HOME/.safe-chain/shims:$PATH" ;;
    esac
  '';
  # GUI/extension processes (VS Code server, kilo serve) don't source a shell
  # profile either, so mise's shims never reach them. The Nix profile bin dir is
  # on their PATH, so a shim here resolves mise's npx on demand. Not a second
  # Node: it just dispatches to whatever mise currently has installed.
  npxShim = pkgs.writeShellScriptBin "npx" ''
    mise_shims="$HOME/.local/share/mise/shims"
    export PATH="$mise_shims:$PATH"
    exec "$mise_shims/npx" "$@"
  '';
  # Non-interactive shells (agent bash tools, VS Code tasks, scripts) do not
  # source .zshrc, so `direnv hook zsh` never runs. Expose a dedicated
  # single-binary shim dir from .zshenv so `php` resolves the project's .envrc
  # keg without shifting precedence for any other Homebrew/Nix tool.
  phpShims = ''
    case ":$PATH:" in
      *":$HOME/.local/share/php-shims:"*) ;;
      *) export PATH="$HOME/.local/share/php-shims:$PATH" ;;
    esac
  '';
  phpShimDirenvConfig = pkgs.writeTextDir "direnv.toml" ''
    [global]
    log_filter = "^$"
    log_format = "-"
  '';
  # GUI/extension/MCP processes (VS Code, Kilo, OpenCode, Claude Code,
  # Antigravity) spawn `php artisan boost:mcp` without interactive zsh, so
  # `direnv hook zsh` never loads the project's `.envrc` PHP keg. This shim
  # checks for an ancestor `.envrc` (from $PWD, or from a script path arg
  # like `/path/to/app/artisan`), loads approved `.envrc` exports via
  # `direnv export bash` so `direnv allow` trust checks still apply (falling
  # back to default PHP if blocked), then execs the first real `php` on PATH
  # (falling back to Homebrew's default PHP when PATH lacks Homebrew).
  phpShim = pkgs.writeShellScriptBin "php" ''
    set -euo pipefail

    self="$(${pkgs.coreutils}/bin/realpath "''${BASH_SOURCE[0]}")"

    find_envrc_dir() {
      local dir
      dir="$(${pkgs.coreutils}/bin/realpath "$1")"
      while [ -n "$dir" ]; do
        if [ -f "$dir/.envrc" ]; then
          printf '%s\n' "$dir"
          return 0
        fi
        [ "$dir" = "/" ] && break
        dir="$(${pkgs.coreutils}/bin/dirname "$dir")"
      done
      return 1
    }

    find_script_arg() {
      local candidate_arg
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --)
            shift
            if [ "$#" -gt 0 ] && [ -f "$1" ]; then
              printf '%s\n' "$1"
              return 0
            fi
            return 1
            ;;
          -f)
            shift
            if [ "$#" -gt 0 ] && [ -f "$1" ]; then
              printf '%s\n' "$1"
              return 0
            fi
            return 1
            ;;
          -f?*)
            candidate_arg="''${1#-f}"
            if [ -f "$candidate_arg" ]; then
              printf '%s\n' "$candidate_arg"
              return 0
            fi
            return 1
            ;;
          -c|-d|-r|-B|-R|-F|-E|-S|-t|-z|--rf|--rc|--re|--rz|--ri)
            shift
            if [ "$#" -gt 0 ]; then shift; fi
            ;;
          -*)
            shift
            ;;
          *)
            if [ -f "$1" ]; then
              printf '%s\n' "$1"
              return 0
            fi
            return 1
            ;;
        esac
      done
      return 1
    }

    target_dir=""
    if target_dir="$(find_envrc_dir "$PWD")"; then
      :
    elif script_arg="$(find_script_arg "$@")"; then
      script_dir="$(${pkgs.coreutils}/bin/dirname "$(${pkgs.coreutils}/bin/realpath "$script_arg")")"
      target_dir="$(find_envrc_dir "$script_dir" || true)"
    fi

    if [ -n "$target_dir" ]; then
      direnv_cfg="''${DIRENV_CONFIG:-}"
      if [ -z "$direnv_cfg" ]; then
        if [ -n "''${XDG_CONFIG_HOME:-}" ]; then
          direnv_cfg="$XDG_CONFIG_HOME/direnv"
        elif [ -n "''${HOME:-}" ]; then
          direnv_cfg="$HOME/.config/direnv"
        fi
      fi
      if [ -z "$direnv_cfg" ] || [ ! -f "$direnv_cfg/direnv.toml" ]; then
        direnv_cfg="${phpShimDirenvConfig}"
      fi

      if env_exports="$(cd -P "$target_dir" && DIRENV_CONFIG="$direnv_cfg" ${pkgs.direnv}/bin/direnv export bash)"; then
        if [ -n "$env_exports" ]; then
          eval "$env_exports"
        fi
      fi
    fi

    IFS=: read -r -a path_dirs <<< "''${PATH-}"
    if [ "''${#path_dirs[@]}" -gt 0 ]; then
      for dir in "''${path_dirs[@]}"; do
        [ -n "$dir" ] || continue
        candidate="''${dir%/}/php"
        if [ -f "$candidate" ] && [ -x "$candidate" ]; then
          resolved="$(${pkgs.coreutils}/bin/realpath "$candidate" 2>/dev/null || true)"
          if [ -n "$resolved" ] && [ "$resolved" != "$self" ]; then
            exec "$candidate" "$@"
          fi
        fi
      done
    fi

    exec ${brewPrefix}/bin/php "$@"
  '';
  # Android SDK paths live here instead of home.sessionPath/sessionVariables.
  # Those are guarded by Home Manager's __HM_SESS_VARS_SOURCED marker, which a
  # long-lived VS Code server can inherit from a shell that started before a
  # rebuild. The stale marker then makes .zshenv skip the whole session-vars
  # file, so adb never reaches new terminals. Exporting in envExtra (also
  # .zshenv) is not gated by that marker; the case check keeps PATH deduped.
  androidSdk = ''
    export ANDROID_HOME="$HOME/Library/Android/sdk"
    case ":$PATH:" in
      *":$ANDROID_HOME/platform-tools:"*) ;;
      *) export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH" ;;
    esac
  '';
  # Homebrew's JDKs are keg-only, so pin the one JDK that Gradle/Flutter should
  # see. Kept in envExtra (not sessionVariables) so long-lived IDE servers do
  # not inherit a stale __HM_SESS_VARS_SOURCED marker and keep the wrong JDK.
  javaHome = ''
    export JAVA_HOME="/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"
  '';
  # strix persists every set env var verbatim into cli-config.json, and its
  # loader feeds stored values straight into typed fields without decoding
  # them. A string in the dict field llm.extra_headers therefore makes the
  # next run die with "Input should be a valid dictionary". Normalize the
  # stored headers before every invocation so no subcommand (scan, view,
  # --help) can load a bad file.
  strixConfigNormalizer = ''
    normalize_strix_config() {
      config="$HOME/.strix/cli-config.json"
      [ -f "$config" ] || return 0
      ${pkgs.jq}/bin/jq -e '(.env.LLM_EXTRA_HEADERS? | type) == "string"' \
        "$config" >/dev/null 2>&1 || return 0
      tmp="$(mktemp "$HOME/.strix/.cli-config.XXXXXX")" || return 0
      if ${pkgs.jq}/bin/jq '
        .env.LLM_EXTRA_HEADERS |= fromjson
      ' "$config" >"$tmp" 2>/dev/null; then
        chmod 600 "$tmp"
        mv "$tmp" "$config"
      else
        rm -f "$tmp"
      fi
      return 0
    }
  '';
  strixWrapped = pkgs.writeShellScriptBin "strix" ''
    set -uo pipefail
    ${strixConfigNormalizer}
    normalize_strix_config
    if [ "''${1-}" = view ]; then
      # PyInstaller's onefile launcher and the Python child share a process
      # group, so one Ctrl-C delivers SIGINT twice and can interrupt strix's
      # own shutdown print mid-render. Run the viewer in its own group and
      # forward the stop as a single SIGTERM.
      set -m
      ${pkgs.strix}/bin/strix "$@" &
      viewer=$!
      set +m
      stopped=0
      stop_viewer() {
        stopped=1
        kill -TERM "$viewer" 2>/dev/null || true
      }
      trap stop_viewer INT TERM HUP
      wait "$viewer"
      status=$?
      trap - INT TERM HUP
      if [ "$stopped" -eq 1 ]; then
        printf '\nViewer stopped.\n'
        exit 0
      fi
      exit "$status"
    fi
    exec ${pkgs.strix}/bin/strix "$@"
  '';
  # OpenCode Go requires an x-opencode-session header. Strix applies
  # LLM_EXTRA_HEADERS to every request but cannot mint a per-scan value, so
  # this wrapper creates a fresh id and delegates to the normalizing `strix`.
  # Use `strix-go` for OpenCode Go; plain `strix` still works with Kilo
  # Gateway.
  strixGo = pkgs.writeShellScriptBin "strix-go" ''
    set -uo pipefail
    session="ses_$(${pkgs.openssl}/bin/openssl rand -hex 16)"
    export LLM_EXTRA_HEADERS="$(${pkgs.jq}/bin/jq -cn --arg s "$session" \
      --arg ua "strix/${pkgs.strix.version}" \
      '{ "x-opencode-session": $s, "User-Agent": $ua }')"
    exec ${strixWrapped}/bin/strix "$@"
  '';
  # Reaps orphaned agent browser/MCP processes (PPID == 1) for the current
  # user and any recorded session temp server PIDs under /tmp/agent-procs-$uid.
  # Never targets active sessions (PPID != 1) or normal user browsers/servers.
  agentReapOrphans = pkgs.writeShellScriptBin "agent-reap-orphans" ''
    set -uo pipefail
    dry_run=0
    session=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --dry-run)
          dry_run=1
          shift
          ;;
        --session)
          shift
          if [ "$#" -gt 0 ]; then
            session="$1"
            shift
          fi
          ;;
        --session=*)
          session="''${1#--session=}"
          shift
          ;;
        *)
          shift
          ;;
      esac
    done

    if [ -n "$session" ]; then
      case "$session" in
        *[!A-Za-z0-9._-]*|.|..) session="" ;;
      esac
    fi

    uid="$(/usr/bin/id -u 2>/dev/null || printf '%s' "''${UID:-}")"
    [ -n "$uid" ] || exit 0
    self="$$"
    parent="$PPID"

    terminate_pid() {
      local pid="$1"
      local reason="$2"
      case "$pid" in
        ""|*[!0-9]*) return 0 ;;
      esac
      [ "$pid" -eq "$self" ] && return 0
      [ "$pid" -eq "$parent" ] && return 0
      /bin/ps -u "$uid" -p "$pid" >/dev/null 2>&1 || return 0
      if [ "$dry_run" -eq 1 ]; then
        printf '[dry-run] would terminate %s pid=%s\n' "$reason" "$pid"
        return 0
      fi
      /usr/bin/pkill -TERM -P "$pid" >/dev/null 2>&1 || true
      kill -TERM "$pid" >/dev/null 2>&1 || true
    }

    if [ -n "$session" ]; then
      proc_dir="/tmp/agent-procs-$uid"
      pidfile="$proc_dir/$session.pids"
      if [ -d "$proc_dir" ] && [ ! -L "$proc_dir" ] && [ -O "$proc_dir" ] && \
         [ -f "$pidfile" ] && [ ! -L "$pidfile" ] && [ -O "$pidfile" ]; then
        for pid in $(/usr/bin/awk '/^[[:space:]]*[0-9]+[[:space:]]*$/ { gsub(/[[:space:]]/, ""); print }' "$pidfile" 2>/dev/null); do
          terminate_pid "$pid" "session:$session"
        done
        if [ "$dry_run" -eq 0 ]; then
          /bin/rm -f "$pidfile" >/dev/null 2>&1 || true
        fi
      fi
    fi

    for pid in $(/bin/ps -u "$uid" -o pid=,ppid=,command= 2>/dev/null | \
      /usr/bin/awk '$2 == 1 && /Google Chrome for Testing|chrome-headless-shell|@playwright\/mcp|playwright\/driver/ { print $1 }'); do
      terminate_pid "$pid" "orphan"
    done

    exit 0
  '';
in

{
  home.username = user;
  home.homeDirectory = "/Users/${user}";
  home.stateVersion = "24.11";

  # Skip the generated `man home-configuration.nix` page. It renders the
  # nixpkgs `meta.maintainers` option, whose declaration site is a raw nixpkgs
  # store path; nixosOptionsDoc strips string context from that JSON, so
  # Determinate Nix warns about a dangling store reference on every rebuild.
  # The page is cosmetic, so dropping it keeps rebuilds quiet.
  manual.manpages.enable = false;
  home.packages = with pkgs; [
    # cli i use constantly
    ripgrep   # fast search
    fd        # fast find
    fzf       # fuzzy finder
    jq        # json on the command line
    lazygit
    neovim
    npxShim   # npx for GUI/extension processes; dispatches to mise's Node
    phpShim   # php for GUI/MCP/non-interactive processes; loads .envrc via direnv
    # agent tooling
    treehouse        # isolated git worktrees so parallel jobs can't collide
    no-mistakes      # review-and-test gate for PR work
    pi               # terminal coding agent; flake pins the upstream release
    herdr-core       # headless persistent terminal runtime (`hc`) for remote herdr-app clients
    strixWrapped     # AI pentest agent; normalizes its settings before every run
    strixGo          # strix wrapper that mints a fresh OpenCode Go session per scan
    agentReapOrphans # reaps orphaned headless Chrome/MCP and temp agent procs
    # Flutter/Dart development. `flutter` bundles a matching Dart SDK, so it
    # provides both `flutter` and `dart`; do not also add `dart` here or the two
    # packages collide on bin/dart in the profile.
    flutter
    # .NET SDK 10. The versioned nixpkgs attribute keeps `dotnet` on the 10.x
    # line; the unversioned Homebrew cask would jump to 11 at its release.
    dotnet-sdk_10
    # VS Code is the official Microsoft build, installed via the Homebrew cask
    # in configuration.nix (MS Marketplace). It is not managed here on purpose:
    # nixpkgs only ships Code - OSS, and a second install would duplicate `code`.
    # the font everything renders in
    nerd-fonts.hack
  ];
  fonts.fontconfig.enable = true;
  home.sessionVariables = {
    EDITOR = "nvim";
    # Herdr and other launchd/GUI-launched processes inherit a C locale. zsh
    # then counts Starship's prompt glyph as 3 columns, which makes redraws
    # duplicate command text. A UTF-8 locale makes the width 1.
    LANG = "en_US.UTF-8";
  };

  programs.zsh = {
    enable = true;
    autosuggestion.enable = true;      # ghost text from history
    syntaxHighlighting.enable = true;  # commands turn green when valid
    envExtra = miseShims + safeChainShims + phpShims + androidSdk + javaHome;
    initContent = ''
      # Keep the direnv-aware php shim ahead of /opt/homebrew/bin/php, which
      # /etc/zshrc's `brew shellenv` prepends. Assign via `path=(...)` instead
      # of scalar `export PATH=...` so `typeset -U path` deduplicates the
      # earlier .zshenv entry while keeping the leading shim entry first.
      # Interactive `direnv hook zsh` runs later on precmd/chpwd and prepends
      # the project's PHP keg ahead of this shim.
      path=("$HOME/.local/share/php-shims" $path)
      bindkey '^f' autosuggest-accept
      # Wrap npm, npx, pip, etc. as zsh functions (see configuration.nix brews).
      # Home Manager owns .zshrc as a read-only store symlink, so the source
      # line that `safe-chain setup` would append has to live here instead.
      # Guarded so a machine without the formula still gets a working shell.
      [ -f ${safeChainHook} ] && source ${safeChainHook}
    '';
    shellAliases = {
      ".." = "cd ..";
      add = "git add .";
      push = "git push";
      pull = "git pull";
      m = "git switch main";
      cc = "claude --dangerously-skip-permissions";
      co = "codex --full-auto";
      kc = "kilo --auto";
    };
  };

  # The shims referenced by safeChainShims are generated artifacts, not managed
  # files. Regenerate them on every activation so they track the installed
  # safe-chain version. Homebrew activation runs before this, so the binary is
  # present; a failure warns instead of aborting the switch, since the
  # interactive zsh hook above still protects terminals.
  home.activation.safeChainShims = config.lib.dag.entryAfter [ "writeBoundary" ] ''
    if [ -x ${brewPrefix}/bin/safe-chain ]; then
      ${brewPrefix}/bin/safe-chain setup-ci >/dev/null ||
        echo "warning: safe-chain setup-ci failed; agent shims may be stale" >&2
    fi
  '';

  # Xdebug tuning for every installed Homebrew PHP keg. The glob skips absent
  # versions, so adding a keg needs no change here.
  home.activation.phpXdebug = config.lib.dag.entryAfter [ "writeBoundary" ] ''
    for confDir in ${brewPrefix}/etc/php/*/conf.d; do
      [ -d "$confDir" ] || continue
      install -m 0644 ${phpXdebugIni} "$confDir/99-php-debug.ini"
    done
  '';
  # PCOV tuning for every installed Homebrew PHP keg (mirrors phpXdebug above).
  home.activation.phpPcov = config.lib.dag.entryAfter [ "writeBoundary" ] ''
    for confDir in ${brewPrefix}/etc/php/*/conf.d; do
      [ -d "$confDir" ] || continue
      install -m 0644 ${phpPcovIni} "$confDir/99-php-coverage.ini"
    done
  '';

  # Node version manager (replaces Laravel Herd's bundled nvm). The global
  # default is pinned here; per-project versions come from a repo's .mise.toml
  # or .nvmrc. PHP and composer stay on Homebrew, not mise: mise builds PHP from
  # source, while Homebrew ships keg-only bottles per version. Projects pick a
  # PHP keg through direnv instead (see below).
  programs.mise = {
    enable = true;
    enableZshIntegration = true;
    globalConfig.tools = {
      node = "22";
      # Java is deliberately not managed by mise: Homebrew's openjdk@21 is the
      # single JDK (see JAVA_HOME below). Temurin here would install a second
      # distribution and race the brew one for JAVA_HOME.
      # firebase-tools comes from mise's npm backend, not the brew `firebase-cli`
      # formula: that formula hardcodes its shebang to Homebrew's own node, so it
      # ignored mise entirely. Installed here it runs on mise's node.
      "npm:firebase-tools" = "latest";
    };
  };

  # Per-project environment switching. PHP versions are keg-only Homebrew
  # formulae (see configuration.nix); a project selects one in its .envrc:
  #   export PATH="/opt/homebrew/opt/php@8.3/bin:$PATH"
  # then `direnv allow`. The hook is silent so loading adds no prompt noise.
  programs.direnv = {
    enable = true;
    enableZshIntegration = true;
    silent = true;
  };

  programs.starship = {
    enable = true;
    settings = {
      add_newline = false;
      format = "$directory$git_branch$git_status$cmd_duration$line_break$character";
      character = {
        success_symbol = "[❯](purple)";
        error_symbol = "[❯](red)";
      };
      cmd_duration.format = "[$duration]($style) ";
    };
  };

  # Local embedding backend for Kilo codebase indexing. nixpkgs ships a
  # prebuilt aarch64-darwin binary, so it is managed here rather than via a
  # Homebrew formula (which `brew cleanup = "zap"` would remove anyway).
  services.ollama = {
    enable = true;
    host = "127.0.0.1";
    port = 11434;
  };

  # Stable single-binary shim dir so long-lived processes (VS Code, MCP hosts)
  # keep resolving the current php shim across rebuilds.
  home.file.".local/share/php-shims/php".source = "${phpShim}/bin/php";

  # Edit-in-place: the real file stays in my repo, ~/.config just points at it.
  home.file.".config/wezterm".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.config/wezterm";
  home.file.".config/nvim".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.config/nvim";
  home.file.".config/herdr".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.config/herdr";
  home.file.".config/opencode/opencode.json".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.config/opencode/opencode.json";
  home.file.".config/kilo/kilo.jsonc".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.config/kilo/kilo.jsonc";
  home.file.".config/kilo/agent".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.config/kilo/agent";
  # TUI plugins are a separate config surface from kilo.jsonc; tui.json lists
  # them explicitly (there is no directory auto-discovery).
  home.file.".config/kilo/tui.json".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.config/kilo/tui.json";
  home.file.".config/kilo/tui-plugins".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.config/kilo/tui-plugins";
  # Server plugins under ~/.config/kilo/plugins are auto-discovered by Kilo CLI
  # (do not also list them in kilo.jsonc's "plugin" array or they load twice).
  home.file.".config/kilo/plugins".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.config/kilo/plugins";
  home.file.".claude/settings.json".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.claude/settings.json";

  # Agent rules
  home.file.".agents/rules".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/rules";
  home.file.".codebuddy/rules".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/rules";
  home.file.".kilo/rules".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/rules";

  # Skills load on demand: only name and description sit in context until needed.
  home.file.".agents/skills/persist-artifacts".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/persist-artifacts";
  home.file.".claude/skills/persist-artifacts".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/persist-artifacts";
  home.file.".gemini/config/skills/persist-artifacts".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/persist-artifacts";
  home.file.".gemini/antigravity-cli/skills/persist-artifacts".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/persist-artifacts";
  # Kilo Code skills (auto-discovered from ~/.agents/skills/* per kilo.jsonc).
  home.file.".agents/skills/in-your-own-words".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/in-your-own-words";
  home.file.".agents/skills/technical-writing".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/technical-writing";
  home.file.".agents/skills/unslop".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/unslop";
  home.file.".agents/skills/correct".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/correct";
  home.file.".agents/skills/create-verification-skill".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/create-verification-skill";
  home.file.".agents/skills/maintain-verification-skill".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/maintain-verification-skill";
  home.file.".agents/skills/blast-radius".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/blast-radius";
  home.file.".agents/skills/typescript-best-practices".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/typescript-best-practices";
  home.file.".agents/skills/benchmark-checklist".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.agents/skills/benchmark-checklist";

  # Keep Pi's credential and runtime state local by linking only authored files and directories.
  home.file.".pi/agent/themes".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.pi/agent/themes";
  home.file.".pi/agent/extensions".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.pi/agent/extensions";
  home.file.".pi/agent/models.json".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.pi/agent/models.json";
  home.file.".pi/agent/settings.json".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.pi/agent/settings.json";

  # Antigravity specific
  home.file.".gemini/config/config.json".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.gemini/config/config.json";
  home.file.".gemini/config/mcp_config.json".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.gemini/config/mcp_config.json";
  home.file.".gemini/antigravity-cli/settings.json".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.gemini/antigravity-cli/settings.json";
  home.file.".gemini/config/agents".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/.gemini/config/agents";

  # AGENTS.md setup
  home.file.".claude/CLAUDE.md".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/AGENTS.md";
  home.file.".codex/AGENTS.md".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/AGENTS.md";
  home.file.".gemini/GEMINI.md".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/AGENTS.md";
  home.file.".config/opencode/AGENTS.md".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/AGENTS.md";
  home.file.".config/kilo/AGENTS.md".source =
    config.lib.file.mkOutOfStoreSymlink "${dotfiles}/home/AGENTS.md";
}
