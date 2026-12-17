# Fixes for the QEMU and firmware that NixOS tests boot their VMs on.
final: prev: {
  # Without it, a guest can stall forever waiting for a device that QEMU
  # completes in a thread pool, such as the TPM: see the patch.
  qemu_test = prev.qemu_test.overrideAttrs (prevAttrs: {
    patches = prevAttrs.patches or [ ] ++ [ ./qemu-fdmon-io_uring-submit-rearmed-polls.patch ];
  });

  # edk2-stable202611 stopped mapping the TPM on arm64, so Tcg2ConfigPei takes
  # a synchronous exception on its first TPM access and no VM with a TPM boots.
  OVMFFull =
    if prev.stdenv.hostPlatform.isAarch64 && prev.OVMFFull.version == "202611" then
      prev.OVMFFull.overrideAttrs (prevAttrs: {
        patches = prevAttrs.patches ++ [
          (final.fetchpatch {
            url = "https://github.com/tianocore/edk2/commit/18200168f3a8ae07c5cbc446e2353073551698b5.patch";
            hash = "sha256-SY+0trXQPkjyzb1S8X0lEguBxzuSaLY/SGhU4bOiirg=";
          })
        ];
      })
    else
      prev.OVMFFull;
}
