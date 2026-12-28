{
  description = "Arian's computers";

  inputs = {
    unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    stable.url = "github:NixOS/nixpkgs/nixos-26.05";
    nixos-hardware.url = "github:NixOS/nixos-hardware";

    lanzaboote = {
      url = "github:nix-community/lanzaboote";
      inputs.nixpkgs.follows = "unstable";
    };
    cgroup-exporter = {
      url = "github:arianvp/cgroups-exporter";
      inputs.nixpkgs.follows = "unstable";
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "unstable";
    };
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "unstable";
    };
    nixbot = {
      url = "github:Mic92/nixbot";
      inputs.nixpkgs.follows = "unstable";
    };
    nix-grpc-store = {
      # Has to match the revision of Numtide's farm.
      url = "github:zimbatm/nix-grpc-store/237a7f234d4a2afe754c8c1e1057374a00a970b7";
      inputs.nixpkgs.follows = "unstable";
    };
    rex = {
      url = "https://pkgs.superlogical.com/rex/nix/snapshot.tar.gz";
      inputs.nixpkgs.follows = "unstable";
    };
  };

  outputs =
    {
      self,
      cgroup-exporter,
      home-manager,
      lanzaboote,
      nix-darwin,
      nixbot,
      nix-grpc-store,
      nixos-hardware,
      rex,
      unstable,
      ...
    }:
    let
      inherit (unstable.lib.modules) importApply;

      forSystems =
        systems: f: unstable.lib.genAttrs systems (system: f unstable.legacyPackages.${system});

      # Opt-in home-manager wiring, pre-applied so the hosts that want it need
      # only import it rather than name its inputs.
      homeManagerModule = importApply ./modules/nixos/home-manager.nix {
        inherit home-manager;
      };

      # Every host gets ./modules/nixos resp. ./modules/darwin; anything else it
      # needs it imports itself from its own configuration.nix. Modules that need
      # a flake input are `importApply`d with exactly that input, so nothing has
      # to take specialArgs or an open `inputs` bag.
      nixosSystem =
        host:
        unstable.lib.nixosSystem {
          modules = [
            (importApply ./modules/nixos { inherit cgroup-exporter; })
            host
          ];
        };

      darwinSystem =
        host:
        nix-darwin.lib.darwinSystem {
          modules = [
            (importApply ./modules/darwin { inherit home-manager; })
            host
          ];
        };

      # The examples, built for the platforms they run on.
      attestable-ami = forSystems [ "x86_64-linux" "aarch64-linux" ] (
        pkgs:
        import ./examples/attestable-ami {
          pkgs = pkgs.extend (import ./overlays/vm-tests.nix);
          inherit (unstable.lib) nixosSystem;
        }
      );
    in
    {
      overlays.spire = import ./overlays/spire.nix;

      devShells = forSystems [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ] (import ./devshells.nix);
      packages = unstable.lib.recursiveUpdate (forSystems [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ] (import ./packages)) (unstable.lib.mapAttrs (_: example: example.packages) attestable-ami);
      checks =
        unstable.lib.foldr unstable.lib.recursiveUpdate { } [
          (forSystems [ "x86_64-linux" "aarch64-linux" ] (import ./checks.nix))
          (unstable.lib.mapAttrs (_: example: example.checks) attestable-ami)
          {
            # Built on every PR so ./herculesCI.nix only has to evaluate the PR's toplevel.
            aarch64-linux.altra-toplevel = self.nixosConfigurations.altra.config.system.build.toplevel;
          }
        ];

      herculesCI = import ./herculesCI.nix { inherit self unstable nixbot; };

      nixosConfigurations = {
        framework = nixosSystem (
          importApply ./hosts/framework/configuration.nix {
            inherit
              nixos-hardware
              lanzaboote
              homeManagerModule
              ;
          }
        );
        utm = nixosSystem ./hosts/utm/configuration.nix;
        altra = nixosSystem (
          importApply ./hosts/altra/configuration.nix {
            inherit
              nixos-hardware
              homeManagerModule
              nix-grpc-store
              nixbot
              rex
              ;
          }
        );
        arianvp-me = nixosSystem ./hosts/arianvp.me/configuration.nix;
        minecraft = nixosSystem ./hosts/minecraft/configuration.nix;
      };

      darwinConfigurations = {
        "Arians-MacBook-Pro" = darwinSystem ./hosts/Arians-MacBook-Pro/configuration.nix;
        "Arians-Mac-mini" = darwinSystem ./hosts/Arians-Mac-mini/configuration.nix;
      };
    };
}
