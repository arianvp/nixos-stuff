# Keep Nix builds out of the home network
{ lib, ... }:
{
  networking.nftables = {
    enable = true;
    flushRuleset = false;
    # nix.firewall adds its rules to the same table
    ruleset = lib.mkBefore ''
      table inet nix_daemon_firewall {
        set lan6 {
          type ipv6_addr
          flags interval
        }
      }
    '';
  };

  # the LAN's public IPv6 prefix is dynamic
  systemd.network.networks."30-bond0".ipv6AcceptRAConfig.NFTSet =
    "prefix:inet:nix_daemon_firewall:lan6";

  nix.firewall = {
    enable = true;
    allowPrivateNetworks = false;
    allowedTCPPorts = [
      80
      443
    ];
    allowedUDPPorts = [ 443 ];
    extraNftablesRules = [
      "ip6 daddr @lan6 counter drop"
      "ip daddr 100.64.0.0/10 counter drop" # tailnet
      "ip6 daddr 200::/7 counter drop" # yggdrasil
    ];
  };
}
