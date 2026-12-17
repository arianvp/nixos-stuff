# Builds a kernel module outside of the kernel's build, once unsigned and once
# signed with a throwaway certificate, and checks that the kernel the system's
# UKI boots refuses both, while a module of the system's own loads in the same
# boot. A second machine boots the same UKI without enforced signatures and
# loads both, so it is the signature the first one refuses them for.
{
  name = "module-signing";

  globalTimeout = 300;

  nodes =
    let
      common =
        { config, ... }:
        {
          imports = [ ./module-signing.nix ];

          virtualisation = {
            directBoot.enable = false;
            useEFIBoot = true;
            qemu.options = [ "-kernel ${config.system.build.uki}/${config.system.boot.loader.ukiFile}" ];
          };
        };
    in
    {
      machine = {
        imports = [ common ];
        security.enforceModuleSignatures = true;
      };

      permissive.imports = [ common ];
    };

  testScript =
    { nodes, ... }:
    let
      foreign = nodes.machine.boot.kernelPackages.callPackage (
        {
          stdenv,
          kernel,
          linkFarm,
          writeText,
          openssl,
        }:
        let
          build = "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build";
        in
        stdenv.mkDerivation {
          name = "foreign-module";
          src = linkFarm "foreign-module-source" {
            "foreign.c" = writeText "foreign.c" ''
              #include <linux/module.h>
              MODULE_LICENSE("GPL");
            '';
            Kbuild = writeText "Kbuild" "obj-m := foreign.o";
          };
          nativeBuildInputs = kernel.moduleBuildDependencies ++ [ openssl ];
          buildPhase = ''
            make -C ${build} ARCH=${stdenv.hostPlatform.linuxArch} M=$PWD modules
            openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=foreign \
              -keyout key.pem -out certificate.pem
            ${build}/scripts/sign-file sha512 key.pem certificate.pem foreign.ko signed.ko
          '';
          installPhase = ''
            install -D foreign.ko $out/unsigned/foreign.ko
            install -D signed.ko $out/signed/foreign.ko
          '';
        }
      ) { };
    in
    ''
      start_all()
      machine.wait_for_unit("multi-user.target", timeout=90)
      permissive.wait_for_unit("multi-user.target", timeout=90)

      with subtest("The kernel loads a module of the system's own"):
          machine.succeed("modprobe dummy", timeout=30)

      with subtest("The kernel refuses an unsigned module"):
          error = machine.fail("insmod ${foreign}/unsigned/foreign.ko 2>&1", timeout=30)
          t.assertIn("Key was rejected by service", error)
          machine.succeed("dmesg | grep 'Loading of unsigned module is rejected'", timeout=30)
          machine.fail("test -e /sys/module/foreign", timeout=30)

      with subtest("The kernel refuses a module signed by a certificate it doesn't hold"):
          error = machine.fail("insmod ${foreign}/signed/foreign.ko 2>&1", timeout=30)
          t.assertIn("Key was rejected by service", error)
          machine.succeed("dmesg | grep 'Loading of module with unavailable key is rejected'", timeout=30)
          machine.fail("test -e /sys/module/foreign", timeout=30)

      with subtest("Without enforced signatures, the kernel loads both"):
          for module in ["${foreign}/unsigned/foreign.ko", "${foreign}/signed/foreign.ko"]:
              permissive.succeed(f"insmod {module}", timeout=30)
              permissive.succeed("test -e /sys/module/foreign", timeout=30)
              permissive.succeed("rmmod foreign", timeout=30)
    '';
}
