# Stand-ins for the NitroTPM and KMS, neither of which exists outside EC2, and
# the units of all secrets of services.kms-decrypt pointed at them, for tests.
#
# The NitroTPM stand-in is swtpm behind the kernel's vTPM proxy. It answers the
# AWS vendor command that requests an attestation document with an unsigned one
# carrying the requester's public key, and holds the NV indices that command
# exchanges its messages through itself, as swtpm's are too small for them. The
# KMS stand-in refuses requests without such a document, and encrypts the
# plaintext to its public key the way KMS does.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.kms-decrypt-fakes;
in
{
  imports = [ ./. ];

  options.kms-decrypt-fakes = {
    ciphertext = lib.mkOption {
      type = lib.types.str;
      description = ''
        Base64 encoded ciphertext that the KMS stand-in decrypts, with the key
        of {option}`services.kms-decrypt.keyId`. It refuses any other.
      '';
    };

    plaintextFile = lib.mkOption {
      type = lib.types.path;
      description = "File holding the plaintext of {option}`kms-decrypt-fakes.ciphertext`.";
    };
  };

  config = {
    systemd.services = lib.mkMerge [
      (lib.mapAttrs' (
        name: _:
        lib.nameValuePair "kms-decrypt-${name}" {
          after = [
            "fake-nitrotpm.service"
            "fake-kms.socket"
          ];
          requires = [
            "fake-nitrotpm.service"
            "fake-kms.socket"
          ];
          environment = {
            AWS_ENDPOINT_URL = "http://127.0.0.1:4566";
            AWS_REGION = "eu-central-1";
            AWS_ACCESS_KEY_ID = "fake";
            AWS_SECRET_ACCESS_KEY = "fake";
          };
        }
      ) config.services.kms-decrypt.secrets)
      {
        fake-nitrotpm = {
          description = "Stand-in for the NitroTPM";
          serviceConfig = {
            Type = "notify";
            ExecStart = "${
              pkgs.writers.writePython3 "fake-nitrotpm" {
                libraries = [ pkgs.python3Packages.cbor2 ];
              } ./fake-nitrotpm.py
            } ${lib.getExe' pkgs.swtpm "swtpm"}";
            RuntimeDirectory = "fake-nitrotpm";
            StateDirectory = "fake-nitrotpm";
          };
        };

        fake-kms = {
          description = "Stand-in for KMS";
          path = [ pkgs.openssl ];
          environment = {
            KEY_ID = config.services.kms-decrypt.keyId;
            CIPHERTEXT = cfg.ciphertext;
            PLAINTEXT_FILE = "${cfg.plaintextFile}";
          };
          serviceConfig = {
            ExecStart = pkgs.writers.writePython3 "fake-kms" {
              libraries = [ pkgs.python3Packages.cbor2 ];
            } ./fake-kms.py;
            RuntimeDirectory = "fake-kms";
            WorkingDirectory = "/run/fake-kms";
          };
        };
      }
    ];

    systemd.sockets.fake-kms = {
      wantedBy = [ "sockets.target" ];
      listenStreams = [ "127.0.0.1:4566" ];
    };

    boot.kernelModules = [ "tpm_vtpm_proxy" ];
  };
}
