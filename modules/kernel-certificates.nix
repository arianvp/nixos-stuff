# Builds a kernel whose built-in keyring trusts exactly this system's kernel
# modules, plus `boot.kernel.certificates`, and puts it in the system's UKI.
#
# Nixpkgs signs each module with its own kmodigest certificate, derived from
# the module's contents, so enrolling the certificates of this system's modules
# admits those and nothing else, while keeping the kernel reproducible.
# Upstream hash-based module verification would replace the certificates with
# a single root hash:
# https://lore.kernel.org/all/20260505-module-hashes-v5-0-e174a5a49fce@weissschuh.net/
#
# Only the UKI (`system.build.uki`) boots this kernel. NixOS takes the kernel
# of the system's toplevel and bootspec, which boot loaders and direct boot
# use, from `boot.kernelPackages.kernel`, with no option to point them at
# another image. Replacing that kernel isn't an option either: the modules the
# image holds the certificates of are built against it, so they would change
# with it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  kernel =
    (config.boot.kernelPackages.rebuildImage { inherit (config.system) modulesTree; }).overrideAttrs
      (previousAttrs: {
        moduleCertificates = pkgs.runCommand "kernel-certificates" { } ''
          cat ${previousAttrs.moduleCertificates} ${
            lib.concatMapStringsSep " " (certificate: "${certificate}") config.boot.kernel.certificates
          } > $out
        '';
      });
in
{
  options.boot.kernel.certificates = lib.mkOption {
    type = lib.types.listOf lib.types.path;
    default = [ ];
    description = ''
      DER encoded certificates to enroll, next to those of the system's kernel
      modules, in the built-in keyring of the kernel in `system.build.uki`.
      Only the UKI boots that kernel: boot loaders and direct boot take the
      kernel from the system's toplevel, which stays
      `boot.kernelPackages.kernel`, so the certificates have no effect there.
    '';
  };

  config = {
    system.build.kernelWithCertificates = "${kernel}/${config.system.boot.loader.kernelFile}";
    boot.uki.settings.UKI.Linux = config.system.build.kernelWithCertificates;
  };
}
