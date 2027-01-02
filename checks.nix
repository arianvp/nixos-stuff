{ home-manager }:
pkgs:
let
  pkgs' = pkgs.extend (
    pkgs.lib.composeManyExtensions [
      (import ./overlays/spire.nix)
      (import ./overlays/vm-tests.nix)
    ]
  );
  inherit (pkgs) lib;

  runTest =
    path:
    pkgs'.testers.runNixOSTest {
      imports = [
        (
          { config, ... }:
          {
            globalTimeout = lib.mkDefault 120;
            meta.timeout = lib.mkDefault (config.globalTimeout + 60);
            logLevel = lib.mkDefault "warning";
            node.specialArgs = { inherit home-manager; };
          }
        )
        path
      ];
    };

  # Recursively find all _test.nix files in a directory
  # Returns list of { name, path } attrs
  findTestsIn =
    baseDir: relPath:
    let
      fullPath = baseDir + relPath;
      entries = builtins.readDir fullPath;

      processEntry =
        name: type:
        let
          newRelPath = relPath + "/${name}";
        in
        if type == "directory" then
          findTestsIn baseDir newRelPath
        else if type == "regular" && lib.hasSuffix "_test.nix" name then
          let
            testPath = baseDir + newRelPath;
            # Import the test file to read its name attribute
            testConfig = import testPath;
            testName = testConfig.name or (lib.removeSuffix "_test.nix" (lib.removePrefix "/" newRelPath));
          in
          [
            {
              name = testName;
              path = testPath;
            }
          ]
        else
          [ ];
    in
    lib.flatten (lib.mapAttrsToList processEntry entries);

  # Find all module tests
  moduleTests = findTestsIn ./modules "";

  # Convert to attribute set of checks
  discoveredChecks = builtins.listToAttrs (
    map (test: {
      inherit (test) name;
      value = runTest test.path;
    }) moduleTests
  );

  nitroSandboxParent = discoveredChecks.nitro-sandbox.nodes.parent.config;

  # Slow builds that VM tests share, as jobs of their own so that a failure
  # shows up once, under its own name, rather than inside every test.
  sharedBuilds = {
    qemu-test = pkgs'.qemu_test;
    ovmf = pkgs'.OVMFFull;
    nitro-sandbox-parent-kernel = nitroSandboxParent.boot.kernelPackages.kernel;
    nitro-sandbox-guest-kernel = pkgs.runCommand "nitro-sandbox-guest-kernel" { } ''
      ln -s ${nitroSandboxParent.services.nitro-sandbox.kernel} $out
    '';
  };
in
# Merge manually defined tests with discovered module tests
sharedBuilds
// {
  spire-openbao = runTest ./tests/spire-openbao.nix;
  spire-http-challenge = runTest ./tests/spire-http-challenge.nix;
  bootloader = runTest ./modules/bootloader/test.nix;
  ovmf-tpm = runTest ./tests/ovmf-tpm.nix;
  qemu-lost-wakeup = runTest ./tests/qemu-lost-wakeup.nix;
}
// discoveredChecks
