# Boots the sandbox that the appliance launches, with the same kernel, initrd,
# command line and read-only drive, under QEMU with UEFI and a vsock device
# standing in for the Nitro hypervisor, and checks that its greeting arrives on
# the parent's port. The sandbox imports its ciphertext from the user data of
# a fake IMDS, but without KMS it has no secret to tell of.
{
  appliance,
  hostPkgs,
  lib,
  ...
}:
let
  cfg = appliance.config.services.nitro-sandbox;
  inherit (hostPkgs.stdenv.hostPlatform) isAarch64 qemuArch;

  # Not a ciphertext of any key, which only KMS would tell.
  userData = hostPkgs.writeText "user-data" (
    builtins.toJSON {
      "systemd.credentials" = [
        {
          name = "kms.nitro-sandbox";
          text = "Y2lwaGVydGV4dA==";
        }
      ];
    }
  );

  qemu = lib.escapeShellArgs [
    (lib.getExe' hostPkgs.qemu_kvm "qemu-system-${qemuArch}")
    "-machine"
    (if isAarch64 then "virt" else "q35")
    "-accel"
    "kvm"
    "-accel"
    "tcg"
    "-cpu"
    "max"
    "-m"
    "${toString cfg.memory}M"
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
    "-device"
    "vhost-vsock-pci,guest-cid=3"
    # Stands in for the parent's network, with the fake IMDS, but without KMS
    # or a time server. QEMU only forwards addresses of its own network.
    "-nic"
    "user,model=virtio-net-pci,net=169.254.169.0/24,guestfwd=tcp:169.254.169.254:80-cmd:${lib.getExe hostPkgs.socat} STDIO TCP:127.0.0.1:80"
  ];
  # The sandbox's kernel only has the 16550 UART of a sandbox, which QEMU's
  # arm64 machine doesn't, and that machine needs ACPI to find the PCI devices.
  extraCmdline = lib.concatStringsSep " " [
    (if isAarch64 then "acpi=force" else "console=ttyS0")
    # Nothing here answers NTP.
    "systemd.mask=systemd-time-wait-sync.service"
  ];
in
{
  name = "attestable-ami-sandbox";

  globalTimeout = 300;

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ ../../../modules/imds/fake.nix ];
      services.fake-imds.userData = userData;
      boot.kernelModules = [ "vhost_vsock" ];
      environment.systemPackages = [ pkgs.socat ];
      virtualisation.memorySize = 2048;
    };

  testScript = ''
    machine.wait_for_unit("multi-user.target", timeout=120)
    machine.wait_for_unit("fake-imds.service", timeout=60)
    machine.succeed(
        "install -m 644 ${hostPkgs.OVMF.variables} /tmp/vars.fd",
        "systemd-run --unit=listener socat -u VSOCK-LISTEN:${toString cfg.logPort} CREATE:/tmp/greeting",
    )

    with subtest("The sandbox boots and greets the parent"):
        status, _ = machine.execute(
            "timeout 200 ${qemu} -append \"$(cat ${cfg.cmdline}) ${extraCmdline}\"",
            timeout=230,
        )
        print(machine.succeed("cat /tmp/console"))
        t.assertEqual(status, 0, "the sandbox didn't power off")
        print(machine.succeed("cat /tmp/greeting"))
        machine.succeed("grep 'Hello from a Nitro Sandbox running NixOS' /tmp/greeting")
        machine.succeed("grep 'It holds no secret' /tmp/greeting")

    with subtest("The sandbox imports its ciphertext from the user data"):
        machine.succeed("grep 'Finished Import System Credentials from IMDS' /tmp/greeting")
  '';
}
