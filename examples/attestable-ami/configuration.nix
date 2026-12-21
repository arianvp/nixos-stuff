# The appliance: the modules of ../../modules put together for EC2. KMS only
# releases its secret and its TLS key to an instance running this very image
# with the user data the key policy names. It also launches the Nitro Sandbox
# of ./sandbox.nix, with a network through which the sandbox asks KMS for a
# secret of its own, which KMS releases to that sandbox only.
{ lib, guest, ... }:
{
  imports = [
    ../../modules/appliance.nix
    ../../modules/boot-state.nix
    ../../modules/ec2.nix
    ../../modules/imds
    ../../modules/kms-decrypt
    ../../modules/lockdown.nix
    ../../modules/module-signing.nix
    ../../modules/nitro-sandbox
    ../../modules/tls-identity.nix
  ];

  image.modules.attestable-ami.imports = [
    ../../modules/single-uki.nix
    ../../modules/secure-boot.nix
    ../../modules/ipe.nix
    ../../modules/measured-boot.nix
    ../../modules/nitrotpm.nix
  ];

  system.image = {
    id = "attestable-ami";
    version = "1";
  };

  # Not needed on EC2, but lets the tests boot the very image that gets
  # uploaded.
  boot.initrd.availableKernelModules = [
    "virtio_pci"
    "virtio_blk"
    "virtio_net"
  ];

  security.enforceModuleSignatures = true;
  security.lockdown = "confidentiality";

  systemd.imds.enable = true;

  services.log-boot-state = {
    enable = true;
    # NitroTPM measures into the SHA-384 bank.
    pcrBank = "sha384";
    pcrs = [
      4
      7
      11
      12
    ];
  };

  # Decrypts the `kms.example` credential from the user data to
  # /run/kms-decrypt/example.
  services.kms-decrypt = {
    keyId = lib.fileContents ./kms-key-arn.txt;
    secrets.example = { };
  };

  services.tls-identity = {
    enable = true;
    services = [ "nginx" ];
  };

  services.nginx = {
    enable = true;
    virtualHosts.default = {
      default = true;
      onlySSL = true;
      sslCertificate = "/run/credentials/nginx.service/tls-identity.crt";
      sslCertificateKey = "/run/credentials/nginx.service/tls-identity.key";
      locations."/".return = "200 'served by an attested image\\n'";
    };
  };
  # Only checks the configuration, which the build already did, and is a
  # shell script.
  systemd.services.nginx.preStart = lib.mkForce "";

  services.nitro-sandbox = guest.config.system.build.nitro-sandbox // {
    enable = true;
    logPort = 5000;
    network.enable = true;
  };

  system.stateVersion = "26.05";
}
