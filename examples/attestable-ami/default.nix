# The appliance for the platform of `pkgs`, the packages that build, upload and
# check it, and its tests.
{ pkgs, nixosSystem }:
let
  inherit (pkgs.stdenv.hostPlatform) system;

  appliance = nixosSystem {
    modules = [
      ./configuration.nix
      {
        nixpkgs.hostPlatform = system;
        _module.args.guest = nixosSystem {
          modules = [
            ./sandbox.nix
            { nixpkgs.hostPlatform = system; }
          ];
        };
      }
    ];
  };

  inherit (appliance.config.system.build.images) attestable-ami;
  inherit (attestable-ami.passthru.config.system.build) pcrs predict-pcr12;

  test =
    file:
    pkgs.testers.runNixOSTest {
      imports = [ file ];
      _module.args = { inherit appliance; };
    };
in
{
  packages = {
    inherit attestable-ami;
    attestable-ami-pcrs = pcrs;
    attestable-ami-create-ami = pkgs.callPackage ./create-ami.nix { image = attestable-ami; };
    attestable-ami-predict-pcr12 = predict-pcr12;
  };

  checks = {
    attestable-ami-measured-boot = test ./tests/measured-boot.nix;
    attestable-ami-user-data = test ./tests/user-data.nix;
    attestable-ami-sandbox = test ./tests/sandbox.nix;
  };
}
