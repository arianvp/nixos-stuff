# Runs the decryption end to end against the stand-ins for the NitroTPM and KMS
# of ./kms-decrypt/fakes.nix.
#
# So this checks everything but the attestation itself: the credential reaching
# the tool, the request for an attestation document, the KMS request with the
# configured key, the plaintext unwrapped from the response and written byte for
# byte, and a refusal reported on the console without leaving an empty secret
# behind or wiping one decrypted before. Whether a real NitroTPM attestation
# document satisfies a real key policy only shows on EC2.
{ hostPkgs, lib, ... }:
let
  ciphertext = "Y2lwaGVydGV4dA==";
  # Not UTF-8, which the tool must pass through all the same.
  plaintext = ''\x00\xffsecret\n'';
in
{
  name = "kms-decrypt";

  globalTimeout = 300;

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ ./kms-decrypt/fakes.nix ];

      # The test instrumentation forwards the whole journal to the console,
      # which would hide whether the module sends errors there itself.
      services.journald.settings.Journal.ForwardToConsole = lib.mkForce false;

      services.kms-decrypt = {
        keyId = "arn:aws:kms:eu-central-1:111122223333:key/1234abcd-12ab-34cd-56ef-1234567890ab";
        secrets.example = { };
        secrets.unknown = { };
      };

      kms-decrypt-fakes = {
        inherit ciphertext;
        plaintextFile = pkgs.runCommand "plaintext" { } "printf '${plaintext}' > $out";
      };

      environment.etc."credstore/kms.example" = {
        text = ciphertext;
        mode = "0400";
      };
      environment.etc."credstore/kms.unknown" = {
        text = "dW5rbm93bg==";
        mode = "0400";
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
