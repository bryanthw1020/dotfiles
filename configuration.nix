{ user, ... }:

{
  # Determinate already manages the Nix daemon, so nix-darwin shouldn't.
  nix.enable = false;

  nixpkgs.config.allowUnfree = true;
  nixpkgs.hostPlatform = "aarch64-darwin"; # use x86_64-darwin for Intel CPU

  system.primaryUser = user;
  users.users.${user} = {
    home = "/Users/${user}";
  };
  system.stateVersion = 6;
  system.defaults = {
    NSGlobalDomain = {
      AppleInterfaceStyle = "Dark";
      KeyRepeat = 2;          # fast key repeat
      InitialKeyRepeat = 15;  # short delay before repeat
      _HIHideMenuBar = false; # always show the menu bar
      AppleShowAllExtensions = true;
    };
    dock.autohide = false;
    finder.FXPreferredViewStyle = "Nlsv";  # list view by default
    finder.CreateDesktop = false;          # clean desktop
    trackpad.Clicking = true;              # tap to click
  };
  # Installs the tailscale/tailscaled CLI plus a root launchd daemon,
  # replacing `brew install --formula tailscale` + `sudo brew services start
  # tailscale`. `sudo tailscale up` is still a one-time manual step after rebuild.
  services.tailscale.enable = true;

  nix-homebrew = {
    enable = true;
    autoMigrate = true;
    inherit user;
  };
  homebrew = {
    enable = true;
    onActivation.cleanup = "zap";  # remove anything not listed here
    onActivation.autoUpdate = true;
    onActivation.extraFlags = [ "--force" ];
    taps = [
      { name = "anomalyco/tap";       trusted = true; }
      { name = "kilo-org/tap";        trusted = true; }
      { name = "shivammathur/extensions"; trusted = true; }
      # Build-dep of the extension below; brew fails to resolve phpredis@8.5
      # without this tap even though it installs from a bottle.
      { name = "shivammathur/php";    trusted = true; }
      { name = "supabase/tap";        trusted = true; }
      { name = "teamookla/speedtest"; trusted = true; }
    ];
    brews = [
      "cocoapods"
      "composer"  # PHP dependency manager; not in mise's registry
      "ffmpeg"
      "gh"
      "ghidra"
      "go"
      "herdr"
      "kilo"
      "mole"
      "mysql-client"
      # Canonical JDK. Ghidra pulls openjdk@25 as its own dependency; it is
      # keg-only, so it never becomes the default `java`.
      "openjdk@21"
      "opencode"
      "pandoc"
      # Multiple PHP versions. All are keg-only, so they never fight over
      # /opt/homebrew/bin/php: `php` (8.5) stays the linked default, and
      # projects select another keg by prepending its bin dir to PATH with
      # direnv (see programs.direnv in home.nix).
      "php"  # prebuilt PHP; replaces Laravel Herd's bundled PHP
      "php@8.3"
      "php@8.4"
      # phpredis for each PHP version above. The @NN suffix must match that
      # version's minor or the extension fatals on load, so bump the default
      # and its extension together and add a new pair when adding a version.
      "shivammathur/extensions/phpredis@8.3"
      "shivammathur/extensions/phpredis@8.4"
      "shivammathur/extensions/phpredis@8.5"
      # Xdebug follows the same per-version pairing. Its formula drops
      # 20-xdebug.ini into that PHP's conf.d; tuning lives in home.nix.
      "shivammathur/extensions/xdebug@8.3"
      "shivammathur/extensions/xdebug@8.4"
      "shivammathur/extensions/xdebug@8.5"
      # PCOV follows the same per-version pairing for fast PHPUnit/Pest code
      # coverage without Xdebug overhead. home.nix enables it by default
      # (`99-php-coverage.ini`, pcov.enabled = 1) so ParaTest workers inherit
      # PCOV natively; `-d pcov.enabled=1` / `--passthru-php` are fallbacks
      # for environments where it is disabled.
      "shivammathur/extensions/pcov@8.3"
      "shivammathur/extensions/pcov@8.4"
      "shivammathur/extensions/pcov@8.5"
      "ripgrep"
      "railway"
      "speedtest"
      "stripe-cli"  # provides `stripe`; in homebrew-core, no tap needed
      "supabase"
      # iOS/Android tooling. Xcode itself is installed separately by xcodes
      # (see scripts/mobile-setup.sh); these are the surrounding CLI tools.
      "xcodes"
      "xcbeautify"
      "swiftlint"
      "swiftformat"
      "safe-chain"
    ];
    casks = [
      "wezterm"
      "visual-studio-code"  # official Microsoft build (MS Marketplace); ships the `code` CLI
      "claude-code"
      "antigravity-cli"  # `agy` terminal agent, shares the hub's agent engine
      "android-studio"
      # Google's android CLI (the sdkmanager replacement). SDK components
      # install into ANDROID_HOME, not here.
      "android-cli"
    ];
  };
}
