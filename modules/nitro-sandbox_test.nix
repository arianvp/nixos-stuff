# Boots a minimal NixOS guest of ./nitro-sandbox/guest.nix under QEMU, with
# what `system.build.nitro-sandbox` gives the parent's services.nitro-sandbox,
# UEFI and a vhost-user vsock device standing in for the Nitro hypervisor, and
# checks that its greeting reaches the parent and is printed there.
#
# vhost-device-vsock maps vsock to Unix sockets the way Firecracker does, so
# the guest's connection to the parent's port arrives at the socket the
# parent module listens on. The guest also gets a network card on the parent's
# TAP device, and reaches another machine through the parent's NAT, and IMDS
# behind the parent as on EC2.
{ hostPkgs, lib, ... }:
let
  port = 5000;
  vhostSocket = "/tmp/vhost-vsock.sock";

  userData = hostPkgs.writeText "user-data" (
    builtins.toJSON {
      "systemd.credentials" = [
        {
          name = "imds-greeting";
          text = "Imported from IMDS";
        }
      ];
    }
  );

  guest =
    serverAddress:
    hostPkgs.nixos (
      {
        config,
        lib,
        pkgs,
        modulesPath,
        ...
      }:
      {
        imports = [
          ./nitro-sandbox/guest.nix
          ./imds
          (modulesPath + "/profiles/minimal.nix")
        ];

        # QEMU's arm64 machine has a PL011 where a sandbox has a 16550.
        boot.kernel.nitroSandboxGuest.extraConfig = lib.optionalAttrs pkgs.stdenv.hostPlatform.isAarch64 {
          SERIAL_AMBA_PL011 = "y";
          SERIAL_AMBA_PL011_CONSOLE = "y";
        };

        system.image.id = "nitro-sandbox-guest";

        boot.loader.grub.enable = false;
        fileSystems."/" = {
          fsType = "tmpfs";
          options = [ "mode=0755" ];
        };
        nix.enable = false;
        networking.useNetworkd = true;
        # The guest's kernel has no netfilter.
        networking.firewall.enable = false;
        systemd.imds.enable = true;

        environment.etc.greeting.text = ''
          Hello from a Nitro Sandbox guest running Linux ${config.boot.kernelPackages.kernel.version}
        '';
        systemd.services.hello = {
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          unitConfig.SuccessAction = "poweroff-force";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = pkgs.writers.writeDash "hello" ''
              {
                cat /etc/greeting
                cat /run/credstore/imds-greeting
                echo
                ${lib.getExe pkgs.socat} -u TCP:${serverAddress}:8000 STDOUT
              } | ${lib.getExe pkgs.socat} -u STDIN VSOCK-CONNECT:2:${toString port}
            '';
          };
        };

        system.stateVersion = lib.trivial.release;
      }
    );
