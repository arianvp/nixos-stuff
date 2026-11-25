# Kernel lockdown keeps even root from modifying the running kernel
# ("integrity"), and also from reading kernel memory ("confidentiality").
#
# A locked-down kernel only loads signed modules. ./kernel-certificates.nix
# builds a kernel that trusts the signatures of exactly this system's modules,
# but only the UKI (`system.build.uki`) boots it: booted any other way, the
# locked-down kernel loads no modules at all.
{ config, lib, ... }:
{
  imports = [ ./kernel-certificates.nix ];

  options.security.lockdown = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.enum [
        "integrity"
        "confidentiality"
      ]
    );
    default = null;
    description = ''
      How far to lock the kernel down: `integrity` keeps userspace, root
      included, from modifying the running kernel, through /dev/mem, kexec,
      unsigned modules and the like; `confidentiality` also keeps it from
      reading kernel memory. `null` leaves the kernel's default.
    '';
  };

  config = lib.mkIf (config.security.lockdown != null) {
    boot.kernelParams = [ "lockdown=${config.security.lockdown}" ];
  };
}
