# Fixed-output derivations build in the host's network namespace. This keeps
# them, and nix-daemon itself, off the host's own services, the LAN, the
# tailnet and Yggdrasil, while leaving the internet reachable. Root's Nix
# commands build in-process rather than through the daemon, so their builds
# are not covered.
{ config, lib, ... }:
{
  networking.nftables.enable = true;
  # nix.firewall keeps its table beside the ones networking.nftables manages.
  networking.nftables.flushRuleset = false;

  nix.firewall = {
    enable = true;
    allowPrivateNetworks = false;
    extraNftablesRules =
      lib.optional config.services.resolved.enable ''ip daddr { 127.0.0.53, 127.0.0.54 } meta l4proto { tcp, udp } th dport 53 accept comment "the resolved stub that the sandbox's resolv.conf names"''
      ++ [
        ''fib daddr type local counter drop comment "the host's own addresses, public ones included"''
        ''ip daddr 100.64.0.0/10 counter drop comment "shared address space, which Tailscale uses"''
        ''ip6 daddr 200::/7 counter drop comment "Yggdrasil"''
      ];
  };
}
