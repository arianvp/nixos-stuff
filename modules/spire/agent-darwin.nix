# SPIRE agent for nix-darwin, with the options of the NixOS module in nixpkgs.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.spire.agent;
  format = pkgs.formats.hcl1 { };
  stateDir = "/var/lib/spire/agent";
  logDir = "/var/log/spire-agent";
  logFile = "${logDir}/agent.log";
in
{
  options.services.spire.agent = {
    enable = lib.mkEnableOption "SPIRE agent";

    package = lib.mkPackageOption pkgs "spire" { };

    settings = lib.mkOption {
      description = ''
        SPIRE agent configuration. See [the documentation](https://spiffe.io/docs/latest/deploying/spire_agent/)
        for all available options.
      '';
      type = lib.types.submodule {
        freeformType = format.type;
        options = {
          agent = {
            trust_domain = lib.mkOption {
              type = lib.types.str;
              description = "The trust domain that this agent belongs to.";
              example = "example.com";
            };
            data_dir = lib.mkOption {
              type = lib.types.str;
              default = "${stateDir}/data";
              description = "A directory the agent can use for its runtime data.";
            };
            server_address = lib.mkOption {
              type = lib.types.str;
              description = "DNS name or IP address of the SPIRE server.";
              example = "server.example.com";
            };
            server_port = lib.mkOption {
              type = lib.types.port;
              default = 8081;
              description = "Port number of the SPIRE server.";
            };
            socket_path = lib.mkOption {
              type = lib.types.path;
              default = "${stateDir}/public/api.sock";
              description = ''
                Location of the Workload API socket. Every user may connect to
                it; the workload attestors decide what each one gets.
              '';
            };
            join_token_file = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = ''
                File with a join token from `spire-server token generate`,
                readable by the `spire-agent` user. The agent uses it only for
                its first attestation.
              '';
            };
          };
          plugins = lib.mkOption {
            type = lib.types.submodule { freeformType = format.type; };
            default = { };
            description = ''
              Plugin configuration, see [plugin types](https://spiffe.io/docs/latest/deploying/spire_agent/#plugin-types).
            '';
            example = {
              KeyManager.disk.plugin_data.directory = "/var/lib/spire/agent/data";
              NodeAttestor.join_token.plugin_data = { };
              WorkloadAttestor.unix.plugin_data = { };
            };
          };
        };
      };
    };

    configFile = lib.mkOption {
      type = lib.types.path;
      default = format.generate "agent.conf" (lib.filterAttrsRecursive (_: v: v != null) cfg.settings);
      defaultText = "Config file generated from services.spire.agent.settings";
      description = "Path to the SPIRE agent configuration file.";
    };

    expandEnv = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Expand environment $VARIABLES in the config file.";
    };

    uid = lib.mkOption {
      type = lib.types.int;
      default = 451;
      description = "UID of the `spire-agent` user.";
    };

    gid = lib.mkOption {
      type = lib.types.int;
      default = 451;
      description = "GID of the `spire-agent` group.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];

    users.knownGroups = [ "spire-agent" ];
    users.knownUsers = [ "spire-agent" ];
    users.groups.spire-agent.gid = cfg.gid;
    users.users.spire-agent = {
      inherit (cfg) uid gid;
      home = "/var/empty";
      shell = "/usr/bin/false";
      isHidden = true;
    };

    launchd.daemons.spire-agent = {
      # `command` rather than ProgramArguments: nix-darwin prefixes it with
      # `/bin/wait4path /nix/store`, so the job survives starting before the
      # Nix store volume is mounted.
      command =
        "${lib.getExe' cfg.package "spire-agent"} run "
        + lib.cli.toCommandLineShellGNU { } {
          inherit (cfg) expandEnv;
          config = cfg.configFile;
        };
      serviceConfig = {
        UserName = "spire-agent";
        GroupName = "spire-agent";
        RunAtLoad = true;
        KeepAlive = true;
        Umask = 23; # 0027
        StandardOutPath = logFile;
        StandardErrorPath = logFile;
      };
    };

    # launchd opens the log as the job's user, and the agent cannot create
    # directories in /var/lib or /var/log itself. Runs after the users step and
    # before launchd loads the job, so its first start finds them.
    system.activationScripts.launchd.text = lib.mkBefore ''
      install -d -o root -g wheel -m 0755 ${stateDir}
      install -d -o spire-agent -g spire-agent -m 0700 ${cfg.settings.agent.data_dir}
      install -d -o spire-agent -g spire-agent -m 0755 ${dirOf cfg.settings.agent.socket_path}
      install -d -o spire-agent -g spire-agent -m 0750 ${logDir}
    '';
    environment.etc."newsyslog.d/spire-agent.conf".text = ''
      ${logFile} spire-agent:spire-agent 640 5 10240 * J
    '';
  };
}
