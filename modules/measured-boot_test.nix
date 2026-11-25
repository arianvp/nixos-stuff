# Boots the disk image of ./single-uki.nix under OVMF with a software TPM, and
# checks that once systemd measured the "ready" boot phase, PCR 11 in both
# banks holds what `system.build.pcr11` predicts.
{ lib, ... }:
{
  name = "measured-boot";

  globalTimeout = 300;

  nodes.machine = {
    image.modules.single-uki.imports = [
      ./single-uki.nix
      ./measured-boot.nix
    ];

    system.image.id = "measured-boot";

    boot.loader.grub.enable = false;

    virtualisation = {
      directBoot.enable = false;
      useEFIBoot = true;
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
      import json
      import os
      import subprocess
      import tempfile

      with open("${image.passthru.config.system.build.pcr11}") as f:
          expected = json.load(f)

      disk = tempfile.NamedTemporaryFile()
      subprocess.run(
          ["${nodes.machine.virtualisation.qemu.package}/bin/qemu-img", "create",
           "-f", "qcow2", "-F", "raw", "-b", "${image}/${image.passthru.filePath}", disk.name],
          check=True,
      )
      os.environ["NIX_DISK_IMAGE"] = disk.name
      machine.start()
      machine.wait_for_unit("systemd-pcrphase.service", timeout=90)

      for bank in ("sha256", "sha384"):
          with subtest(f"PCR11 in the {bank} bank matches the prediction"):
              [prediction] = expected[bank]
              t.assertEqual(prediction["pcr"], 11)
              t.assertEqual(
                  machine.succeed(f"cat /sys/class/tpm/tpm0/pcr-{bank}/11", timeout=30).strip().lower(),
                  prediction["hash"].lower(),
              )
    '';
}
