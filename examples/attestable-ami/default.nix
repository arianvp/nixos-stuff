# The appliance for the platform of `pkgs`, the packages that build, upload and
# check it, and its tests: ./test.nix, and one for each protection in ./tests.
{ pkgs, nixosSystem }:
let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;

  appliance = nixosSystem {
    modules = [
      ./configuration.nix
      { nixpkgs.hostPlatform = system; }
    ];
  };

  inherit (appliance.config.system.build.images) attestable-ami;
  inherit (attestable-ami.passthru.config.system.build) pcrs;

  test =
    file:
    pkgs.testers.runNixOSTest {
      imports = [ file ];
      _module.args.appliance = appliance;
    };
  tests = lib.filterAttrs (name: _: name != "lib.nix") (builtins.readDir ./tests);
in
{
  inherit appliance;

  packages = {
    inherit attestable-ami;
    attestable-ami-pcrs = pcrs;
    attestable-ami-create-ami = pkgs.callPackage ./create-ami.nix { image = attestable-ami; };
  };

  checks = {
    attestable-ami-measured-boot = test ./test.nix;
  }
  // lib.mapAttrs' (
    name: _: lib.nameValuePair "attestable-ami-${lib.removeSuffix ".nix" name}" (test ./tests/${name})
  ) tests;
}
