# Boots the system's UKI locked down to "integrity" on one machine and to
# "confidentiality" on another, and checks, as root, that each kernel reports
# its level and refuses /dev/mem, kexec_load and a module built outside of the
# system, while it still loads the system's own modules. Only under
# "confidentiality" does the kernel keep root from reading its trace buffer: it
# leaves tracefs empty.
let
  lockedDown =
    level:
    { config, pkgs, ... }:
    let
      inherit (config.boot.kernelPackages) kernel;
      foreignModule = pkgs.stdenv.mkDerivation {
        name = "foreign-module";
        src = pkgs.linkFarm "foreign-module-source" {
          "foreign.c" = pkgs.writeText "foreign.c" ''
            #include <linux/module.h>
            MODULE_LICENSE("GPL");
          '';
          Kbuild = pkgs.writeText "Kbuild" "obj-m := foreign.o";
        };
        nativeBuildInputs = kernel.moduleBuildDependencies ++ [ pkgs.removeReferencesTo ];
        buildPhase = ''
          make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build \
            ARCH=${pkgs.stdenv.hostPlatform.linuxArch} M=$PWD modules
        '';
        installPhase = ''
          install -D foreign.ko $out/foreign.ko
          remove-references-to -t ${kernel.dev} $out/foreign.ko
        '';
      };
    in
    {
      imports = [ ./lockdown.nix ];

      security.lockdown = level;

      environment.systemPackages = [ pkgs.kexec-tools ];
      environment.etc."foreign.ko".source = "${foreignModule}/foreign.ko";

      virtualisation = {
        directBoot.enable = false;
        useEFIBoot = true;
        qemu.options = [ "-kernel ${config.system.build.uki}/${config.system.boot.loader.ukiFile}" ];
      };
    };
in
{
  name = "lockdown";

  globalTimeout = 300;

  nodes = {
    integrity = lockedDown "integrity";
    confidentiality = lockedDown "confidentiality";
  };

  testScript =
    { nodes, ... }:
    ''
      levels = [
          (integrity, "none [integrity] confidentiality"),
          (confidentiality, "none integrity [confidentiality]"),
      ]

      start_all()

      for machine, level in levels:
          machine.wait_for_unit("multi-user.target", timeout=90)

          with subtest(f"{machine.name}: the kernel reports its lockdown level"):
              t.assertEqual(
                  machine.succeed("cat /sys/kernel/security/lockdown", timeout=30).strip(),
                  level,
              )

          with subtest(f"{machine.name}: root can't read physical memory"):
              t.assertIn(
                  "cannot open '/dev/mem' for reading: Operation not permitted",
                  machine.fail("head --bytes=1 /dev/mem 2>&1", timeout=30),
              )

          with subtest(f"{machine.name}: root can't load another kernel"):
              t.assertIn(
                  "kexec_load failed: Operation not permitted",
                  machine.fail(
                      "kexec --load --kexec-syscall ${nodes.integrity.system.build.kernelWithCertificates} 2>&1",
                      timeout=30,
                  ),
              )

          with subtest(f"{machine.name}: root can't load a module the system didn't build"):
              t.assertIn(
                  "could not insert module /etc/foreign.ko: Operation not permitted",
                  machine.fail("insmod /etc/foreign.ko 2>&1", timeout=30),
              )
              machine.fail("test -d /sys/module/foreign", timeout=30)

          with subtest(f"{machine.name}: the system's modules still load"):
              machine.fail("test -d /sys/module/dummy", timeout=30)
              machine.succeed("modprobe dummy", timeout=30)
              machine.succeed("test -d /sys/module/dummy", timeout=30)

      with subtest("integrity: root can read the kernel's trace buffer"):
          integrity.succeed("head --bytes=1 /sys/kernel/tracing/trace", timeout=30)

      with subtest("confidentiality: the kernel offers no trace buffer to read"):
          confidentiality.succeed("dmesg | grep 'Tracing disabled due to lockdown'", timeout=30)
          t.assertIn(
              "cannot open '/sys/kernel/tracing/trace' for reading: No such file or directory",
              confidentiality.fail("head --bytes=1 /sys/kernel/tracing/trace 2>&1", timeout=30),
          )
    '';
}
