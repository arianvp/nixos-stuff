# Lets systemd talk to the cloud's instance metadata service (IMDS) and import
# credentials from the instance's user data into /run/credstore:
#
#   {"systemd.credentials": [{"name": "…", "text": "…"}]}
#
# systemd-imds-generator pulls the units in where hwdb recognizes the cloud, so
# the module does nothing on other machines.
#
# systemd-imds-early-network.service brings up the IMDS network card early by
# writing a .network file, which only systemd-networkd reads. With another
# network manager, that manager has to bring the card up instead.
#
# On a measured boot, systemd measures the user data into PCR 12 before it
# imports anything from it, so a TPM policy that binds PCR 12 binds the exact
# user data the instance was launched with. The import also writes the
# instance's SSH key and hostname as the credentials ssh.authorized_keys.root
# and firstboot.hostname, and none of that is measured.
#
# `system.build.imds-userdata-pcr` predicts that measurement for such a
# policy: `imds-userdata-pcr <bank> <PCR before> <user data file>` prints the
# PCR's value after it.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.systemd.imds.enable = lib.mkEnableOption ''
    systemd's support for cloud instance metadata services, which imports
    credentials from the instance's user data into /run/credstore at boot,
    as well as the instance's SSH key and hostname as the credentials
    ssh.authorized_keys.root and firstboot.hostname
  '';

  config = lib.mkIf config.systemd.imds.enable {
    systemd.additionalUpstreamSystemUnits = [
      "systemd-imdsd@.service"
      "systemd-imdsd.socket"
      "systemd-imds-early-network.service"
      "systemd-imds-import.service"
      "systemd-imds-metrics@.service"
      "systemd-imds-metrics.socket"
    ];

    # The measurement is skipped if systemd-pcrextend isn't listening yet.
    systemd.services.systemd-imds-import.after = [ "systemd-pcrextend.socket" ];

    users.users.systemd-imds = {
      isSystemUser = true;
      group = "systemd-imds";
    };
    users.groups.systemd-imds = { };

    # By default systemd only imports credentials in the initrd.
    boot.kernelParams = [ "systemd.imds.import=1" ];

    system.build.imds-userdata-pcr = pkgs.writers.writePython3Bin "imds-userdata-pcr" { } (
      builtins.readFile ./userdata-pcr.py
    );
  };
}
