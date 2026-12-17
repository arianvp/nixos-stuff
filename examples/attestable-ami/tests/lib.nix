# What the tests of the appliance share. They boot images of the appliance,
# byte for byte as they would be uploaded, under OVMF with a software TPM,
# next to a stand-in for EC2's DHCP and IMDS, and read the serial console, the
# only output the appliance has.
{ appliance }:
rec {
  # The image, with more NixOS modules if the test needs a variant.
  image =
    modules: (appliance.extendModules { inherit modules; }).config.system.build.images.attestable-ami;

  path = image: "${image}/${image.passthru.filePath}";

  # The nodes only provide the QEMU invocation; they boot an image's UKI from
  # the disk rather than a system of their own, with the image's Secure Boot
  # variables, which only allow that UKI.
  node =
    image:
    { lib, ... }:
    {
      virtualisation = {
        directBoot.enable = false;
        mountHostNixStore = false;
        useEFIBoot = true;
        efi.variables = image.passthru.config.system.build.ovmfSecureBootVariables;
        tpm.enable = true;
        # Only the test network, where the IMDS is.
        qemu.networkingOptions = lib.mkForce [ ];
        # What systemd's hwdb recognizes EC2 by.
        qemu.options = [ "-smbios type=0,vendor=AmazonEC2" ];
      };
    };

  # Stands in for EC2's DHCP and IMDSv2, serving `userData`, and routes the
  # appliance to the IMDS address.
  imds =
    userData:
    { config, ... }:
    {
      imports = [ ../../../modules/imds/fake.nix ];
      services.fake-imds.userData = userData;
      services.dnsmasq.settings.dhcp-option = "option:router,${config.networking.primaryIPAddress}";
    };

  # Test script code: `start_imds()`, `boot(machine, path)`, which boots a
  # machine from a throwaway copy-on-write copy of a raw disk image, and
  # helpers that read the console.
  bootScript = qemu: ''
    import os
    import re
    import subprocess
    import tempfile
    import time
    from datetime import timedelta

    disks = []

    def start_imds():
        imds.start()
        imds.wait_for_unit("fake-imds.service", timeout=60)
        imds.wait_for_unit("dnsmasq.service", timeout=60)

    def boot(machine, image):
        disk = tempfile.NamedTemporaryFile()
        subprocess.run(
            ["${qemu}/bin/qemu-img", "create", "-f", "qcow2", "-F", "raw", "-b", image, disk.name],
            check=True,
        )
        os.environ["NIX_DISK_IMAGE"] = disk.name
        machine.start(allow_reboot=False)
        disks.append(disk)

    # Waits until the console has shown every pattern, in any order: services
    # run in parallel, and wait_for_console_text consumes what it reads.
    def wait_for_console_texts(machine, *patterns, timeout=timedelta(minutes=2)):
        deadline = time.monotonic() + timeout.total_seconds()
        while True:
            console = machine.get_console_log()
            missing = [p for p in patterns if not re.search(p, console, re.MULTILINE)]
            if not missing:
                return console
            if time.monotonic() > deadline:
                raise Exception(f"console never showed {missing}")
            time.sleep(1)

    # The value of a SHA-384 PCR that the console shows.
    def pcr(machine, index):
        pattern = rf"pcr-sha384/{index}:(\w+)"
        match = re.search(pattern, wait_for_console_texts(machine, pattern))
        assert match
        return match[1].lower()
  '';
}
