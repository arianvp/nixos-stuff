# Adds a boot entry for the image's UKI that passes a command line of its own,
# as whoever controls an instance's UEFI variables could, and checks that the
# system runs with it but that PCR12 shows it. Without Secure Boot, systemd-stub
# takes the command line from the boot entry over the one built into the UKI
# (GHSA-xrv8-2pf5-f3q7), and measures it into PCR12, so a key policy that binds
# PCR12 refuses such a boot.
{
  appliance,
  hostPkgs,
  ...
}:
let
  t = import ./lib.nix { inherit appliance; };
  # Both machines boot this image; only the boot entry differs.
  image = t.image [
    (
      { pkgs, ... }:
      t.attempt "show-command-line" "Print the kernel command line"
        "${pkgs.coreutils}/bin/cat /proc/cmdline"
    )
  ];
  inherit (image.passthru.config.image.repart) partitions verityStore;
  espLabel = partitions.${verityStore.partitionIds.esp}.repartConfig.Label or "esp";

  # OVMF's variables with a boot entry, used for the next boot, that runs the
  # UKI with its own command line plus `injected`.
  variables =
    hostPkgs.runCommand "injected-command-line-vars.fd"
      {
        nativeBuildInputs = [
          hostPkgs.mtools
          (hostPkgs.python3.withPackages (ps: [
            ps.pefile
            ps.virt-firmware
          ]))
        ];
      }
      ''
        python3 - <<'EOF'
        import json
        import os
        import subprocess

        import pefile
        from virt.firmware.efi import devpath, ucs16
        from virt.firmware.varstore import edk2

        image = "${t.path image}"
        uki_path = "${verityStore.ukiPath}"
        with open("${image}/repart-output.json") as f:
            esp = next(p for p in json.load(f) if p["label"] == "${espLabel}")

        subprocess.run(
            ["mcopy", "-i", f"{image}@@{esp['offset']}", "::" + uki_path, "uki.efi"],
            check=True,
        )
        uki = pefile.PE("uki.efi")
        section = next(s for s in uki.sections if s.Name.rstrip(b"\0") == b".cmdline")
        command_line = section.get_data()[: section.Misc_VirtualSize].rstrip(b"\0").decode()

        gpt = devpath.DevicePathElem()
        gpt.set_gpt(esp["partno"] + 1, esp["offset"] // 512, esp["raw_size"] // 512, esp["uuid"])
        file = devpath.DevicePathElem()
        file.set_filepath(uki_path.replace("/", "\\"))
        path = devpath.DevicePath()
        path.append(gpt)
        path.append(file)

        store = edk2.Edk2VarStore("${hostPkgs.OVMF.variables}")
        variables = store.get_varlist()
        index = variables.add_boot_entry(
            "injected", path, bytes(ucs16.from_string(command_line + " injected"))
        )
        variables.set_boot_next(index)
        store.write_varstore(os.environ["out"], variables)
        EOF
      '';
in
{
  name = "attestable-ami-injected-command-line";

  globalTimeout = 300;

  nodes = {
    machine = t.node;
    injected = {
      imports = [ t.node ];
      virtualisation.efi.variables = variables;
    };
  };

  testScript =
    { nodes, ... }:
    ''
      ${t.bootScript nodes.machine.virtualisation.qemu.package}

      boot(machine, "${t.path image}")
      boot(injected, "${t.path image}")

      pcr12 = r"pcr-sha384/12:(\w+)"
      def pcr12_of(console):
          match = re.search(pcr12, console)
          assert match
          return match[1]

      expected = pcr12_of(wait_for_console_texts(machine, pcr12))

      with subtest("The system runs with the injected command line"):
          console = wait_for_console_texts(injected, r"cat\[\d+\]: .* injected\s*$", pcr12)
          assert not re.search(r"injected\s*$", machine.get_console_log(), re.MULTILINE)

      with subtest("PCR12 shows it"):
          measured = pcr12_of(console)
          assert measured != expected, f"PCR12 is {measured} either way"
    '';
}
