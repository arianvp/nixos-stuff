# Serves HTTPS with a key that comes out of KMS, against the stand-ins for the
# NitroTPM and KMS of ./kms-decrypt/fakes.nix, and checks that a client trusting
# only the CA accepts the connection. The handshake proves the server holds the
# private half of the certified key, which only the decrypted plaintext
# carries. It also checks that the key's directory stays root's, and that the
# services do not come back up when KMS refuses the key.
{
  name = "tls-identity";

  globalTimeout = 300;

  nodes.machine =
    { pkgs, ... }:
    let
      # A CA, and a certificate for a key whose private half the CA never sees,
      # like one from `aws kms generate-data-key-pair-without-plaintext`.
      pki = pkgs.runCommand "pki" { nativeBuildInputs = [ pkgs.openssl ]; } ''
        mkdir $out && cd $out
        openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -outform DER -out key.der
        openssl pkey -inform DER -in key.der -pubout -out key.pub
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
          -keyout ca.key -out ca.pem -subj /CN=ca -days 1
        echo subjectAltName=DNS:machine > extensions
        openssl x509 -new -force_pubkey key.pub -subj /CN=machine \
          -extfile extensions -CA ca.pem -CAkey ca.key -days 1 -out cert.pem
      '';
      ciphertext = "Y2lwaGVydGV4dA==";
    in
    {
      imports = [
        ./tls-identity.nix
        ./kms-decrypt/fakes.nix
      ];

      services.kms-decrypt.keyId = "arn:aws:kms:eu-central-1:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab";
      services.tls-identity = {
        enable = true;
        services = [ "nginx" ];
      };

      kms-decrypt-fakes = {
        inherit ciphertext;
        plaintextFile = "${pki}/key.der";
      };

      environment.etc."credstore/kms.tls-identity" = {
        text = ciphertext;
        mode = "0400";
      };
      environment.etc."credstore/tls-identity.certificate".source = "${pki}/cert.pem";
      environment.etc."ca.pem".source = "${pki}/ca.pem";
      environment.systemPackages = [ pkgs.curl ];

      services.nginx = {
        enable = true;
        virtualHosts.machine = {
          onlySSL = true;
          sslCertificate = "/run/credentials/nginx.service/tls-identity.crt";
          sslCertificateKey = "/run/credentials/nginx.service/tls-identity.key";
          locations."/".return = "200 'hello'";
        };
      };
    };

  testScript = ''
    machine.wait_for_unit("nginx.service", timeout=120)

    with subtest("A client trusting the CA accepts the decrypted key"):
        t.assertEqual(
            machine.wait_until_succeeds(
                "curl --fail --silent --cacert /etc/ca.pem https://machine/", timeout=30
            ),
            "hello",
        )

    with subtest("Only root can read the key"):
        t.assertEqual(machine.succeed("stat -c %a /run/tls-identity").strip(), "700")

    with subtest("Nothing serves when KMS refuses the key"):
        machine.succeed(
            "printf dW5rbm93bg== > /tmp/unknown",
            "mount --bind /tmp/unknown /etc/credstore/kms.tls-identity",
        )
        machine.fail("systemctl restart kms-decrypt-tls-identity.service")
        machine.fail("systemctl is-active tls-identity.service")
        machine.fail("systemctl is-active nginx.service")
        machine.fail("systemctl start nginx.service")
        machine.fail("curl --silent --cacert /etc/ca.pem https://machine/")

    with subtest("It serves again once KMS releases the key"):
        machine.succeed(
            "umount /etc/credstore/kms.tls-identity",
            "systemctl start nginx.service",
            "curl --fail --silent --cacert /etc/ca.pem https://machine/",
        )
  '';
}
