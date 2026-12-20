# Unwraps secrets that KMS only releases to an EC2 instance whose NitroTPM
# attests to the state the key policy demands: each request carries a NitroTPM
# attestation document, and KMS encrypts the plaintext to the public key in it
# only if its PCRs satisfy the policy's kms:RecipientAttestation conditions.
#
# The ciphertexts arrive as credentials, e.g. imported from the instance's user
# data. Whoever launches the instance chooses those, so they must not choose the
# key as well: an operator could otherwise start the genuine image against a key
# and ciphertext of their own, and feed it secrets they know. The key is part of
# the configuration instead.
#
# In a Nitro Sandbox, `package` set to ../nitro-sandbox/kms-decrypt/package.nix
# makes the requests with an attestation document of the sandbox's NSM instead.
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.services.kms-decrypt;

  # Moves the plaintext into place only once it is complete, so that a refusal
  # leaves no empty secret behind, nor wipes one decrypted before. In dash, as
  # systems built with the bashless profile have no bash.
  decrypt = pkgs.writers.writeDash "kms-decrypt" ''
    set -e
    ${lib.getExe cfg.package} --key-id ${lib.escapeShellArg cfg.keyId} \
      --ciphertext-file "$CREDENTIALS_DIRECTORY/ciphertext" > "$RUNTIME_DIRECTORY/plaintext"
    ${lib.getExe' pkgs.coreutils "mv"} "$RUNTIME_DIRECTORY/plaintext" "$1"
  '';
in
{
  options.services.kms-decrypt = {
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.nitrotpm-tools.overrideAttrs (previousAttrs: {
        pname = "nitro-tpm-kms-decrypt";
        patches = previousAttrs.patches or [ ] ++ [ ./ciphertext-file.patch ];
        buildInputs = previousAttrs.buildInputs ++ [ pkgs.openssl ];
        cargoBuildFlags = [
          "--example"
          "nitro-tpm-kms-decrypt"
        ];
        postInstall = ''
          install -Dm755 target/*/release/examples/nitro-tpm-kms-decrypt -t $out/bin
        '';
        meta = previousAttrs.meta // {
          mainProgram = "nitro-tpm-kms-decrypt";
        };
      });
      defaultText = lib.literalMD "the `nitro-tpm-kms-decrypt` example of `pkgs.nitrotpm-tools`";
      description = ''
        Package whose main program decrypts as `nitro-tpm-kms-decrypt` does:
        given `--key-id` and `--ciphertext-file`, it prints the plaintext.
      '';
    };

    keyId = lib.mkOption {
      type = lib.types.str;
      example = "arn:aws:kms:eu-central-1:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab";
      description = "The KMS key the secrets are encrypted with.";
    };

    secrets = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options.credential = lib.mkOption {
              type = lib.types.str;
              default = "kms.${name}";
              description = "Credential holding the base64 encoded output of `aws kms encrypt`.";
            };
          }
        )
      );
      default = { };
      description = ''
        Secrets to decrypt to {file}`/run/kms-decrypt/<name>`, from which other
        units load them with `LoadCredential=`. Such a unit needs both
        `Requires=` and `After=` on {file}`kms-decrypt-<name>.service`, to not
        start before the secret is there, nor without it.
      '';
    };
  };

  config = lib.mkIf (cfg.secrets != { }) {
    systemd.tmpfiles.settings.kms-decrypt."/run/kms-decrypt".d.mode = "0700";

    systemd.services = lib.mapAttrs' (
      name: secret:
      lib.nameValuePair "kms-decrypt-${name}" {
        description = "Decrypt ${name} with an attested KMS request";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "tpm2.target"
          # TLS and the request's signature need the right time.
          "time-sync.target"
          # Imports credentials from the instance's user data into /run/credstore.
          "systemd-imds-import.service"
          # A policy that binds PCR 11 only holds once the "ready" boot phase is
          # measured.
          "systemd-pcrphase.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          LoadCredential = "ciphertext:${secret.credential}";
          RuntimeDirectory = "kms-decrypt-${name}";
          ExecStart = "${decrypt} ${utils.escapeSystemdExecArg "/run/kms-decrypt/${name}"}";
          # Why KMS refused, on the console of an instance nobody can log in to.
          StandardError = "journal+console";
          SyslogIdentifier = "kms-decrypt-${name}";
          UMask = "0077";
        };
      }
    ) cfg.secrets;
  };
}
