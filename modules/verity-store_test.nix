# Boots the system from the store partitions that ./verity-store.nix builds,
# with the kernel and initrd passed in directly and the root hash on the
# command line, then again with one byte of the store flipped on the disk.
{ lib, ... }:
{
  name = "verity-store";

  globalTimeout = 300;

  nodes.machine = {
    imports = [ ./verity-store.nix ];

    system.image.id = "verity-store";

    # nixos-init, which creates /usr/bin/env unless told not to.
    system.nixos-init.enable = true;
    system.etc.overlay.enable = true;
    services.userborn.enable = true;

    boot.loader.grub.enable = false;

    virtualisation = {
      mountHostNixStore = false;
      fileSystems = lib.mkVMOverride { };
    };
    fileSystems."/" = {
      fsType = "tmpfs";
      options = [ "mode=0755" ];
    };
  };

  testScript =
    { nodes, ... }:
    let
      inherit (nodes.machine.image.repart) partitions verityStore;
      image = nodes.machine.system.build.intermediateImage;
      label = partition: partitions.${verityStore.partitionIds.${partition}}.repartConfig.Label;
    in
    ''
      import json
      import os
      import shutil
      import subprocess
      import tempfile

      raw = "${image}/${nodes.machine.image.baseName}.raw"
      with open("${image}/repart-output.json") as f:
          repart = {p["label"]: p for p in json.load(f)}
      store = repart["${label "store"}"]
      roothash = repart["${label "store-verity"}"]["roothash"]

      disks = []

      # Boots from a throwaway copy-on-write copy of a raw disk image.
      def boot(image):
          disk = tempfile.NamedTemporaryFile()
          subprocess.run(
              ["${nodes.machine.virtualisation.qemu.package}/bin/qemu-img", "create",
               "-f", "qcow2", "-F", "raw", "-b", image, disk.name],
              check=True,
          )
          disks.append(disk)
          os.environ["NIX_DISK_IMAGE"] = disk.name
          os.environ["QEMU_KERNEL_PARAMS"] = f"usrhash={roothash}"
          machine.start()

      boot(raw)
      machine.wait_for_unit("multi-user.target", timeout=60)

      with subtest("The store is erofs on dm-verity"):
          t.assertEqual(
              machine.succeed(
                  "findmnt --noheadings --output FSTYPE,SOURCE /usr", timeout=30
              ).split(),
              ["erofs", "/dev/mapper/usr"],
          )
          t.assertEqual(
              machine.succeed(
                  "findmnt --first-only --noheadings --output SOURCE /nix/store", timeout=30
              ).strip(),
              "/dev/mapper/usr[/nix/store]",
          )

      with subtest("dm-verity checks the store against the root hash on the command line"):
          t.assertIn(
              f"usrhash={roothash}", machine.succeed("cat /proc/cmdline", timeout=30).split()
          )
          table = machine.succeed("dmsetup table --target verity usr", timeout=30).split()
          t.assertIn(roothash, table)
          t.assertIn("panic_on_corruption", table)

      machine.crash()

      # The erofs superblock, which mounting the store reads first.
      tampered = tempfile.NamedTemporaryFile()
      shutil.copyfile(raw, tampered.name)
      with open(tampered.name, "r+b") as f:
          f.seek(store["offset"] + 1024)
          byte = f.read(1)[0]
          f.seek(store["offset"] + 1024)
          f.write(bytes([byte ^ 0xFF]))

      boot(tampered.name)

      with subtest("dm-verity refuses a changed block"):
          machine.wait_for_console_text(r"verity: .*: data block \d+ is corrupted", timeout=60)

      with subtest("The kernel stops rather than go on"):
          machine.wait_for_console_text(
              r"Kernel panic - not syncing: dm-verity device corrupted", timeout=30
          )
    '';
}
