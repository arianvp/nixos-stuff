{
  name = "altra-nix-firewall";

  nodes = {
    altra = {
      imports = [ ./nix-firewall.nix ];
      networking.useNetworkd = true;
      networking.useDHCP = false;
      virtualisation.vlans = [ 1 ];
      systemd.network.networks."30-bond0" = {
        matchConfig.Name = "eth1";
        networkConfig.IPv6AcceptRA = true;
      };
    };

    # 2001:db8:2::1 stands for the internet
    lan =
      { pkgs, ... }:
      {
        virtualisation.vlans = [ 1 ];
        networking.firewall.enable = false;
        networking.interfaces.eth1.ipv6.addresses = [
          {
            address = "2001:db8:1::1";
            prefixLength = 64;
          }
          {
            address = "2001:db8:2::1";
            prefixLength = 64;
          }
        ];
        boot.kernel.sysctl."net.ipv6.conf.all.forwarding" = 1;
        services.radvd = {
          enable = true;
          config = ''
            interface eth1 {
              AdvSendAdvert on;
              MinRtrAdvInterval 3;
              MaxRtrAdvInterval 5;
              prefix 2001:db8:1::/64 { };
            };
          '';
        };
        systemd.services.web = {
          wantedBy = [ "multi-user.target" ];
          script = "cd /var/empty; exec ${pkgs.python3}/bin/python -m http.server --bind :: 80";
        };
      };
  };

  testScript = ''
    start_all()
    lan.wait_for_unit("radvd.service")
    lan.wait_for_open_port(80)
    altra.wait_for_unit("nix-daemon.socket")
    altra.succeed("nix store info --extra-experimental-features nix-command --store daemon")
    altra.wait_for_unit("nix-daemon.service")
    altra.wait_until_succeeds("curl -sf -m 3 http://[2001:db8:1::1]", timeout=60)

    def as_daemon(url):
        return (
            "sh -c 'echo $$ > /sys/fs/cgroup/system.slice/nix-daemon.service/cgroup.procs"
            f" && exec curl -sf -m 3 {url}'"
        )

    altra.succeed("nft list set inet nix_daemon_firewall lan6 | grep 2001:db8:1::/64")

    with subtest("the internet is reachable"):
        altra.succeed(as_daemon("http://[2001:db8:2::1]"))

    with subtest("the home network is not"):
        altra.fail(as_daemon("http://[2001:db8:1::1]"))
  '';
}
