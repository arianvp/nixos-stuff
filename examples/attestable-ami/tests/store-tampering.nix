# Flips one byte of the store on the disk and checks that dm-verity catches it
# when the kernel reads the block, and stops the machine rather than let it run
# on what it read.
{ appliance, ... }:
let
  t = import ./lib.nix { inherit appliance; };
  image = t.image [ ];
  inherit (image.passthru.config.image.repart) partitions verityStore;
  storeLabel = partitions.${verityStore.partitionIds.store}.repartConfig.Label;
in
{
  name = "attestable-ami-store-tampering";

  globalTimeout = 300;

  nodes.machine = t.node;

  testScript =
    { nodes, ... }:
    ''
      ${t.bootScript nodes.machine.virtualisation.qemu.package}
      import json
      import shutil

      with open("${image}/repart-output.json") as f:
          store = next(p for p in json.load(f) if p["label"] == "${storeLabel}")

      # The erofs superblock, which mounting the store reads first.
      tampered = tempfile.NamedTemporaryFile()
      shutil.copyfile("${t.path image}", tampered.name)
      with open(tampered.name, "r+b") as f:
          f.seek(store["offset"] + 1024)
          byte = f.read(1)[0]
          f.seek(store["offset"] + 1024)
          f.write(bytes([byte ^ 0xFF]))

      boot(machine, tampered.name)

      with subtest("dm-verity refuses the changed block"):
          machine.wait_for_console_text(
              r"verity: .*: data block \d+ is corrupted", timeout=timedelta(minutes=2)
          )

      with subtest("The kernel stops rather than go on"):
          machine.wait_for_console_text(r"Kernel panic - not syncing: dm-verity device corrupted")
    '';
}
