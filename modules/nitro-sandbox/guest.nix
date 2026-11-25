# Makes the system a Nitro Sandbox guest. A sandbox boots a kernel, an initrd
# and a command line, all three measured, and has no disk of its own, so the
# system comes from a read-only drive: the store of ../verity-store.nix, whose
# root hash the command line pins.
#
# `system.build.nitro-sandbox` holds what a parent's `services.nitro-sandbox`
# launches the guest with: the kernel, the initrd, the command line and the
# drive.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.image.repart.verityStore) partitionIds;
  storeVerityLabel = config.image.repart.partitions.${partitionIds.store-verity}.repartConfig.Label;
in
{
  imports = [
    ./guest-kernel.nix
    ../verity-store.nix
  ];

  boot.kernel.nitroSandboxGuest.enable = lib.mkDefault true;

  system.build.nitro-sandbox = {
    kernel = "${config.boot.kernelPackages.kernel}/${config.system.boot.loader.kernelFile}";
    initrd = "${config.system.build.initialRamdisk}/${config.system.boot.loader.initrdFile}";
    # The store partitions, without the ESP of the verity store's disk image.
    drives.store.path = "${config.system.build.intermediateImage}/${config.image.baseName}.raw";
    # The init it names is on the drive, so the parent needn't have it.
    cmdline =
      pkgs.runCommand "nitro-sandbox-cmdline"
        {
          nativeBuildInputs = [ pkgs.buildPackages.jq ];
          __structuredAttrs = true;
          unsafeDiscardReferences.out = true;
        }
        ''
          usrhash=$(jq -r '.[] | select(.label == "${storeVerityLabel}") | .roothash' \
            ${config.system.build.intermediateImage}/repart-output.json)
          echo -n "init=${config.system.build.toplevel}/init ${toString config.boot.kernelParams} usrhash=$usrhash" > $out
        '';
  };
}
