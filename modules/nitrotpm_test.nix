# Boots the disk image of ./single-uki.nix under OVMF with a software TPM, and
# checks that the PCRs of the SHA-384 bank, which is the bank NitroTPM uses,
# are the ones `system.build.pcrs` predicts once the initrd has measured the
# os-separator. The firmware leaves PCR 12 alone, so it holds just that event.
# With ./measured-boot.nix, PCR 11 is checked too, once systemd measured the
# "ready" boot phase. Secure Boot is on with the variables of ./secure-boot.nix,
# which PCR 7 covers.
{ lib, ... }:
{
  name = "nitrotpm";

  globalTimeout = 300;

  nodes.machine =
    { config, ... }:
    {
      image.modules.single-uki.imports = [
        ./single-uki.nix
        ./measured-boot.nix
        ./secure-boot.nix
        ./nitrotpm.nix
      ];

      system.image.id = "nitrotpm";

      boot.loader.grub.enable = false;

      virtualisation = {
        directBoot.enable = false;
        useEFIBoot = true;
        efi.variables =
          config.system.build.images.single-uki.passthru.config.system.build.ovmfSecureBootVariables;
        tpm.enable = true;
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
      image = nodes.machine.system.build.images.single-uki;
    in
    ''
      import hashlib
      import json
      import os
      import subprocess
      import tempfile

      with open("${image.passthru.config.system.build.pcrs}") as f:
          expected = json.load(f)["Measurements"]
      t.assertEqual(expected.pop("HashAlgorithm"), "SHA384")
      t.assertIn("PCR11", expected)

      with subtest("PCR12 holds the os-separator"):
          t.assertEqual(
              expected["PCR12"].lower(),
              hashlib.sha384(bytes(48) + hashlib.sha384(b"os-separator").digest()).hexdigest(),
          )

      disk = tempfile.NamedTemporaryFile()
      subprocess.run(
          ["${nodes.machine.virtualisation.qemu.package}/bin/qemu-img", "create",
           "-f", "qcow2", "-F", "raw", "-b", "${image}/${image.passthru.filePath}", disk.name],
          check=True,
      )
      os.environ["NIX_DISK_IMAGE"] = disk.name
      machine.start()
      machine.wait_for_unit("multi-user.target", timeout=90)
      machine.wait_for_unit("systemd-pcrphase.service", timeout=30)

      for name, digest in expected.items():
          with subtest(f"{name} matches the prediction"):
              t.assertEqual(
                  machine.succeed(
                      f"cat /sys/class/tpm/tpm0/pcr-sha384/{name.removeprefix('PCR')}", timeout=30
                  ).strip().lower(),
                  digest.lower(),
              )
    '';
}
