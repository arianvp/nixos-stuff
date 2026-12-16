# Leaves files in /var and /etc, resets the machine the way a reboot of the
# instance would, and checks that the next boot finds neither: the root is a
# tmpfs, and /etc an overlay on it.
{ appliance, ... }:
let
  t = import ./lib.nix { inherit appliance; };

  leftovers =
    { pkgs, ... }:
    {
      imports = [
        (t.attempt "find-leftovers" "Look for what an earlier boot left behind"
          "${pkgs.coreutils}/bin/cat /var/lib/leftover /etc/leftover"
        )
        (t.attempt "leave-leftovers" "Leave something behind for the next boot"
          "${pkgs.coreutils}/bin/touch /var/lib/leftover /etc/leftover"
        )
      ];
      systemd.services.leave-leftovers.after = [ "find-leftovers.service" ];
    };

  image = t.image [ leftovers ];
in
{
  name = "attestable-ami-reboot";

  globalTimeout = 300;

  nodes.machine = t.node;

  testScript =
    { nodes, ... }:
    ''
      ${t.bootScript nodes.machine.virtualisation.qemu.package}

      boot(machine, "${t.path image}", allow_reboot=True)

      with subtest("The first boot leaves files behind"):
          wait_for_console_texts(
              machine, r"Finished .*Leave something behind for the next boot"
          )

      machine.send_monitor_command("system_reset")

      with subtest("The next boot finds none of them"):
          console = wait_for_console_texts(
              machine,
              r"(?s)Failed to start [^\n]*Look for what an earlier boot left behind.*Failed to start [^\n]*Look for what an earlier boot left behind",
          )
          assert console.count("cat: /var/lib/leftover: No such file or directory") == 2
          assert console.count("cat: /etc/leftover: No such file or directory") == 2
          assert not re.search(r"Finished .*Look for what an earlier boot left behind", console)
    '';
}
