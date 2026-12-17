# Makes the kernel refuse to load any module that isn't signed by a certificate
# in its built-in keyring. With ./kernel-certificates.nix that keyring holds
# exactly the certificates of the system's own modules and
# `boot.kernel.certificates`, so a module built anywhere else doesn't load.
#
# Importing this module puts the kernel of ./kernel-certificates.nix into the
# system's UKI even while the option is off; only the option enforces the
# signatures.
{ config, lib, ... }:
{
  imports = [ ./kernel-certificates.nix ];

  options.security.enforceModuleSignatures = lib.mkOption {
    type = lib.types.bool;
    default = false;
    example = true;
    description = ''
      Whether to refuse kernel modules without a valid signature from a
      certificate in the kernel's built-in keyring, by setting
      `module.sig_enforce=1`. Boot the system through `system.build.uki`:
      only the kernel in it holds the certificates of the system's modules,
      so any other kernel refuses them all.
    '';
  };

  config = lib.mkIf config.security.enforceModuleSignatures {
    boot.kernelParams = [ "module.sig_enforce=1" ];
  };
}
