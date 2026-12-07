{
  config,
  lib,
  pkgs,
}:
name: text: [
  {
    hooks = [
      {
        type = "command";
        command = lib.getExe (
          pkgs.writeShellApplication {
            inherit name text;
            runtimeInputs = [
              config.programs.jujutsu.package
              pkgs.coreutils
              pkgs.jq
            ];
          }
        );
      }
    ];
  }
]
