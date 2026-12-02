# Adds an ESP to the disk image of ./verity-store.nix, holding a single UKI
# at the path that firmware boots without a boot entry:
#
#   ESP    /EFI/BOOT/BOOT<arch>.EFI  kernel, initrd and a command line that
#                                    pins the root hash of the store
#
# The firmware measures the UKI into PCR4 before running it, so PCR4 commits to
# every byte of the system.
#
# Add it to a system as an image variant, `image.modules.<name> =
# ./single-uki.nix`, and build the disk image as `system.build.images.<name>`.
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
{
  imports = [ ./verity-store.nix ];

  image.repart = {
    verityStore.ukiPath = "/EFI/BOOT/BOOT${lib.toUpper pkgs.stdenv.hostPlatform.efiArch}.EFI";
    partitions.${config.image.repart.verityStore.partitionIds.esp}.repartConfig = {
      Type = "esp";
      Format = "vfat";
    };
  };

  # NixOS links the kernel and initrd into the system, and records them in its
  # bootspec, for a bootloader installer to copy to /boot. The UKI carries both
  # instead. nixos-init still reads the bootspec, which must name a kernel: the
  # UKI, where the firmware finds it.
  # TODO: talk to the NixOS folks about an option that keeps the boot files out
  # of the system, and about the kernel's device trees in an output of their
  # own.
  system.systemBuilderCommands = lib.mkAfter ''
    rm $out/kernel $out/initrd
  '';
  boot.bootspec.writer = lib.mkForce ''
    ${options.boot.bootspec.writer.default}
    ${lib.getExe pkgs.buildPackages.jq} --sort-keys --arg kernel ${lib.escapeShellArg config.image.repart.verityStore.ukiPath} \
      '."org.nixos.bootspec.v1" |= (.kernel = $kernel | del(.initrd))' \
      $out/boot.json > boot.json
    mv boot.json $out/boot.json
  '';
}
