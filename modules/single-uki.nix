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
}
