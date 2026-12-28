{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.jj-server;
in
{
  options.programs.jj-server = {
    enable = lib.mkEnableOption ''
      the jj-server client: a jj with the `jj server` commands and the remote
      storage backends, in place of upstream jj
    '';

    package = lib.mkPackageOption pkgs "jj-server" { };

    authTokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = lib.literalExpression ''osConfig.spire.svids.jj-server.paths."jwt-jj-server"'';
      description = ''
        File holding the Bearer token to present to jj-server, such as a
        JWT-SVID that `spire.svids` keeps renewed. jj reads it again when it
        changes.
      '';
    };

    daemon.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether jj reads through jj-server-daemon, a per-user cache it starts
        on demand, instead of calling the server directly.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    programs.jujutsu = {
      enable = true;
      package = cfg.package;
    };

    home.sessionVariables =
      lib.optionalAttrs (cfg.authTokenFile != null) {
        JJ_SERVER_CLIENT_AUTH_TOKEN_FILE = cfg.authTokenFile;
      }
      // lib.optionalAttrs (!cfg.daemon.enable) {
        JJ_SERVER_USE_DAEMON = "0";
      };
  };
}
