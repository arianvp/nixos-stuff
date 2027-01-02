# Fixes for the QEMU that NixOS tests boot their VMs on.
final: prev: {
  # Without it, a guest can stall forever waiting for a device that QEMU
  # completes in a thread pool, such as the TPM: see the patch.
  qemu_test = prev.qemu_test.overrideAttrs (prevAttrs: {
    patches = prevAttrs.patches or [ ] ++ [ ./qemu-fdmon-io_uring-submit-rearmed-polls.patch ];
  });
}
