# Boots the firmware of many VMs with a TPM at once, a few times over, up to
# where it starts the boot loader. On the way it measures the disk and the
# loader into the TPM and writes boot variables, while its network card keeps
# QEMU's main loop busy: a lost wakeup stalls it for good. Without the fix, a
# few of the 40 VMs stall in the first round.
{ lib, pkgs, ... }:
let
  disk =
    pkgs.runCommand "esp.img"
      {
        nativeBuildInputs = [
          pkgs.dosfstools
          pkgs.mtools
          pkgs.util-linux
        ];
      }
      ''
        truncate -s 64M $out
        echo 'label: gpt
        start=2048, type=uefi' | sfdisk $out
        truncate -s 62M esp
        mkfs.vfat esp
        mmd -i esp ::/EFI ::/EFI/BOOT
        mcopy -i esp ${pkgs.systemd}/lib/systemd/boot/efi/systemd-boot${pkgs.stdenv.hostPlatform.efiArch}.efi ::/EFI/BOOT/BOOT${lib.toUpper pkgs.stdenv.hostPlatform.efiArch}.EFI
        dd if=esp of=$out bs=512 seek=2048 conv=notrunc
      '';
in
{
  name = "qemu-lost-wakeup";

  nodes = lib.listToAttrs (
    map (
      i:
      lib.nameValuePair "machine${toString i}" {
        virtualisation = {
          directBoot.enable = false;
          mountHostNixStore = false;
          useEFIBoot = true;
          tpm.enable = true;
          memorySize = 256;
          # One switch each: a switch takes fewer than 40 VMs.
          vlans = [ i ];
          qemu.networkingOptions = lib.mkForce [ ];
        };
      }
    ) (lib.range 1 40)
  );

  testScript =
    { nodes, ... }:
    ''
      import os
      import subprocess
      import tempfile
      import time

      for round in range(1, 4):
          disks = []
          for m in machines_qemu:
              disk = tempfile.NamedTemporaryFile()
              subprocess.run(
                  ["${nodes.machine1.virtualisation.qemu.package}/bin/qemu-img", "create", "-q", "-f", "qcow2", "-F", "raw", "-b", "${disk}", disk.name],
                  check=True,
              )
              os.environ["NIX_DISK_IMAGE"] = disk.name
              m.start()
              disks.append(disk)
          deadline = time.monotonic() + 30
          waiting = list(machines_qemu)
          while waiting:
              for m in [m for m in waiting if "BdsDxe: starting" in m.get_console_log()]:
                  # The firmware resets once the boot loader gives up, and
                  # QEMU then exits on its own.
                  try:
                      m.crash()
                  except BrokenPipeError:
                      m.wait_for_shutdown()
                  waiting.remove(m)
              assert time.monotonic() < deadline, f"round {round}: {[m.name for m in waiting]} stalled in the firmware"
              time.sleep(0.2)
    '';
}
