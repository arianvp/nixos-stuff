# Puts the kernel of ./kernel-certificates.nix, which trusts exactly this
# system's modules, in the system's toplevel and bootspec, where bootloader
# installers such as lanzaboote's take the kernel from. Otherwise only
# `system.build.uki` boots it.
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  kernel = config.system.build.kernelWithCertificates;
in
{
  imports = [ ./kernel-certificates.nix ];

  system.systemBuilderCommands = lib.mkAfter ''
    ln -sfn ${kernel} $out/kernel
  '';

  boot.bootspec.writer = lib.mkForce ''
    ${options.boot.bootspec.writer.default}
    ${lib.getExe pkgs.buildPackages.jq} --sort-keys --arg kernel ${kernel} \
      '."org.nixos.bootspec.v1".kernel = $kernel' \
      $out/boot.json > boot.json
    mv boot.json $out/boot.json
  '';
}
