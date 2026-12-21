{ hostPkgs, lib, ... }:
let
  userData = hostPkgs.writeText "user-data" (
    builtins.toJSON {
      "systemd.credentials" = [
        {
          name = "greeting";
          text = "hello from the user data";
        }
      ];
    }
  );
in
{
  name = "imds";

  nodes = {
    imds = {
      imports = [ ./imds/fake.nix ];
      services.fake-imds.userData = userData;
    };

    machine = {
      imports = [ ./imds ];

      systemd.imds.enable = true;
      networking.useNetworkd = true;

      # The IMDS network is the only one, so network-online.target means the
      # IMDS is reachable.
      virtualisation.qemu.networkingOptions = lib.mkForce [ ];
      virtualisation.vlans = lib.mkForce [ ];
      virtualisation.interfaces.eth1.vlan = 1;

      # What systemd's hwdb recognizes EC2 by. arm64 only sees SMBIOS
      # through UEFI.
      virtualisation.qemu.options = [ "-smbios type=0,vendor=AmazonEC2" ];
      virtualisation.useEFIBoot = true;

      virtualisation.tpm.enable = true;
      # systemd only measures on its own when booted from a measured UKI.
      boot.kernelParams = [ "systemd.tpm2_measured_os=1" ];
    };
  };

  testScript =
    { nodes, ... }:
    ''
      import json
      import subprocess

      imds.start()
      imds.wait_for_unit("fake-imds.service", timeout=60)
      imds.wait_for_unit("dnsmasq.service", timeout=60)

      machine.start()
      machine.wait_for_unit("multi-user.target", timeout=120)

      with subtest("The initrd imports the credentials, and the system doesn't again"):
          machine.succeed("journalctl -b -u systemd-imds-import.service --grep 'Finished'")
          machine.fail("systemctl cat systemd-imds-import.service")

      with subtest("Every IMDS unit the generator pulls in is installed"):
          t.assertEqual(
              machine.succeed(
                  "systemctl list-units --all --state=not-found --plain --no-legend 'systemd-imds*'"
              ),
              "",
          )

      with subtest("Credentials from the user data land in /run/credstore"):
          t.assertEqual(
              machine.succeed("cat /run/credstore/greeting"), "hello from the user data"
          )

      # Nothing else extends PCR 12 on this boot, so it holds just the
      # measurement of the user data.
      with subtest("The user data is measured into PCR 12 as imds-userdata-pcr predicts"):
          predicted = subprocess.run(
              [
                  "${nodes.machine.system.build.imds-userdata-pcr}/bin/imds-userdata-pcr",
                  "sha256",
                  "00" * 32,
                  "${userData}",
              ],
              check=True,
              capture_output=True,
              text=True,
          ).stdout.strip()
          pcrs = json.loads(machine.succeed("systemd-analyze pcrs 12 --json=short"))
          t.assertEqual(pcrs[0]["sha256"].lower(), predicted)
    '';
}
