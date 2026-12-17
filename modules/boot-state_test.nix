# Boots through UEFI firmware and systemd-boot, so that PCR 4 and 7 hold real
# measurements, and checks that the console shows what the TPM reports.
{
  name = "boot-state";

  nodes.machine =
    { lib, pkgs, ... }:
    {
      imports = [ ./boot-state.nix ];

      services.log-boot-state.enable = true;

      # Otherwise journald copies every entry to the serial console, and the
      # service's output would show there even without its console output.
      services.journald.settings.Journal.ForwardToConsole = lib.mkForce false;

      virtualisation = {
        useBootLoader = true;
        useEFIBoot = true;
        tpm.enable = true;
      };
      boot.loader.systemd-boot.enable = true;
      environment.systemPackages = [ pkgs.tpm2-tools ];
    };

  testScript = ''
    import re

    machine.start()
    machine.wait_for_unit("multi-user.target", timeout=90)

    pcrread = machine.succeed("tpm2_pcrread sha256:4,7,12")
    pcrs = {int(n): v for n, v in re.findall(r"(\d+)\s*:\s*0x([0-9A-F]+)", pcrread)}
    t.assertEqual(sorted(pcrs), [4, 7, 12])
    t.assertNotEqual(pcrs[4], "0" * 64, "the firmware measured nothing into PCR 4")

    for pcr, value in pcrs.items():
        with subtest(f"the console shows PCR {pcr}"):
            machine.wait_for_console_text(
                rf"(?i)/sys/class/tpm/tpm0/pcr-sha256/{pcr}:{value}\b", timeout=10
            )

    with subtest("the console shows the lockdown state"):
        machine.wait_for_console_text(
            r"/sys/kernel/security/lockdown:\[none\] integrity confidentiality", timeout=10
        )
        machine.succeed("echo integrity > /sys/kernel/security/lockdown")
        machine.succeed("systemctl restart log-boot-state.service")
        machine.wait_for_console_text(
            r"/sys/kernel/security/lockdown:none \[integrity\] confidentiality", timeout=10
        )
  '';
}
