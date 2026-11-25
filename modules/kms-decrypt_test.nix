# Runs the decryption end to end against stand-ins for the NitroTPM and KMS,
# neither of which exists outside EC2.
#
# The NitroTPM stand-in is swtpm behind the kernel's vTPM proxy. It answers the
# AWS vendor command that requests an attestation document with an unsigned one
# carrying the requester's public key, and holds the NV indices that command
# exchanges its messages through itself, as swtpm's are too small for them. The
# KMS stand-in refuses requests without such a document, and encrypts the
# plaintext to its public key the way KMS does.
#
# So this checks everything but the attestation itself: the credential reaching
# the tool, the request for an attestation document, the KMS request with the
# configured key, the plaintext unwrapped from the response and written byte for
# byte, and a refusal reported on the console without leaving an empty secret
# behind or wiping one decrypted before. Whether a real NitroTPM attestation
# document satisfies a real key policy only shows on EC2.
{ hostPkgs, lib, ... }:
let
  keyId = "arn:aws:kms:eu-central-1:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab";
  ciphertext = "Y2lwaGVydGV4dA==";
  # Not UTF-8, which the tool must pass through all the same.
  plaintext = ''\x00\xffsecret\n'';
in
{
  name = "kms-decrypt";

  globalTimeout = 300;

  nodes.machine =
    { pkgs, ... }:
    let
      againstFakes = {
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
      };
    in
    {
      imports = [ ./kms-decrypt ];

      # The test instrumentation forwards the whole journal to the console,
      # which would hide whether the module sends errors there itself.
      services.journald.settings.Journal.ForwardToConsole = lib.mkForce false;

      services.kms-decrypt = {
        inherit keyId;
        secrets.example = { };
        secrets.unknown = { };
      };

      environment.etc."credstore/kms.example" = {
        text = ciphertext;
        mode = "0400";
      };
      environment.etc."credstore/kms.unknown" = {
        text = "dW5rbm93bg==";
        mode = "0400";
      };

      systemd.services.kms-decrypt-example = againstFakes;
      systemd.services.kms-decrypt-unknown = againstFakes;

      boot.kernelModules = [ "tpm_vtpm_proxy" ];

      systemd.services.fake-nitrotpm = {
        description = "Stand-in for the NitroTPM";
        serviceConfig = {
          Type = "notify";
          ExecStart = "${
            pkgs.writers.writePython3 "fake-nitrotpm" {
              libraries = [ pkgs.python3Packages.cbor2 ];
            } ./kms-decrypt/fake-nitrotpm.py
          } ${lib.getExe' pkgs.swtpm "swtpm"}";
          RuntimeDirectory = "fake-nitrotpm";
          StateDirectory = "fake-nitrotpm";
        };
      };

      systemd.sockets.fake-kms = {
        wantedBy = [ "sockets.target" ];
        listenStreams = [ "127.0.0.1:4566" ];
      };
      systemd.services.fake-kms = {
        description = "Stand-in for KMS";
        path = [ pkgs.openssl ];
        environment = {
          KEY_ID = keyId;
          CIPHERTEXT = ciphertext;
          PLAINTEXT_FILE = pkgs.runCommand "plaintext" { } "printf '${plaintext}' > $out";
        };
        serviceConfig = {
          ExecStart = pkgs.writers.writePython3 "fake-kms" {
            libraries = [ pkgs.python3Packages.cbor2 ];
          } ./kms-decrypt/fake-kms.py;
          RuntimeDirectory = "fake-kms";
          WorkingDirectory = "/run/fake-kms";
        };
      };
    };

  testScript =
    { nodes, ... }:
    let
      # What the unit runs, which systems built with the bashless profile must
      # be able to run, too.
      closure = hostPkgs.closureInfo {
        rootPaths = [
          (hostPkgs.writeText "exec-start" nodes.machine.systemd.services.kms-decrypt-example.serviceConfig.ExecStart)
        ];
      };
    in
    ''
      with subtest("The unit runs without bash"):
          with open("${closure}/store-paths") as f:
              t.assertEqual([p for p in f.read().split() if "bash" in p], [])

      machine.wait_for_unit("kms-decrypt-example.service", timeout=120)

      with subtest("The secret is decrypted byte for byte"):
          machine.succeed(r"printf '${plaintext}' | cmp - /run/kms-decrypt/example")

      with subtest("Only root can read it"):
          t.assertEqual(machine.succeed("stat -c %a /run/kms-decrypt").strip(), "700")
          t.assertEqual(machine.succeed("stat -c %a /run/kms-decrypt/example").strip(), "600")

      with subtest("A refusal fails the unit and says why on the console"):
          machine.wait_until_succeeds("systemctl is-failed kms-decrypt-unknown.service", timeout=60)
          machine.wait_for_console_text("InvalidCiphertextException", timeout=30)
          machine.fail("test -e /run/kms-decrypt/unknown")

      with subtest("A refusal keeps the secret decrypted before"):
          machine.succeed(
              "printf dW5rbm93bg== > /tmp/unknown",
              "mount --bind /tmp/unknown /etc/credstore/kms.example",
          )
          machine.fail("systemctl restart kms-decrypt-example.service")
          machine.succeed(
              "umount /etc/credstore/kms.example",
              r"printf '${plaintext}' | cmp - /run/kms-decrypt/example",
          )
    '';
}
