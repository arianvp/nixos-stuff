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
#
# x86's bzImage decompresses itself, but arm64's Image doesn't, and makes up
# most of the UKI. A kernel built with EFI_ZBOOT, as nixpkgs builds arm64
# kernels, has a further target, vmlinuz.efi: an EFI application that
# decompresses the kernel, a fraction of the size, which the UKI carries as is
# since it is a valid PE image.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.boot.kernelPackages) kernel;

  zboot =
    kernel.config.isYes "EFI_ZBOOT"
    || ((kernel.configfile.structuredConfig or { }).EFI_ZBOOT.tristate or null) == "y";

  image =
    (config.boot.kernelPackages.rebuildImage {
      inherit (config.system) modulesTree;
      target = config.boot.kernel.imageTarget;
    }).overrideAttrs
      (previousAttrs: {
        moduleCertificates = pkgs.runCommand "kernel-certificates" { } ''
          cat ${previousAttrs.moduleCertificates} ${
            lib.concatMapStringsSep " " (certificate: "${certificate}") config.boot.kernel.certificates
          } > $out
        '';
      });
in
{
  options.boot.kernel = {
    certificates = lib.mkOption {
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

    imageTarget = lib.mkOption {
      type = lib.types.str;
      default = if zboot then "vmlinuz.efi" else kernel.target;
      defaultText = lib.literalMD ''
        `"vmlinuz.efi"` if the kernel is known to be built with `EFI_ZBOOT`,
        `boot.kernelPackages.kernel.target` otherwise
      '';
      example = "Image";
      description = ''
        The make target of the kernel image in `system.build.uki`, the one
        that carries `boot.kernel.certificates`. `vmlinuz.efi`, the target of
        a kernel built with `EFI_ZBOOT`, decompresses itself and so is much
        smaller than arm64's `Image`. `EFI_ZBOOT` is detected from the settings
        a nixpkgs kernel was generated from, or from the configuration of a
        `linuxManualConfig` kernel when that can be read; set this option for
        a kernel it isn't detected for.
      '';
    };
  };

  config = {
    system.build.kernelWithCertificates = "${image}/${config.boot.kernel.imageTarget}";
    boot.uki.settings.UKI.Linux = config.system.build.kernelWithCertificates;
  };
}
