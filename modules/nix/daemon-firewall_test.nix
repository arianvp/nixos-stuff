{ lib, pkgs, ... }:
let
  # A fixed-output derivation that runs `script` and, if it succeeds, outputs
  # an empty file. Each build gets its own name, so that one that succeeded
  # does not satisfy the next.
  fod = pkgs.writeText "fod.nix" ''
    { name, script }:
    derivation {
      inherit name script;
      system = builtins.currentSystem;
      builder = "''${builtins.storePath "${pkgs.bash}"}/bin/bash";
      PATH = "''${builtins.storePath "${lib.getBin pkgs.curl}"}/bin:''${builtins.storePath "${lib.getBin pkgs.dig}"}/bin";
      args = [ "-c" "eval \"$script\" && echo -n > $out" ];
      outputHashMode = "flat";
      outputHash = "sha256-47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=";
    }
  '';

  httpServer = port: {
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${lib.getExe pkgs.python3} -m http.server ${toString port} --bind ::";
      WorkingDirectory = "/var/empty";
    };
  };

  extraAddresses = n: {
    networking.interfaces.eth1.ipv4.addresses = lib.mkAfter [
      {
        address = "203.0.113.${toString n}";
        prefixLength = 24;
      }
      {
        address = "100.64.0.${toString n}";
        prefixLength = 24;
      }
    ];
    networking.interfaces.eth1.ipv6.addresses = lib.mkAfter [
      {
        address = "200::${toString n}";
        prefixLength = 64;
      }
    ];
  };
in
{
  name = "nix-daemon-firewall";
  globalTimeout = 240;

  nodes.builder =
    { lib, pkgs, ... }:
    {
      imports = [
        ./linux.nix
        ./daemon-firewall.nix
        (extraAddresses 1)
      ];
      nix.settings.substituters = lib.mkForce [ ];
      services.resolved.enable = true;
      system.extraDependencies = [
        pkgs.bash
        (lib.getBin pkgs.curl)
        (lib.getBin pkgs.dig)
      ];
      environment.systemPackages = [ pkgs.curl ];
      users.users.alice = {
        isNormalUser = true;
        extraGroups = [ "nix-trusted-users" ];
      };
      systemd.services.http = httpServer 8000;
    };

  nodes.lan = {
    imports = [ (extraAddresses 2) ];
    networking.firewall.allowedTCPPorts = [ 80 ];
    systemd.services.http = httpServer 80;
  };

  testScript =
    { nodes, ... }:
    let
      lan4 = nodes.lan.networking.primaryIPAddress;
      lan6 = nodes.lan.networking.primaryIPv6Address;
      builder4 = nodes.builder.networking.primaryIPAddress;
      builder6 = nodes.builder.networking.primaryIPv6Address;
    in
    ''
      import shlex

      # Root would build in-process rather than through the daemon.
      def build(name, script):
          cmd = f"nix-build ${fod} --no-out-link --argstr name {name} --argstr script {shlex.quote(script)}"
          return f"su --login alice --command {shlex.quote(cmd)}"

      def get(url):
          return f"curl --fail --silent --show-error --max-time 5 --output /dev/null '{url}'"

      start_all()
      lan.wait_for_open_port(80, timeout=60)
      builder.wait_for_open_port(8000, timeout=60)

      with subtest("fixed-output builds reach the internet"):
          for name, url in {
              "public-v4": "http://203.0.113.2/",
              "public-v6": "http://[${lan6}]/",
          }.items():
              builder.succeed(build(name, get(url)))

      with subtest("fixed-output builds resolve names through the resolved stub"):
          builder.succeed(build("dns", "dig +time=2 +tries=1 @127.0.0.53 lan"))

      with subtest("fixed-output builds reach nothing local, though root does"):
          for name, url in {
              "loopback-v4": "http://127.0.0.1:8000/",
              "loopback-v6": "http://[::1]:8000/",
              "own-public-v4": "http://203.0.113.1:8000/",
              "own-public-v6": "http://[${builder6}]:8000/",
              "own-private": "http://${builder4}:8000/",
              "lan": "http://${lan4}/",
              "tailnet": "http://100.64.0.2/",
              "yggdrasil": "http://[200::2]/",
          }.items():
              builder.succeed(get(url))
              builder.fail(build(name, get(url)))
    '';
}
