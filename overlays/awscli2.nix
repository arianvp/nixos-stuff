final: prev:
let
  inherit (import ./lib.nix prev.lib) preferNewer;
in
{
  # For `aws sts get-scoped-credentials`, added in 2.42.0.
  awscli2 = preferNewer prev.awscli2 (
    prev.awscli2.overrideAttrs (
      finalAttrs: prevAttrs: {
        version = "2.44.8";
        src = prev.awscli2.src.override {
          tag = finalAttrs.version;
          hash = "sha256-VsM7YK68gJ/LIIrzrgc5iC7BDrgLOJrsOqI4k5XG6BI=";
        };
        doInstallCheck = false;
      }
    )
  );
}
