# Boots the UKI of ./ipe.nix through the firmware, from the store partitions
# of ./verity-store.nix, and checks that the policy is enforced, that not even
# root can switch it off, that a copy of a store binary runs neither by itself
# nor through the store's dynamic loader, which still runs the original, and
# that a kernel module loads from the store but not from a copy.
{ lib, ... }:
{
  name = "ipe";

  globalTimeout = 300;

  nodes.machine =
    { config, pkgs, ... }:
    {
      imports = [ ./ipe.nix ];

      system.image.id = "ipe";

      boot.loader.grub.enable = false;

      environment.systemPackages = [ pkgs.hello ];

      virtualisation = {
        mountHostNixStore = false;
        fileSystems = lib.mkVMOverride { };
        directBoot.enable = false;
        useEFIBoot = true;
        qemu.options = [ "-kernel ${config.system.build.uki}/${config.system.boot.loader.ukiFile}" ];
      };
      fileSystems."/" = {
        fsType = "tmpfs";
        options = [ "mode=0755" ];
      };
    };

  testScript =
    { nodes, ... }:
    let
      image = nodes.machine.system.build.intermediateImage;
      inherit (nodes.machine.nixpkgs) pkgs;
      hello = "${pkgs.hello}/bin/hello";
      ldso = pkgs.stdenv.cc.bintools.dynamicLinker;
    in
    ''
      import os
      import subprocess
      import tempfile

      disk = tempfile.NamedTemporaryFile()
      subprocess.run(
          ["${nodes.machine.virtualisation.qemu.package}/bin/qemu-img", "create",
           "-f", "qcow2", "-F", "raw", "-b", "${image}/${nodes.machine.image.baseName}.raw",
           disk.name],
          check=True,
      )
      os.environ["NIX_DISK_IMAGE"] = disk.name

      machine.wait_for_unit("multi-user.target", timeout=90)

      def read(path):
          return machine.succeed(f"cat {path}", timeout=30).strip()

      with subtest("IPE enforces the policy"):
          t.assertEqual(read("/sys/kernel/security/ipe/enforce"), "1")
          t.assertEqual(read("/sys/kernel/security/ipe/policies/nixos/active"), "1")

      with subtest("Not even root can switch IPE to permissive"):
          t.assertIn(
              "Operation not permitted",
              machine.fail("echo 0 2>&1 > /sys/kernel/security/ipe/enforce", timeout=30),
          )
          t.assertEqual(read("/sys/kernel/security/ipe/enforce"), "1")

      machine.succeed("cp ${hello} /root/hello", timeout=30)

      with subtest("The copy lies on a mount that allows executing it"):
          options = machine.succeed(
              "findmnt --noheadings --output OPTIONS --target /root", timeout=30
          ).strip()
          t.assertNotIn("noexec", options.split(","))

      with subtest("A copy of a binary from the store doesn't run"):
          machine.succeed("${hello}", timeout=30)
          t.assertIn("Permission denied", machine.fail("/root/hello 2>&1", timeout=30))

      with subtest("ld.so runs a binary from the store but not a copy of it"):
          t.assertIn("Hello, world!", machine.succeed("${ldso} ${hello}", timeout=30))
          t.assertIn(
              "failed to map segment from shared object",
              machine.fail("${ldso} /root/hello 2>&1", timeout=30),
          )

      with subtest("A kernel module loads from the store but not from a copy"):
          machine.fail("test -e /sys/module/dummy", timeout=30)
          machine.succeed("cp $(modinfo --filename dummy) /root/dummy.ko.xz", timeout=30)
          t.assertIn(
              "Permission denied",
              machine.fail("insmod /root/dummy.ko.xz 2>&1", timeout=30),
          )
          machine.fail("test -e /sys/module/dummy", timeout=30)
          machine.succeed("modprobe dummy", timeout=30)
          machine.succeed("test -e /sys/module/dummy", timeout=30)
    '';
}
