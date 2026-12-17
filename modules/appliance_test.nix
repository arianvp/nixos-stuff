# The appliance has no shell for the test driver's backdoor, so the test only
# reads the serial console, where the test instrumentation forwards the
# journal. Services try something at boot; the console then shows
# "Finished <description>" if it worked, or "Failed to start <description>"
# and the error.
{ lib, ... }:
let
  attempt = name: description: commands: {
    systemd.services.${name} = {
      inherit description;
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = commands;
      };
    };
  };

  # What logind starts when someone switches to a virtual terminal, and what
  # the getty generator starts for a serial console. The test instrumentation
  # masks the getty on the serial port it uses itself, so try another one.
  logins = [
    "getty@tty1.service"
    "serial-getty@ttyS1.service"
  ];
in
{
  name = "appliance";

  nodes.machine =
    { config, pkgs, ... }:
    {
      imports = [
        ./appliance.nix
        (attempt "find-leftovers" "Look for what an earlier boot left behind" [
          "${pkgs.coreutils}/bin/cat /var/lib/leftover /etc/leftover"
        ])
        (attempt "leave-leftovers" "Leave something behind for the next boot" [
          "${pkgs.coreutils}/bin/touch /var/lib/leftover /etc/leftover"
          "${pkgs.coreutils}/bin/sync"
        ])
        (attempt "offer-logins" "Offer a login on a terminal and a serial port" (
          map (unit: "-${config.systemd.package}/bin/systemctl start --no-block ${unit}") logins
        ))
      ];

      systemd.services.leave-leftovers.after = [ "find-leftovers.service" ];

      # After the boot, so that a getty waiting for a missing serial port does
      # not hold up multi-user.target.
      systemd.services.offer-logins.after = [ "multi-user.target" ];

      testing.backdoor = false;

      # Use the system's own file systems rather than the VM's, plus the host's
      # store. Without ./appliance.nix the root would be the VM's disk, where
      # files survive a power cycle.
      virtualisation.fileSystems = lib.mkForce { };
      fileSystems."/" = lib.mkDefault {
        device = config.virtualisation.rootDevice;
        fsType = "ext4";
      };
      fileSystems."/nix/store" = {
        device = "nix-store";
        fsType = "virtiofs";
        neededForBoot = true;
        options = [ "ro" ];
      };
    };

  testScript = ''
    import re
    from datetime import timedelta

    def boot():
        machine.start()
        machine.wait_for_console_text(
            r"Reached target Multi-User System", timeout=timedelta(seconds=60)
        )
        return machine.get_console_log()

    with subtest("The first boot leaves files in /var and /etc"):
        console = boot()
        t.assertIn("Finished Leave something behind for the next boot", console)

    with subtest("Nothing offers a login"):
        for unit in ${builtins.toJSON logins}:
            machine.wait_for_console_text(
                re.escape(f"Failed to start {unit}: Unit {unit} not found."),
                timeout=timedelta(seconds=30),
            )

    machine.crash()

    with subtest("The next boot finds none of the files"):
        console = boot()
        t.assertIn("Failed to start Look for what an earlier boot left behind", console)
        t.assertIn("cat: /var/lib/leftover: No such file or directory", console)
        t.assertIn("cat: /etc/leftover: No such file or directory", console)
  '';
}
