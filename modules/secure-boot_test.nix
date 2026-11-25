# Boots the disk image of ./single-uki.nix under OVMF with the Secure Boot
# variables of ./secure-boot.nix, and checks that Secure Boot is on and the
# system comes up. Then boots, with the same variables, an image whose UKI
# differs in nothing but its command line, and checks that the firmware
# refuses it.
{ lib, ... }:
let
  variant = extra: {
    imports = [
      ./single-uki.nix
      ./secure-boot.nix
    ]
    ++ extra;
  };
in
{
  name = "secure-boot";

  globalTimeout = 300;

  nodes.machine =
    { config, ... }:
    {
      image.modules = {
        single-uki = variant [ ];
        tampered = variant [ { boot.kernelParams = [ "tampered" ]; } ];
      };

      system.image.id = "secure-boot";

      boot.loader.grub.enable = false;

      virtualisation = {
        directBoot.enable = false;
        useEFIBoot = true;
        mountHostNixStore = false;
        efi.variables =
          config.system.build.images.single-uki.passthru.config.system.build.ovmfSecureBootVariables;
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
      inherit (nodes.machine.system.build) images;
    in
    ''
      import os
      import subprocess
      import tempfile

      disks = []

      # Boots from a throwaway copy-on-write copy of a raw disk image.
      def start(image):
          disk = tempfile.NamedTemporaryFile()
          subprocess.run(
              ["${nodes.machine.virtualisation.qemu.package}/bin/qemu-img", "create",
               "-f", "qcow2", "-F", "raw", "-b", image, disk.name],
              check=True,
          )
          disks.append(disk)
          os.environ["NIX_DISK_IMAGE"] = disk.name
          machine.start()

      start("${images.single-uki}/${images.single-uki.passthru.filePath}")
      machine.wait_for_unit("multi-user.target", timeout=90)

      with subtest("Secure Boot is on"):
          # The variable's attributes, then its value.
          t.assertEqual(
              machine.succeed(
                  "od -An -tx1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c",
                  timeout=30,
              ).split()[-1],
              "01",
          )

      machine.crash()

      with subtest("The firmware refuses a UKI with another command line"):
          start("${images.tampered}/${images.tampered.passthru.filePath}")
          machine.wait_for_console_text("Access Denied", timeout=60)
    '';
}
