# The appliance's Nitro Sandbox, sealed like the appliance itself. Its workload
# greets the parent instance over vsock, tells it the SHA-256 of the secret
# that KMS released to the sandbox alone, and powers the sandbox off. The
# sandbox asks KMS for the secret itself, through the network its parent gives
# it, with the `kms.nitro-sandbox` credential from the instance's user data.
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

  # The hash shows that the sandbox holds the secret without giving it away,
  # as the secret is 32 random bytes. Without the secret, the journal says
  # why, as nobody sees the console of a sandbox in confidential mode.
  hello = pkgs.writers.writeDash "hello" ''
    {
      cat /etc/greeting
      if [ -e /run/kms-decrypt/nitro-sandbox ]; then
        set -- $(${pkgs.coreutils}/bin/sha256sum /run/kms-decrypt/nitro-sandbox)
        echo "It holds a secret with SHA-256 $1"
      else
        echo "It holds no secret:"
        journalctl -b -o cat -u systemd-networkd -u systemd-timesyncd -u systemd-time-wait-sync \
          -u systemd-imds-import -u kms-decrypt-nitro-sandbox | tail -n 40
      fi
    } | ${lib.getExe socat} -u STDIN VSOCK-CONNECT:2:5000
  '';
in
{
  imports = [
    ../../modules/appliance.nix
    ../../modules/imds
    ../../modules/kms-decrypt
    ../../modules/nitro-sandbox/guest.nix
  ];

  system.image.id = "nitro-sandbox";

  environment.etc.greeting.text = ''
    Hello from a Nitro Sandbox running NixOS ${config.system.nixos.release} on Linux ${config.boot.kernelPackages.kernel.version}
  '';

  systemd.imds.enable = true;

  services.kms-decrypt = {
    package = pkgs.callPackage ../../modules/nitro-sandbox/kms-decrypt/package.nix { };
    keyId = lib.fileContents ./sandbox-kms-key-arn.txt;
    secrets.nitro-sandbox = { };
  };

  systemd.services.hello = {
    description = "Greet the parent instance";
    wantedBy = [ "multi-user.target" ];
    after = [ "kms-decrypt-nitro-sandbox.service" ];
    unitConfig.SuccessAction = "poweroff-force";
    serviceConfig = {
      Type = "oneshot";
      # The parent is always CID 2, and prints what arrives on port 5000.
      ExecStart = hello;
    };
  };

  system.stateVersion = "26.05";
}
