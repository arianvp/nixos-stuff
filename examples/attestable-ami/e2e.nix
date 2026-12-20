# Packages ./e2e.py, which tests the example end to end on EC2, with the image
# it uploads.
#
# The KMS keys only exist once the test runs, so its image pins aliases that
# the test points at the keys, rather than the keys' ARNs. An administrator of
# the account could point an alias elsewhere, which is why real images pin
# the ARNs.
{
  lib,
  writers,
  python3Packages,
  appliance,
}:
let
  alias = "alias/attestable-ami-e2e";
  sandboxAlias = "alias/attestable-ami-e2e-sandbox";

  image =
    (appliance.extendModules {
      modules = [
        {
          services.kms-decrypt.keyId = lib.mkForce alias;
          _module.args.guest = lib.mkForce (
            appliance._module.args.guest.extendModules {
              modules = [ { services.kms-decrypt.keyId = lib.mkForce sandboxAlias; } ];
            }
          );
        }
      ];
    }).config.system.build.images.attestable-ami;
  inherit (image.passthru.config.system.build)
    pcrs
    predict-pcr12
    secureBoot
    nitro-sandbox-image
    ;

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
        "@sandbox_alias@"
        "@image@"
        "@pcrs@"
        "@sandbox_pcrs@"
        "@predict_pcr12@"
        "@uefi_data@"
        "@architecture@"
        "@instance_type@"
      ]
      [
        alias
        sandboxAlias
        "${image}/${image.passthru.filePath}"
        "${pcrs}"
        "${nitro-sandbox-image}/pcrs.json"
        "${predict-pcr12}/bin/predict-pcr12"
        "${secureBoot}/uefi-data.aws"
        hostPlatform.linuxArch
        instanceType
      ]
      (builtins.readFile ./e2e.py)
  )
