# Gives services a TLS identity whose private key only ever exists on an
# attested instance.
#
# Nobody generates the key on their own machine: `aws kms
# generate-data-key-pair-without-plaintext` returns its public half, and its
# private half encrypted under the KMS key of services.kms-decrypt. A CA
# certifies the public half, without a CSR, as nobody can sign one, and the
# certificate and the encrypted private half arrive as credentials. KMS only
# releases the private half to an instance whose attestation satisfies the key
# policy, so whoever trusts the CA knows they are talking to such an instance.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.tls-identity;
in
{
  imports = [ ./kms-decrypt ];

  options.services.tls-identity = {
    enable = lib.mkEnableOption "a TLS key that KMS only releases to an attested instance";

    keyCredential = lib.mkOption {
      type = lib.types.str;
      default = "kms.tls-identity";
      description = ''
        Credential holding the encrypted private key: the base64 encoded
        `PrivateKeyCiphertextBlob` of `aws kms
        generate-data-key-pair-without-plaintext`, under the key of
        {option}`services.kms-decrypt.keyId`.
      '';
    };

    certificateCredential = lib.mkOption {
      type = lib.types.str;
      default = "tls-identity.certificate";
      description = "Credential holding the PEM encoded certificate chain for the key.";
    };

    services = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "nginx" ];
      description = ''
        Services that get the key and the certificate chain as the PEM encoded
        credentials `tls-identity.key` and `tls-identity.crt`, e.g. in
        {file}`/run/credentials/nginx.service/tls-identity.key`. They only
        start once the key is decrypted.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.kms-decrypt.secrets.tls-identity.credential = cfg.keyCredential;

    systemd.services = lib.mkMerge [
      {
        # KMS returns the private key as DER, and TLS servers want PEM.
        tls-identity = {
          description = "Convert the TLS identity's key to PEM";
          requires = [ "kms-decrypt-tls-identity.service" ];
          after = [ "kms-decrypt-tls-identity.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            LoadCredential = "der:/run/kms-decrypt/tls-identity";
            ExecStart = "${lib.getExe pkgs.openssl} pkey -inform DER -in %d/der -out /run/tls-identity/key.pem";
            RuntimeDirectory = "tls-identity";
            RuntimeDirectoryMode = "0700";
            UMask = "0077";
          };
        };
      }
      (lib.genAttrs cfg.services (_: {
        requires = [ "tls-identity.service" ];
        after = [ "tls-identity.service" ];
        serviceConfig.LoadCredential = [
          "tls-identity.key:/run/tls-identity/key.pem"
          "tls-identity.crt:${cfg.certificateCredential}"
        ];
      }))
    ];
  };
}
