# Predicts the PCR values NitroTPM reports once the initrd of the UKI in
# `system.build.uki` has measured the os-separator, as `system.build.pcrs`, a
# JSON file of the SHA-384 PCR values, for use in a KMS key policy.
#
# Before leaving the initrd, systemd-pcrosseparator measures an "os-separator"
# event into PCR 4, 7 and 12, among others. It seals off what the firmware
# measured: whatever runs later can only extend the PCRs past it, so it cannot
# bring them back to the predicted values.
#
# With ./imds enabled, systemd then measures the instance's user data into
# PCR 12. `system.build.predict-pcr12 <user data file>` prints the PCR 12 that
# results, so that a policy can bind the exact user data, too.
#
# With ./measured-boot.nix in the same image variant, the prediction includes
# PCR 11 as of the "ready" boot phase.
#
# With ./secure-boot.nix in the same image variant, PCR 7 is predicted for its
# Secure Boot variables.
#
# Add it to the image variant whose firmware boots the UKI, such as
# ./single-uki.nix, as the command line of that UKI pins the store of that
# image.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  nitrotpm-tools = pkgs.buildPackages.nitrotpm-tools.overrideAttrs (previousAttrs: {
    patches = previousAttrs.patches or [ ] ++ [
      # https://github.com/aws/NitroTPM-Tools/pull/48
      (pkgs.buildPackages.fetchpatch {
        name = "nitro-tpm-pcr-compute-systemd-pcrosseparator.patch";
        url = "https://github.com/aws/NitroTPM-Tools/commit/2d68a7f10f2b00f002d7ad66a8360585970f0368.patch";
        hash = "sha256-qPfJKnU3c2/B/yY2/nnR6oA27LshvXZPnVCfAeHj7WY=";
      })
      # EDK2 also measures a db entry that allowed an image by its hash into
      # PCR 7, not just one that allowed it by a certificate.
      ./nitro-tpm-pcr-compute-db-digests.patch
    ];
  });
in
{
  assertions = [
    {
      assertion = config.boot.initrd.systemd.tpm2.enable;
      message = "nitrotpm.nix predicts the os-separator that systemd-pcrosseparator measures in the initrd, which needs boot.initrd.systemd.tpm2.enable.";
    }
  ];

  boot.initrd.systemd.tpm2.pcrosseparator.enable = true;

  system.build.pcrs =
    pkgs.runCommand "${config.image.baseName}-pcrs.json"
      {
        nativeBuildInputs = [
          nitrotpm-tools
          pkgs.buildPackages.jq
        ];
      }
      (
        ''
          nitro-tpm-pcr-compute --image ${config.system.build.uki}/${config.system.boot.loader.ukiFile} \
            --systemd-pcrosseparator \
            ${
              lib.optionalString (config.system.build ? secureBoot) (
                let
                  inherit (config.system.build) secureBoot;
                in
                "--PK ${secureBoot}/PK.esl --db ${secureBoot}/db.esl --dbx ${secureBoot}/dbx.esl"
              )
            } \
            > $out
        ''
        + lib.optionalString (config.system.build ? pcr11) ''
          jq --slurpfile pcr11 ${config.system.build.pcr11} \
            '.Measurements.PCR11 = $pcr11[0].sha384[0].hash' $out > pcrs.json
          mv pcrs.json $out
        ''
      );

  system.build.predict-pcr12 = lib.mkIf (config.systemd.imds.enable or false) (
    pkgs.writers.writeDashBin "predict-pcr12" ''
      exec ${config.system.build.imds-userdata-pcr}/bin/imds-userdata-pcr sha384 \
        "$(${lib.getExe pkgs.jq} -r .Measurements.PCR12 ${config.system.build.pcrs})" "$1"
    ''
  );
}