in
{
  name = "nitro-sandbox";

  globalTimeout = 600;

  nodes.server =
    { pkgs, ... }:
    {
      imports = [ ./imds/fake.nix ];
      services.fake-imds.userData = userData;
      systemd.services.whoami = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = ''
          ${lib.getExe pkgs.socat} TCP-LISTEN:8000,fork,reuseaddr SYSTEM:"echo Reached from $$SOCAT_PEERADDR"
        '';
      };
    };

  nodes.parent =
    { nodes, ... }:
    {
      imports = [ ./nitro-sandbox ];

      networking.useNetworkd = true;
      networking.interfaces.eth1.ipv4.routes = [
        {
          address = "169.254.169.254";
          prefixLength = 32;
          via = nodes.server.networking.primaryIPAddress;
        }
      ];

      services.nitro-sandbox =
        (guest nodes.server.networking.primaryIPAddress).config.system.build.nitro-sandbox
        // {
          enable = true;
          logPort = port;
          network.enable = true;
        };

      # Room for the guest next to the parent.
      virtualisation.memorySize = 2048;
    };

  testScript =
    { nodes, ... }:
    let
      cfg = nodes.parent.services.nitro-sandbox;
      inherit (hostPkgs.stdenv.hostPlatform) isAarch64 qemuArch;
      qemu = lib.escapeShellArgs [
        (lib.getExe' hostPkgs.qemu_kvm "qemu-system-${qemuArch}")
        "-machine"
        "${if isAarch64 then "virt" else "q35"},memory-backend=mem"
        "-accel"
        "kvm"
        "-accel"
        "tcg"
        "-cpu"
        "max"
        "-m"
        "${toString cfg.memory}M"
        "-object"
        "memory-backend-memfd,id=mem,size=${toString cfg.memory}M,share=on"
        "-display"
        "none"
        "-no-reboot"
        "-serial"
        "file:/tmp/console"
        "-drive"
        "if=pflash,format=raw,readonly=on,file=${hostPkgs.OVMF.firmware}"
        "-drive"
        "if=pflash,format=raw,file=/tmp/vars.fd"
        "-kernel"
        cfg.kernel
        "-initrd"
        cfg.initrd
        "-drive"
        "if=virtio,format=raw,readonly=on,file=${cfg.drives.store.path}"
        "-chardev"
        "socket,id=vsock,path=${vhostSocket}"
        "-device"
        "vhost-user-vsock-pci,chardev=vsock"
        "-netdev"
        "tap,id=net,ifname=nitro-sandbox,script=no,downscript=no"
        "-device"
        "virtio-net-pci,netdev=net"
      ];
      console = if isAarch64 then "ttyAMA0 acpi=force" else "ttyS0";
      # Nothing here answers NTP.
      noTimeSync = "systemd.mask=systemd-time-wait-sync.service";
    in
    ''
      server.wait_for_unit("whoami.service", timeout=120)
      server.wait_for_unit("fake-imds.service", timeout=60)
      parent.wait_for_unit("multi-user.target", timeout=120)

      with subtest("the parent's driver reserves the pool only on a Nitro hypervisor"):
          # Printed only by the patched, built-in driver given a mempool=.
          parent.succeed(
              "journalctl -k -o cat --grep 'nitro_enclaves: AWSNitroEnclaves EFI table absent, skipping CMA reservation'"
          )

      with subtest("the sandbox is only launched where there is a Nitro hypervisor"):
          parent.succeed("test $(systemctl show -P ConditionResult nitro-sandbox.service) = no")

      parent.succeed(
          "install -m 644 ${hostPkgs.OVMF.variables} /tmp/vars.fd",
          "systemd-run --unit=vhost-device-vsock ${lib.getExe' hostPkgs.vhost-device-vsock "vhost-device-vsock"}"
          " --vm guest-cid=3,socket=${vhostSocket},uds-path=${cfg.vsockSocket}",
      )
      parent.wait_for_file("${vhostSocket}", timeout=30)
      parent.wait_until_succeeds("ip link show nitro-sandbox", timeout=30)

      with subtest("the guest boots and greets the parent"):
          status, _ = parent.execute(
              "timeout 300 ${qemu} -append \"$(cat ${cfg.cmdline}) console=${console} ${noTimeSync}\"",
              timeout=330,
          )
          print(parent.succeed("cat /tmp/console"))
          t.assertEqual(status, 0, "the guest didn't power off")
          parent.wait_until_succeeds(
              "journalctl -o cat -u 'nitro-sandbox-log@*' --grep 'Hello from a Nitro Sandbox guest'",
              timeout=30,
          )

      with subtest("the guest reaches another machine through the parent's NAT"):
          parent.succeed(
              "journalctl -o cat -u 'nitro-sandbox-log@*' --grep 'Reached from ${nodes.parent.networking.primaryIPAddress}'"
          )

      with subtest("the guest reaches IMDS through the parent"):
          parent.succeed("journalctl -o cat -u 'nitro-sandbox-log@*' --grep 'Imported from IMDS'")
    '';
}
