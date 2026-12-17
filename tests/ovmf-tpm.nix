# Boots the firmware with a TPM and checks that it gets as far as trying the
# boot options.
{
  name = "ovmf-tpm";

  nodes.machine.virtualisation = {
    directBoot.enable = false;
    useEFIBoot = true;
    tpm.enable = true;
  };

  testScript = ''
    machine.start()
    machine.wait_for_console_text("BdsDxe", timeout=60)
  '';
}
