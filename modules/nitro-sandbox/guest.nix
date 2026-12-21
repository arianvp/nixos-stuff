# Makes the system a Nitro Sandbox guest. A sandbox boots a kernel, an initrd
# and a command line, all three measured, and has no disk of its own, so the
# system comes from a read-only drive: the store of ../verity-store.nix, whose
# root hash the command line pins.
#
# `system.build.nitro-sandbox` holds what a parent's `services.nitro-sandbox`
# launches the guest with: the kernel, the initrd, the command line and the
# drive.
#
# With ../imds, the guest finds the instance's metadata service through the
# parent, which has to give it a network.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.image.repart.verityStore) partitionIds;
  storeVerityLabel = config.image.repart.partitions.${partitionIds.store-verity}.repartConfig.Label;
  imds = config.systemd.imds.enable or false;
in
{
  imports = [
    ./guest-kernel.nix
    ../verity-store.nix
  ];

  boot.kernel.nitroSandboxGuest.enable = lib.mkDefault true;

  # EC2's IMDS, as in systemd's hwdb, which recognizes EC2 by DMI data that a
  # sandbox doesn't have.
  boot.kernelParams = lib.mkIf imds [
    "systemd.imds=1"
    "systemd.imds.vendor=amazon-ec2"
    "systemd.imds.token_url=http://169.254.169.254/latest/api/token"
    "systemd.imds.refresh_header_name=X-aws-ec2-metadata-token-ttl-seconds"
    "systemd.imds.data_url=http://169.254.169.254/latest"
    "systemd.imds.token_header_name=X-aws-ec2-metadata-token"
    "systemd.imds.address_ipv4=169.254.169.254"
    "systemd.imds.key.userdata=/user-data"
    # IMDS is behind the parent rather than on the sandbox's link, as systemd's
    # own network setup for it would have it, so the sandbox's network
    # configuration reaches it through the parent.
    "systemd.imds.network=off"
    # A sandbox has no SMBIOS, whose device systemd's IMDS units would
    # otherwise wait for until it times out, in the initrd and after it.
    "rd.systemd.mask=sys-devices-virtual-dmi-id.device"
    "systemd.mask=sys-devices-virtual-dmi-id.device"
  ];

  # The parent's DHCP server has one address for the sandbox, so the initrd and
  # the system ask for it as one client, rather than by their machine IDs,
  # which differ.
  boot.initrd.systemd.network.config.dhcpV4Config.DUIDType = lib.mkIf config.boot.initrd.network.enable "link-layer";
  systemd.network.config.dhcpV4Config.DUIDType = lib.mkIf config.boot.initrd.network.enable "link-layer";

  # Amazon Time Sync, through the parent. Talking to AWS needs the right time
  # for TLS and for request signatures, so time-sync.target waits for it.
  networking.timeServers = lib.mkIf imds [ "169.254.169.123" ];
  systemd.additionalUpstreamSystemUnits = lib.mkIf imds [
    "systemd-time-wait-sync.service"
  ];
  systemd.services.systemd-time-wait-sync = lib.mkIf imds {
    wantedBy = [ "sysinit.target" ];
    # Rather than wait forever, what needs the right time fails without it,
    # and can say why.
    serviceConfig.TimeoutStartSec = "1min";
  };

  system.build.nitro-sandbox = {
    kernel = "${config.boot.kernelPackages.kernel}/${config.system.boot.loader.kernelFile}";
    initrd = "${config.system.build.initialRamdisk}/${config.system.boot.loader.initrdFile}";
    # The store partitions, without the ESP of the verity store's disk image.
    drives.store.path = "${config.system.build.intermediateImage}/${config.image.baseName}.raw";
    # The init it names is on the drive, so the parent needn't have it.
    cmdline =
      pkgs.runCommand "nitro-sandbox-cmdline"
        {
          nativeBuildInputs = [ pkgs.buildPackages.jq ];
          __structuredAttrs = true;
          unsafeDiscardReferences.out = true;
        }
        ''
          usrhash=$(jq -r '.[] | select(.label == "${storeVerityLabel}") | .roothash' \
            ${config.system.build.intermediateImage}/repart-output.json)
          echo -n "init=${config.system.build.toplevel}/init ${toString config.boot.kernelParams} usrhash=$usrhash" > $out
        '';
  };
}
