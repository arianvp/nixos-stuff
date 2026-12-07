{
  description = "An attestable EC2 AMI whose NitroTPM measurements are known at build time";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable-small";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      forAllSystems = lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
      ];
    in
    {
      legacyPackages = forAllSystems (system: {
        appliance = lib.nixosSystem {
          modules = [
            ./configuration.nix
            { nixpkgs.hostPlatform = system; }
          ];
        };
      });

      packages = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          inherit (self.legacyPackages.${system}) appliance;
          inherit (appliance.config.system.build.images) attestable-ami;
        in
        {
          default = attestable-ami;
          inherit (attestable-ami.passthru.config.system.build) pcrs;
          create-ami = pkgs.callPackage ./create-ami.nix { image = attestable-ami; };
          predict-pcr12 = pkgs.callPackage ./predict-pcr12.nix {
            inherit (attestable-ami.passthru.config.system.build) pcrs;
          };
          e2e = pkgs.callPackage ./e2e.nix {
            inherit appliance;
            inherit (self.packages.${system}) predict-pcr12;
          };
        }
      );

      checks = forAllSystems (system: {
        measured-boot = nixpkgs.legacyPackages.${system}.testers.runNixOSTest {
          imports = [ ./test.nix ];
          _module.args = {
            inherit (self.legacyPackages.${system}) appliance;
            inherit (self.packages.${system}) predict-pcr12;
          };
        };
      });
    };
}
