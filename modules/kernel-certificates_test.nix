# Boots the system's UKI through the firmware, and checks that the kernel in it
# trusts the certificates of the system's modules, an out-of-tree one among
# them, and the ones in `boot.kernel.certificates`, given as a file and as a
# derivation: its built-in keyring holds exactly those, and the modules load
# with their signatures verified. Also checks that the UKI carries a
# compressed kernel, which on arm64 is the EFI_ZBOOT image.
{
  name = "kernel-certificates";

  globalTimeout = 300;

  nodes.machine =
    { config, pkgs, ... }:
    {
      imports = [ ./kernel-certificates.nix ];

      boot.extraModulePackages = [ config.boot.kernelPackages.v4l2loopback ];

      boot.kernel.certificates = [
        ./kernel-certificates_test.der
        (pkgs.runCommand "certificate.der" { nativeBuildInputs = [ pkgs.openssl ]; } ''
          openssl req -x509 -newkey rsa:2048 -nodes -keyout /dev/null \
            -subj "/CN=kernel-certificates test generated" -outform DER -out $out
        '')
      ];

      environment.systemPackages = [ pkgs.keyutils ];

      virtualisation = {
        directBoot.enable = false;
        useEFIBoot = true;
        qemu.options = [ "-kernel ${config.system.build.uki}/${config.system.boot.loader.ukiFile}" ];
      };
    };

  testScript =
    { nodes, ... }:
    let
      inherit (nodes.machine.system) modulesTree;
      inherit (nodes.machine.boot.kernelPackages.kernel) modDirVersion;
      uki = "${nodes.machine.system.build.uki}/${nodes.machine.system.boot.loader.ukiFile}";
      # The magic of an EFI_ZBOOT image on arm64, and of a bzImage on x86, at
      # 0x202 in its setup header.
      compressed =
        if nodes.machine.nixpkgs.hostPlatform.isAarch64 then
          {
            offset = 4;
            magic = "zimg";
          }
        else
          {
            offset = 514;
            magic = "HdrS";
          };
    in
    ''
      def pe_section(path, name):
          with open(path, "rb") as f:
              pe = f.read()
          coff = int.from_bytes(pe[0x3C:0x40], "little") + 4
          sections = int.from_bytes(pe[coff + 2 : coff + 4], "little")
          table = coff + 20 + int.from_bytes(pe[coff + 16 : coff + 18], "little")
          for i in range(sections):
              header = pe[table + 40 * i : table + 40 * (i + 1)]
              if header[:8].rstrip(b"\0") == name:
                  size = int.from_bytes(header[16:20], "little")
                  offset = int.from_bytes(header[20:24], "little")
                  return pe[offset : offset + size]
          raise Exception(f"{path} has no {name} section")

      with subtest("The UKI carries a kernel that decompresses itself"):
          linux = pe_section("${uki}", b".linux")
          t.assertEqual(linux[${toString compressed.offset} : ${toString compressed.offset} + 4], b"${compressed.magic}")

      # modules.cer holds the DER encoded certificates one after the other.
      def count_certificates(path):
          with open(path, "rb") as f:
              der = f.read()
          count = 0
          offset = 0
          while offset < len(der):
              assert der[offset] == 0x30, f"no certificate at offset {offset}"
              length = der[offset + 1]
              offset += 2
              if length & 0x80:
                  size = length & 0x7F
                  length = int.from_bytes(der[offset : offset + size], "big")
                  offset += size
              offset += length
              count += 1
          return count

      module_certificates = count_certificates(
          "${modulesTree}/lib/modules/${modDirVersion}/modules.cer"
      )

      machine.wait_for_unit("multi-user.target", timeout=90)

      with subtest("The built-in keyring holds the certificates of the system's modules and boot.kernel.certificates"):
          keys = machine.succeed("keyctl list %:.builtin_trusted_keys", timeout=30)
          t.assertEqual(int(keys.split()[0]), module_certificates + 2)
          t.assertIn("kernel-certificates test file", keys)
          t.assertIn("kernel-certificates test generated", keys)

      with subtest("The system's modules load with verified signatures"):
          machine.succeed("modprobe v4l2loopback", timeout=30)
          t.assertEqual(machine.succeed("cat /sys/module/v4l2loopback/taint", timeout=30).strip(), "O")
          tainted = int(machine.succeed("cat /proc/sys/kernel/tainted", timeout=30))
          t.assertFalse(tainted & (1 << 13), "a module failed signature verification")
    '';
}
