# Puts the Nix store on its own partitions of the image.repart disk image, as
# erofs under dm-verity, and mounts it on /usr:
#
#   store-verity   dm-verity hash tree of the store
#   store          the Nix store as erofs
#
# The kernel command line carries the hash tree's root hash (`usrhash=`), as
# the UKI in `system.build.uki` does, so whatever measures the command line
# commits to every byte of the store, and a block that doesn't match the hash
# can't be read.
{ config, modulesPath, ... }:
{
  imports = [ "${modulesPath}/image/repart.nix" ];

  image.repart = {
    enable = true;
    verityStore.enable = true;

    # What the EROFS documentation suggests for small images: LZ4HC, which
    # decompresses fastest, in clusters of up to 64 KiB, with the tails of
    # files packed together and duplicate data stored once. Inodes and
    # directories are gathered in a metadata zone, so that looking up a path
    # reads blocks that lie together.
    partitions.${config.image.repart.verityStore.partitionIds.store}.repartConfig = {
      Compression = "lz4hc";
      CompressionLevel = 12;
    };
    mkfsOptions.erofs = [
      "-C65536"
      "-Ededupe,fragments,ztailpacking"
      "--MZ"
    ];
  };

  # Corrupted store blocks read as I/O errors by default. Stop the machine
  # instead of letting it run on with parts of the system missing.
  boot.kernelParams = [ "systemd.verity_usr_options=panic-on-corruption" ];

  # /usr is the read-only store, so nothing can create /usr/bin/env there, and
  # nixos-init fails the boot when it can't.
  environment.usrbinenv = null;
}
