# Packages ./e2e.py, which tests the example end to end on EC2, with the image
# it uploads.
#
# The KMS key only exists once the test runs, so its image pins an alias that
# the test points at the key, rather than the key's ARN. An administrator of
# the account could point the alias elsewhere, which is why real images pin
# the ARN.
{
  lib,
  writers,
  python3Packages,
  appliance,
}:
let
  alias = "alias/attestable-ami-e2e";

  image =
    (appliance.extendModules {
      modules = [ { services.kms-decrypt.keyId = lib.mkForce alias; } ];
    }).config.system.build.images.attestable-ami;
  inherit (image.passthru.config.system.build) pcrs predict-pcr12 secureBoot;

  inherit (appliance.config.nixpkgs) hostPlatform;
  # Enclaves need at least 4 vCPUs.
  instanceType = if hostPlatform.isAarch64 then "m7g.xlarge" else "m7i.xlarge";
in
writers.writePython3Bin "e2e"
  {
    libraries = with python3Packages; [
      # For credentials from `aws login`.
      awscrt
      boto3
      cryptography
    ];
    flakeIgnore = [ "E501" ];
  }
  (
    lib.replaceStrings
      [
        "@alias@"
        "@image@"
        "@pcrs@"
        "@predict_pcr12@"
        "@uefi_data@"
        "@architecture@"
        "@instance_type@"
      ]
      [
        alias
        "${image}/${image.passthru.filePath}"
        "${pcrs}"
        "${predict-pcr12}/bin/predict-pcr12"
        "${secureBoot}/uefi-data.aws"
        hostPlatform.linuxArch
        instanceType
      ]
      (builtins.readFile ./e2e.py)
  )
