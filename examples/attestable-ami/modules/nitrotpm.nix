# Predicts the PCR values NitroTPM will report for the UKI, for use in a KMS key
# policy.
#
# Before leaving the initrd, systemd-pcrosseparator measures an "os-separator"
# event into PCR 4, 7 and 12, among others. It seals off what the firmware
# measured: whatever runs later can only extend the PCRs past it.
{ config, pkgs, ... }:
let
  nitrotpm-tools = pkgs.buildPackages.nitrotpm-tools.overrideAttrs (previousAttrs: {
    patches = previousAttrs.patches or [ ] ++ [
      # https://github.com/aws/NitroTPM-Tools/pull/48
      (pkgs.buildPackages.fetchpatch {
        name = "nitro-tpm-pcr-compute-systemd-pcrosseparator.patch";
        url = "https://github.com/aws/NitroTPM-Tools/commit/2d68a7f10f2b00f002d7ad66a8360585970f0368.patch";
        hash = "sha256-qPfJKnU3c2/B/yY2/nnR6oA27LshvXZPnVCfAeHj7WY=";
      })
    ];
  });
in
{
  boot.initrd.systemd.tpm2.pcrosseparator.enable = true;

  system.build.pcrs =
    pkgs.runCommand "${config.image.baseName}-pcrs.json" { nativeBuildInputs = [ nitrotpm-tools ]; }
      ''
        nitro-tpm-pcr-compute --image ${config.system.build.uki}/${config.system.boot.loader.ukiFile} \
          --systemd-pcrosseparator > $out
      '';
}
