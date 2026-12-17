# Boots the disk image of ./single-uki.nix under OVMF with a software TPM,
# without a boot entry, and checks that the firmware measured the UKI into PCR4.
#
# Then boots it again from a boot entry that passes a command line of its own,
# as whoever controls the UEFI variables could. Without Secure Boot,
# systemd-stub takes the command line from the boot entry over the one built
# into the UKI (GHSA-xrv8-2pf5-f3q7), so the system runs with it, but the stub
# measures it into PCR12, where a policy that binds PCR12 sees it.
{ lib, hostPkgs, ... }:
{
  name = "single-uki";

  globalTimeout = 300;

  extraPythonPackages = p: [
    p.pefile
    p.pyyaml
    p.virt-firmware
  ];

  nodes.machine = {
    image.modules.single-uki = ./single-uki.nix;

    system.image.id = "single-uki";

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
      inherit (image.passthru) config;
    in
    ''
      import base64
      import json
      import os
      import subprocess
      import tempfile

      import pefile
      import yaml
      from virt.firmware.efi import devpath, ucs16
      from virt.firmware.varstore import edk2
      from virt.peutils.pesign import pe_authenticode_hash

      raw = "${image}/${image.passthru.filePath}"
      uki = "${config.system.build.uki}/${config.system.boot.loader.ukiFile}"
      command_line = json.loads(subprocess.run(
          ["${hostPkgs.systemdUkify}/bin/ukify", "--json=short", "inspect", uki],
          check=True, capture_output=True, text=True,
      ).stdout)[".cmdline"]["text"]
      with open("${image}/repart-output.json") as f:
          esp = next(p for p in json.load(f) if p["type"] == "esp")

      disks = []

      # Boots from a throwaway copy-on-write copy of the raw disk image.
      def boot():
          disk = tempfile.NamedTemporaryFile()
          subprocess.run(
              ["${nodes.machine.virtualisation.qemu.package}/bin/qemu-img", "create",
               "-f", "qcow2", "-F", "raw", "-b", raw, disk.name],
              check=True,
          )
          disks.append(disk)
          os.environ["NIX_DISK_IMAGE"] = disk.name
          machine.start()
          machine.wait_for_unit("multi-user.target", timeout=90)

      def pcr(index):
          return machine.succeed(f"cat /sys/class/tpm/tpm0/pcr-sha256/{index}", timeout=30).strip().lower()

      boot()

      with subtest("The firmware measured the UKI into PCR4"):
          event_log = tempfile.NamedTemporaryFile()
          event_log.write(base64.b64decode(machine.succeed(
              "base64 -w0 /sys/kernel/security/tpm0/binary_bios_measurements", timeout=30
          )))
          event_log.flush()
          events = yaml.safe_load(subprocess.run(
              ["${hostPkgs.tpm2-tools}/bin/tpm2_eventlog", event_log.name],
              check=True, capture_output=True, text=True,
          ).stdout)
          applications = [
              d["Digest"].lower()
              for e in events["events"]
              if e["PCRIndex"] == 4 and e["EventType"] == "EV_EFI_BOOT_SERVICES_APPLICATION"
              for d in e["Digests"]
              if d["AlgorithmId"] == "sha256"
          ]
          t.assertIn(pe_authenticode_hash(pefile.PE(uki)).hex(), applications)
          t.assertEqual(f"{events['pcrs']['sha256'][4]:064x}", pcr(4))

      with subtest("The system runs with the command line built into the UKI"):
          t.assertEqual(
              machine.succeed("cat /proc/cmdline", timeout=30).split(), command_line.split()
          )
      pcr12 = pcr(12)

      machine.crash()

      # A boot entry, used for the next boot, that runs the UKI with its own
      # command line plus `injected`.
      gpt = devpath.DevicePathElem()
      gpt.set_gpt(esp["partno"] + 1, esp["offset"] // 512, esp["raw_size"] // 512, esp["uuid"])
      file = devpath.DevicePathElem()
      file.set_filepath("${config.image.repart.verityStore.ukiPath}".replace("/", "\\"))
      path = devpath.DevicePath()
      path.append(gpt)
      path.append(file)
      store = edk2.Edk2VarStore(str(machine.efi_vars_path))
      variables = store.get_varlist()
      entry = variables.add_boot_entry(
          "injected", path, bytes(ucs16.from_string(command_line + " injected"))
      )
      variables.set_boot_next(entry)
      store.write_varstore(str(machine.efi_vars_path), variables)

      boot()

      with subtest("The system runs with the injected command line"):
          t.assertEqual(
              machine.succeed("cat /proc/cmdline", timeout=30).split(),
              command_line.split() + ["injected"],
          )

      with subtest("PCR12 shows it"):
          t.assertNotEqual(pcr(12), pcr12)
    '';
}
