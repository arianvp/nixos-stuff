# Boots the image, byte for byte as it would be uploaded, with user data from
# a stand-in for IMDS, and checks that the firmware and systemd measured
# exactly what `system.build.pcrs` and `system.build.predict-pcr12` predicted,
# and that the kernel is locked down and IPE enforced.
#
# KMS only releases secrets to a real NitroTPM, so a variant of the image gets
# its TLS key from a CA of the test instead, and the test checks that it
# serves HTTPS with the certificate from the user data.
{
  appliance,
  hostPkgs,
  lib,
  ...
}:
let
  t = import ./lib.nix { inherit appliance; };
  image = t.image [ ];

  # A CA, and a certificate for a key whose private half the CA never sees,
  # like one from `aws kms generate-data-key-pair-without-plaintext`.
  pki = hostPkgs.runCommand "pki" { nativeBuildInputs = [ hostPkgs.openssl ]; } ''
    mkdir $out && cd $out
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -outform DER -out key.der
    openssl pkey -inform DER -in key.der -pubout -out key.pub
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
      -keyout ca.key -out ca.pem -subj /CN=ca -days 1
    echo subjectAltName=IP:192.168.1.10 > extensions
    openssl x509 -new -force_pubkey key.pub -subj /CN=appliance \
      -extfile extensions -CA ca.pem -CAkey ca.key -days 1 -out cert.pem
  '';

  userData = hostPkgs.runCommand "user-data" { nativeBuildInputs = [ hostPkgs.jq ]; } ''
    jq --null-input --join-output --rawfile certificate ${pki}/cert.pem '{"systemd.credentials": [
      {name: "kms.example", text: "Y2lwaGVydGV4dA=="},
      {name: "kms.tls-identity", text: "Y2lwaGVydGV4dA=="},
      {name: "tls-identity.certificate", text: $certificate}
    ]}' > $out
  '';

  tlsImage = t.image [
    (
      { pkgs, ... }:
      {
        systemd.services.kms-decrypt-tls-identity.serviceConfig.ExecStart =
          lib.mkForce "${pkgs.coreutils}/bin/cp ${pki}/key.der /run/kms-decrypt/tls-identity";
      }
    )
  ];
in
{
  name = "attestable-ami-measured-boot";

  globalTimeout = 300;

  nodes = {
    imds =
      { nodes, pkgs, ... }:
      {
        imports = [ (t.imds userData) ];
        environment.systemPackages = [ pkgs.curl ];
        # The MAC the test driver gives the TLS variant.
        services.dnsmasq.settings.dhcp-host = "52:54:00:12:01:${
          lib.fixedWidthString 2 "0" (lib.toHexString nodes.tls.virtualisation.test.nodeNumber)
        },192.168.1.10";
      };
    machine = t.node image;
    tls = t.node tlsImage;
  };

  testScript =
    { nodes, ... }:
    ''
      ${t.bootScript nodes.machine.virtualisation.qemu.package}
      import json

      with open("${image.passthru.config.system.build.pcrs}") as f:
          expected = json.load(f)["Measurements"]

      # After the os-separator, systemd measures the user data into PCR 12.
      expected["PCR12"] = subprocess.run(
          ["${image.passthru.config.system.build.predict-pcr12}/bin/predict-pcr12", "${userData}"],
          check=True, capture_output=True, text=True,
      ).stdout.strip()

      start_imds()
      boot(machine, "${t.path image}")
      boot(tls, "${t.path tlsImage}")

      for index in (4, 7, 11, 12):
          with subtest(f"PCR{index} matches the prediction"):
              measured = pcr(machine, index)
              predicted = expected[f"PCR{index}"].lower()
              assert measured == predicted, f"PCR{index} is {measured}, predicted {predicted}"

      with subtest("The kernel is locked down and IPE enforces its policy"):
          wait_for_console_texts(
              machine,
              r"lockdown:.*\[confidentiality\]",
              r"ipe/enforce:1",
              r"ipe/policies/nixos/active:1",
          )

      with subtest("The image serves TLS with the key the CA certified"):
          imds.wait_until_succeeds(
              "curl --fail --silent --cacert ${pki}/ca.pem https://192.168.1.10/"
              " | grep 'served by an attested image'",
              timeout=120,
          )
    '';
}
