# Lets systemd talk to the cloud's instance metadata service (IMDS) and import
# credentials from the instance's user data into /run/credstore:
#
#   {"systemd.credentials": [{"name": "…", "text": "…"}]}
#
# systemd-imds-generator pulls the units in where hwdb recognizes the cloud, so
# the module does nothing on other machines.
#
# As systemd means it to, the import runs in the initrd: systemd-networkd brings
# the network up there, and the credentials in /run/credstore outlive the switch
# to the system. The system keeps systemd-imdsd.socket for its own programs.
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
let
  systemd = config.boot.initrd.systemd.package;

  units = [
    "systemd-imdsd@.service"
    "systemd-imdsd.socket"
    "systemd-imds-early-network.service"
    "systemd-imds-metrics@.service"
    "systemd-imds-metrics.socket"
  ];

  # What systemd's hwdb knows about clouds with an IMDS, for the generator to
  # recognize them by in the initrd, which has no hwdb of its own.
  hwdb =
    pkgs.runCommand "imds-hwdb.bin" { nativeBuildInputs = [ pkgs.buildPackages.systemd ]; }
      ''
        mkdir -p root/etc/udev/hwdb.d
        cp ${systemd}/lib/udev/hwdb.d/40-imds.hwdb root/etc/udev/hwdb.d/
        systemd-hwdb --root=root --strict update
        cp root/etc/udev/hwdb.bin $out
      '';
in
{
  options.systemd.imds.enable = lib.mkEnableOption ''
    systemd's support for cloud instance metadata services, which imports
    credentials from the instance's user data into /run/credstore at boot,
    as well as the instance's SSH key and hostname as the credentials
    ssh.authorized_keys.root and firstboot.hostname
  '';

  config = lib.mkIf config.systemd.imds.enable {
    boot.initrd.network.enable = true;
    boot.initrd.systemd = {
      additionalUpstreamUnits = units ++ [ "systemd-imds-import.service" ];
      storePaths = [
        "${systemd}/lib/systemd/system-generators/systemd-imds-generator"
        "${systemd}/lib/systemd/systemd-imdsd"
        "${systemd}/lib/systemd/systemd-imds"
        # systemd loads it with dlopen().
        "${pkgs.curl.out}/lib/libcurl.so.4"
      ];
      contents."/etc/udev/hwdb.bin".source = hwdb;
      users.systemd-imds.group = "systemd-imds";
      groups.systemd-imds = { };
      # The measurement is skipped if systemd-pcrextend isn't listening yet, and
      # follows the os-separator, for PCR 12 not to depend on which comes first.
      services.systemd-imds-import.after = [
        "systemd-pcrextend.socket"
        "systemd-pcrosseparator.service"
      ];
    };

    systemd.additionalUpstreamSystemUnits = units;

    # Static, as the initrd has to know it, and the same in the system, which
    # takes over the files imdsd keeps in /run.
    users.users.systemd-imds = {
      isSystemUser = true;
      uid = 328;
      group = "systemd-imds";
    };
    users.groups.systemd-imds.gid = 328;

    system.build.imds-userdata-pcr = pkgs.writers.writePython3Bin "imds-userdata-pcr" { } (
      builtins.readFile ./userdata-pcr.py
    );
  };
}
