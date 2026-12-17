{
  name = "ec2";

  nodes.machine = {
    imports = [ ./ec2.nix ];

    # An NVMe disk, which is how EBS volumes show up on Nitro instances.
    virtualisation.qemu.options = [
      "-blockdev driver=null-co,node-name=ebs,size=1073741824,read-zeroes=on"
      "-device nvme,drive=ebs,serial=vol0"
    ];
  };

  testScript = ''
    from datetime import timedelta

    machine.wait_for_unit("multi-user.target", timeout=timedelta(seconds=60))

    with subtest("The kernel logs to the first serial port"):
        t.assertIn("console=ttyS0,115200n8", machine.succeed("cat /proc/cmdline").split())

    with subtest("NVMe I/O never times out"):
        machine.wait_until_succeeds("test -b /dev/nvme0n1", timeout=timedelta(seconds=30))
        t.assertEqual(
            machine.succeed("cat /sys/module/nvme_core/parameters/io_timeout").strip(),
            "4294967295",
        )
        machine.succeed("dd if=/dev/nvme0n1 of=/dev/null bs=1M count=16 iflag=direct")
  '';
}
