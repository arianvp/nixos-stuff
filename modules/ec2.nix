# What a NixOS image needs on EC2 Nitro instances beyond what NixOS already
# does by default.
{
  # EC2 describes its hardware with ACPI.
  hardware.deviceTree.enable = false;

  # The network card, which the initrd needs for ../imds.
  boot.initrd.availableKernelModules = [ "ena" ];

  boot.kernelParams = [
    # `aws ec2 get-console-output` reads the first serial port.
    "console=ttyS0,115200n8"
    # Nothing answers PID 1 when it asks the serial console for its size, and
    # it waits for the answer before it does anything else.
    "systemd.tty.rows.console=24"
    "systemd.tty.columns.console=80"
    # EBS volumes are NVMe devices whose I/O can stall for longer than the
    # kernel's default 30 seconds, after which it fails the I/O.
    # https://docs.aws.amazon.com/ebs/latest/userguide/nvme-ebs-volumes.html#timeout-nvme-ebs-volumes
    "nvme_core.io_timeout=4294967295"
  ];
}
