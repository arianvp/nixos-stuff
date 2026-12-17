# Stands in for EC2's DHCP server and IMDSv2 on the first network of a NixOS
# test, so that machines that use ./default.nix get the user data of
# `services.fake-imds.userData`. Those machines must look like EC2 to
# systemd's hwdb, e.g. with `-smbios type=0,vendor=AmazonEC2`.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.services.fake-imds.userData = lib.mkOption {
    type = lib.types.path;
    description = "The file to serve as the instance's user data.";
  };

  config = {
    networking.firewall.enable = false;
    networking.interfaces.eth1.ipv4.addresses = [
      {
        address = "169.254.169.254";
        prefixLength = 32;
      }
    ];

    services.dnsmasq = {
      enable = true;
      resolveLocalQueries = false;
      settings = {
        port = 0;
        interface = "eth1";
        dhcp-range = "192.168.1.100,192.168.1.200";
      };
    };

    systemd.services.fake-imds = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${
        pkgs.writers.writePython3 "fake-imds" { } (builtins.readFile ./fake-imds.py)
      } ${config.services.fake-imds.userData}";
    };
  };
}
