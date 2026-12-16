# What the tests in this directory share. They boot images of the appliance,
# byte for byte as they would be uploaded, under OVMF with a software TPM, and
# read the serial console, the only output the appliance has.
{ appliance }:
rec {
  # The image, with more NixOS modules if the test needs a variant.
  image =
    modules:
    (appliance.extendModules { inherit modules; }).config.system.build.images.attestable-ami;

  # A NixOS module for a variant that tries something at boot. The console
  # then shows "Finished <description>" if it worked, or "Failed to start
  # <description>" and the command's error if it didn't.
  attempt =
    name: description: command:
    {
      systemd.services.${name} = {
        inherit description;
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = command;
          StandardOutput = "journal+console";
          StandardError = "journal+console";
        };
      };
    };

  # The nodes only provide the QEMU invocation; they boot an image's UKI from
  # the disk rather than a system of their own.
  node =
    { lib, ... }:
    {
      virtualisation = {
        directBoot.enable = false;
        mountHostNixStore = false;
        useEFIBoot = true;
        tpm.enable = true;
        qemu.networkingOptions = lib.mkForce [ ];
      };
    };

  # Test script code: `boot(machine, path)` boots a machine from a throwaway
  # copy-on-write copy of a raw disk image.
  bootScript = qemu: ''
    import os
    import re
    import subprocess
    import tempfile
    import time
    from datetime import timedelta

    disks = []

    def boot(machine, image, allow_reboot=False):
        disk = tempfile.NamedTemporaryFile()
        subprocess.run(
            ["${qemu}/bin/qemu-img", "create", "-f", "qcow2", "-F", "raw", "-b", image, disk.name],
            check=True,
        )
        os.environ["NIX_DISK_IMAGE"] = disk.name
        machine.start(allow_reboot=allow_reboot)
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
  '';

  path = image: "${image}/${image.passthru.filePath}";
}
