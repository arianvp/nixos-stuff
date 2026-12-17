# Predicts the PCR values NitroTPM reports once the firmware has booted the
# UKI in `system.build.uki`, as `system.build.pcrs`, a JSON file of the
# SHA-384 PCR values, for use in a KMS key policy.
#
# Add it to the image variant whose firmware boots the UKI, such as
# ./single-uki.nix, as the command line of that UKI pins the store of that
# image.
{ config, pkgs, ... }:
{
  system.build.pcrs =
    pkgs.runCommand "${config.image.baseName}-pcrs.json"
      { nativeBuildInputs = [ pkgs.buildPackages.nitrotpm-tools ]; }
      ''
        nitro-tpm-pcr-compute --image ${config.system.build.uki}/${config.system.boot.loader.ukiFile} > $out
      '';
}
