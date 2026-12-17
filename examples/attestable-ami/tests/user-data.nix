# Boots the image with user data other than the user data a key policy was
# written for, and checks that PCR12 shows it: systemd measures the user data
# before it imports credentials from it, so a policy that binds the PCR12 that
# `system.build.predict-pcr12` predicts binds the exact user data, and KMS
# refuses an instance that was launched with any other.
{
  appliance,
  hostPkgs,
  ...
}:
let
  t = import ./lib.nix { inherit appliance; };
  image = t.image [ ];

  userData =
    text:
    hostPkgs.writeText "user-data" (
      builtins.toJSON {
        "systemd.credentials" = [
          {
            name = "kms.example";
            inherit text;
          }
        ];
      }
    );
  policyUserData = userData "Y2lwaGVydGV4dA==";
  otherUserData = userData "b3RoZXIgY2lwaGVydGV4dA==";
in
{
  name = "attestable-ami-user-data";

  globalTimeout = 300;

  nodes = {
    imds = t.imds otherUserData;
    machine = t.node image;
  };

  testScript =
    { nodes, ... }:
    ''
      ${t.bootScript nodes.machine.virtualisation.qemu.package}

      def predict(user_data):
          return subprocess.run(
              ["${image.passthru.config.system.build.predict-pcr12}/bin/predict-pcr12", user_data],
              check=True, capture_output=True, text=True,
          ).stdout.strip().lower()

      policy = predict("${policyUserData}")
      other = predict("${otherUserData}")

      start_imds()
      boot(machine, "${t.path image}")

      with subtest("PCR12 measures the user data the instance got"):
          measured = pcr(machine, 12)
          assert measured == other, f"PCR12 is {measured}, predicted {other}"

      with subtest("It doesn't match what the policy binds"):
          assert measured != policy
    '';
}
