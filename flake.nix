{
  description = "dotfiles";

  inputs = {
    # Use `github:NixOS/nixpkgs/nixpkgs-26.05-darwin` to use Nixpkgs 26.05.
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";
    # Use `github:nix-darwin/nix-darwin/nix-darwin-26.05` to use Nixpkgs 26.05.
    nix-darwin.url = "github:nix-darwin/nix-darwin/nix-darwin-26.05";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";

    home-manager.url = "github:nix-community/home-manager/release-26.05";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    nix-homebrew.url = "github:zhaofengli/nix-homebrew";

    # Agent tooling built from source by their own nix flakes.
    # Pin by updating these inputs (`nix flake update treehouse no-mistakes pi llm-agents`).
    treehouse.url = "github:kunchenguid/treehouse";
    treehouse.inputs.nixpkgs.follows = "nixpkgs";

    no-mistakes.url = "github:kunchenguid/no-mistakes";
    no-mistakes.inputs.nixpkgs.follows = "nixpkgs";

    pi.url = "github:earendil-works/pi/stable";
    pi.inputs.nixpkgs.follows = "nixpkgs";
    pi.inputs.nixpkgs-darwin-x64.follows = "nixpkgs";

    # Packages herdr-core (`hc`). Keep its own nixpkgs (no `follows`) so it
    # retains zig_0_16 and hits cache.numtide.com instead of compiling from
    # source. Supports aarch64-darwin (Apple Silicon) and Linux.
    llm-agents.url = "github:numtide/llm-agents.nix";
  };

  outputs = inputs@{ self, nix-darwin, nix-homebrew, home-manager, treehouse, no-mistakes, pi, llm-agents, nixpkgs }:
    let
      # The one username line to change if this isn't your machine.
      # bootstrap.sh offers to rewrite this for you if your macOS username differs.
      user = "bryanthw";
    in
    {
      darwinConfigurations."mac" = nix-darwin.lib.darwinSystem {
        specialArgs = { inherit user; };
        modules = [
          ./configuration.nix
          nix-homebrew.darwinModules.nix-homebrew
          home-manager.darwinModules.home-manager
          {
            # Expose the agent tools as packages so home.nix can install them.
            nixpkgs.overlays = [
              (final: prev: {
                # Local derivation: nixpkgs does not package Strix.
                strix = prev.callPackage ./pkgs/strix.nix { };
                inherit (inputs.treehouse.packages.${final.stdenv.hostPlatform.system}) treehouse;
                inherit (inputs.no-mistakes.packages.${final.stdenv.hostPlatform.system}) no-mistakes;
                inherit (inputs.pi.packages.${final.stdenv.hostPlatform.system}) pi;
                inherit (inputs.llm-agents.packages.${final.stdenv.hostPlatform.system}) herdr-core;
              })
            ];
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.backupFileExtension = "backup";
            home-manager.extraSpecialArgs = { inherit user; };
            home-manager.users.${user} = import ./home.nix;
          }
        ];
      };
    };
}
