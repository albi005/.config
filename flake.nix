{
  description = "Albi's infra & NixOS config";

  inputs = {
    nixos-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixos-2505.url = "github:NixOS/nixpkgs/nixos-25.05";
    nixos-2511.url = "github:NixOS/nixpkgs/nixos-25.11";
    nixos-2605.url = "github:NixOS/nixpkgs/nixos-26.05";

    # checks for unsaved or uncommitted changes
    git-leave.url = "github:mrnossiom/git-leave";
    git-leave.inputs.nixpkgs.follows = "nixos-unstable";

    # Using Nix, configure stuff that goes into your /home.
    # Option search: https://home-manager-options.extranix.com/
    home-manager.url = "github:nix-community/home-manager/release-26.05";
    home-manager.inputs.nixpkgs.follows = "nixos-2605";

    # nix-based theming https://nix-community.github.io/stylix/installation.html#nixos
    stylix.url = "github:nix-community/stylix/release-26.05";
    stylix.inputs.nixpkgs.follows = "nixos-2605";

    nur.url = "github:nix-community/NUR";
    nur.inputs.nixpkgs.follows = "nixos-unstable";

    # nix-based neovim distro
    nvf.url = "github:NotAShelf/nvf";
    nvf.inputs.nixpkgs.follows = "nixos-unstable";

    # helix-editor language-server that sends wakatime (coding time tracker) heartbeats
    wakatime-ls.url = "github:mrnossiom/wakatime-ls";
    wakatime-ls.inputs.nixpkgs.follows = "nixos-unstable";

    # firefox fork
    zen-browser.url = "github:0xc000022070/zen-browser-flake";

    # chromium fork
    helium-browser.url = "github:schembriaiden/helium-browser-nix-flake";
    helium-browser.inputs.nixpkgs.follows = "nixos-unstable";

    # t3code, auto-updated to the latest non-prerelease
    nix-t3code.url = "github:limwa/nix-t3code";
    nix-t3code.inputs.nixpkgs.follows = "nixos-unstable";

    # fancy UI showing what's happening at boot instead of just boring logs
    bootvine.url = "git+https://codeberg.org/wvhulle/bootvine";
    bootvine.inputs.nixpkgs.follows = "nixos-unstable";

    # pull-based NixOS GitOps deployment daemon
    comin.url = "github:nlewo/comin";
    comin.inputs.nixpkgs.follows = "nixos-2605";

    # personal apps (once alb1.hu adds its own flake.nix, drop `flake = false`)
    alb1 = {
      url = "github:albi005/alb1.hu";
      flake = false;
    };

    commute-runner.url = "github:albi005/commute-runner";
    commute-runner.inputs.nixpkgs.follows = "nixos-2605";
  };

  outputs =
    inputs:
    let
      mkHost =
        hostname:
        inputs.nixos-2605.lib.nixosSystem rec {
          system = "x86_64-linux";
          modules = [

            # set up dependency injection for module parameters.
            # use "inputs", "nixos-unstable", "nixos-2505", etc. in a module's parameter object
            {
              _module.args = {
                inputs = inputs;
                nixos-unstable = import inputs.nixos-unstable {
                  system = system;
                  config = {
                    allowUnfree = true;
                    android_sdk.accept_license = true;
                    permittedInsecurePackages = [
                      # https://github.com/NixOS/nixpkgs/issues/590447
                      # https://youtrack.jetbrains.com/issue/RIDER-145928/
                      "rider-2026.2.4"
                    ];
                  };
                };
                nixos-2505 = import inputs.nixos-2505 {
                  system = system;
                  config = {
                    allowUnfree = true;
                    android_sdk.accept_license = true;
                  };
                };
                nixos-2511 = import inputs.nixos-2511 {
                  system = system;
                  config = {
                    allowUnfree = true;
                    android_sdk.accept_license = true;
                  };
                };
              };
            }

            # load module defitions
            inputs.home-manager.nixosModules.home-manager
            inputs.stylix.nixosModules.stylix
            inputs.nvf.nixosModules.default
            inputs.bootvine.nixosModules.default
            inputs.comin.nixosModules.comin

            # apply host-specific entry-point module
            ./hosts/${hostname}/configuration.nix
          ];
        };
    in
    let
      system = "x86_64-linux";
      pkgs2511 = import inputs.nixos-2511 {
        inherit system;
        config.allowUnfree = true;
      };
    in
    {
      packages.${system} = {
        modelsim = pkgs2511.callPackage ./pkgs/modelsim { };
        quartus-ii-13_1 = pkgs2511.callPackage ./pkgs/quartus-ii-13_1 { };
        kcl-language-server = pkgs2511.callPackage ./pkgs/kcl-language-server { };
      };

      nixosConfigurations = {
        iron = mkHost "iron";
        netherite = mkHost "netherite";
        redstone = mkHost "redstone";
        slime = mkHost "slime";
        water = mkHost "water";
      };
    };
}
