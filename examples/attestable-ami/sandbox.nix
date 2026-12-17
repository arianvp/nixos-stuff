# The appliance's Nitro Sandbox, sealed like the appliance itself. Its workload
# greets the parent instance over vsock and powers the sandbox off.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Without the helper scripts, which are written in bash.
  socat = pkgs.socat.overrideAttrs (previousAttrs: {
    postInstall = previousAttrs.postInstall or "" + ''
      rm $out/bin/*.sh
    '';
  });
in
{
  imports = [
    ../../modules/appliance.nix
    ../../modules/nitro-sandbox/guest.nix
  ];

  system.image.id = "nitro-sandbox";

  environment.etc.greeting.text = ''
    Hello from a Nitro Sandbox running NixOS ${config.system.nixos.release} on Linux ${config.boot.kernelPackages.kernel.version}
  '';

  systemd.services.hello = {
    description = "Greet the parent instance";
    wantedBy = [ "multi-user.target" ];
    unitConfig.SuccessAction = "poweroff-force";
    serviceConfig = {
      Type = "oneshot";
      # The parent is always CID 2, and prints what arrives on port 5000.
      ExecStart = "${lib.getExe socat} -u OPEN:/etc/greeting VSOCK-CONNECT:2:5000";
    };
  };

  system.stateVersion = "26.05";
}
