# Boots the image the way EC2 boots a volume freshly restored from a snapshot,
# with the store's metadata laid out in different ways, and reports how long
# each boot took and how much it had to fetch:
#
#   metazone   as the image is built: inodes and directories gathered in a
#              metadata zone (`mkfs.erofs --MZ`)
#   flat       metadata spread through the store
#   metabox    metadata compressed (`-m`), which needs the 48-bit layout
#
# The metadata zone is not combined with metadata compression: mkfs.erofs 1.9.4
# then writes images that fail fsck.erofs.
#
# EBS loads a restored volume lazily: the first read of a block fetches it from
# S3, later reads are local. The test reproduces this on the host, so that the
# guest boots the image unchanged:
#
#   qcow2 overlay, copy-on-read   the volume; holds what was fetched, in
#                                 snapshot-sized blocks
#   QEMU throttle group           the fetch bandwidth
#   nbdkit, delay filter          S3: every fetch waits before it is served
#   nbdkit, stats filter          counts the fetches
#
# Every bandwidth and latency is a test of its own, so that they run in
# parallel; within a test the variants take turns, so that load on the host
# hits them alike.
{
  appliance,
  lib,
  nbdkit,
  python3,
  runCommand,
  testers,
}:
let
  # Fetch bandwidths in MiB/s. AWS documents no default rate, only that it
  # fluctuates; 300 is the most Provisioned Rate for Volume Initialization buys.
  ratesMiBps = [
    300
    100
    25
  ];
  # Added to every first read of a block.
  latenciesMs = [
    5
    20
  ];
  # Boots per variant, rate and latency.
  runs = 3;
  # EBS snapshots store data in blocks of 512 KiB.
  blockSize = 512 * 1024;

  variant =
    modules:
    let
      config = (appliance.extendModules { inherit modules; }).config;
    in
    config.system.build.images.attestable-ami;

  # The console is the only output the appliance has. The timings are written
  # to it once the boot has finished, so that a slow serial console cannot
  # hold the boot up.
  bootReport =
    { config, ... }:
    let
      systemd = config.systemd.package;
    in
    {
      systemd.services.boot-report = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "exec";
          ExecStart = "-${systemd}/bin/systemctl is-system-running --wait --quiet";
          ExecStopPost = [
            "${systemd}/bin/journalctl -b -o short-monotonic --no-hostname -q _RUNTIME_SCOPE=initrd"
            "${systemd}/bin/systemd-analyze critical-chain --no-pager"
            "${systemd}/bin/systemd-analyze blame --no-pager"
            "${systemd}/bin/systemd-analyze --no-pager"
          ];
          StandardOutput = "journal+console";
        };
      };
    };

  mkfsOptions =
    f:
    let
      options = (variant [ ]).passthru.config.image.repart.mkfsOptions.erofs;
    in
    {
      image.modules.attestable-ami.image.repart.mkfsOptions.erofs = lib.mkForce (f options);
    };

  withoutMetazone = lib.remove "--MZ";

  images = {
    metazone = variant [ bootReport ];
    flat = variant [
      bootReport
      (mkfsOptions withoutMetazone)
    ];
    metabox = variant [
      bootReport
      (mkfsOptions (options: withoutMetazone options ++ [ "-m4096" ]))
    ];
  };

  benchmark =
    { rateMiBps, latencyMs }:
    testers.runNixOSTest {
      name = "attestable-ami-boot-benchmark-${toString rateMiBps}mibps-${toString latencyMs}ms";

      globalTimeout = 900;

      nodes.machine = {
        virtualisation = {
          directBoot.enable = false;
          mountHostNixStore = false;
          useEFIBoot = true;
          tpm.enable = true;
          qemu.drives = lib.mkForce [
            {
              name = "root";
              file = ''"$NIX_DISK_IMAGE"'';
              driveExtraOpts = {
                cache = "writeback";
                werror = "report";
                copy-on-read = "on";
              };
              deviceExtraOpts = {
                bootindex = "1";
                serial = "root";
              };
            }
          ];
          qemu.options = [
            "-object throttle-group,id=s3,x-bps-read=${toString (rateMiBps * 1024 * 1024)}"
          ];
        };
      };

      testScript =
        { nodes, ... }:
        ''
          import json
          import os
          import re
          import subprocess
          import tempfile
          import time
          from datetime import timedelta
          from pathlib import Path

          qemu_img = "${nodes.machine.virtualisation.qemu.package}/bin/qemu-img"
          nbdkit = "${lib.getExe nbdkit}"
          images = {
              ${lib.concatMapAttrsStringSep "\n    " (
                name: image: ''"${name}": "${image}/${image.passthru.filePath}",''
              ) images}
          }

          def seconds(span):
              return sum(
                  float(n) * {"min": 60, "s": 1, "ms": 1e-3, "us": 1e-6}[unit]
                  for n, unit in re.findall(r"([\d.]+)(min|ms|us|s)", span)
              )

          def boot(image):
              work = Path(tempfile.mkdtemp())
              socket = work / "s3.sock"
              stats = work / "stats"
              s3 = subprocess.Popen([
                  nbdkit, "--readonly", "--foreground", "--unix", socket,
                  "--filter=stats", "--filter=delay",
                  "file", image,
                  "delay-read=${toString latencyMs}ms", f"statsfile={stats}",
              ])
              while not socket.exists():
                  time.sleep(0.1)

              backing = {
                  "driver": "raw",
                  "file": {
                      "driver": "throttle",
                      "throttle-group": "s3",
                      "file": {"driver": "nbd", "server": {"type": "unix", "path": str(socket)}},
                  },
              }
              disk = work / "volume.qcow2"
              subprocess.run([
                  qemu_img, "create", "-f", "qcow2", "-u",
                  "-o", "cluster_size=${toString blockSize}",
                  "-b", "json:" + json.dumps(backing), "-F", "raw",
                  disk, str(Path(image).stat().st_size),
              ], check=True)
              os.environ["NIX_DISK_IMAGE"] = str(disk)

              machine.start(allow_reboot=False)
              machine.wait_for_console_text(
                  r"\.target reached after .* in userspace|Reached target Emergency Mode", timeout=timedelta(minutes=3)
              )
              console = machine.get_console_log()
              assert "Reached target Emergency Mode" not in console, "the boot ended in emergency mode"
              finished = re.findall(r"Startup finished in (.*) = (\S+?)\.?\s*$", console, re.M)[-1]
              machine.crash()

              s3.terminate()
              s3.wait()
              reads = re.search(r"^read: (\d+) ops, .*?, ([\d.]+) (\w+)", stats.read_text(), re.M)
              return {
                  "boot_s": seconds(finished[1]),
                  "phases": finished[0],
                  "fetches": int(reads[1]) if reads else 0,
                  "fetched": f"{reads[2]} {reads[3]}" if reads else "0",
              }

          results = []
          for run in range(${toString runs}):
              for name, image in images.items():
                  with subtest(f"{name}, run {run + 1}"):
                      result = {
                          "variant": name,
                          "rate_mibps": ${toString rateMiBps},
                          "latency_ms": ${toString latencyMs},
                          "run": run + 1,
                      }
                      result |= boot(image)
                      log.info(json.dumps(result))
                      results.append(result)

          (driver.out_dir / "results.json").write_text(json.dumps(results, indent=2))
        '';
    };

  benchmarks = lib.mapCartesianProduct benchmark {
    rateMiBps = ratesMiBps;
    latencyMs = latenciesMs;
  };
in
runCommand "attestable-ami-boot-benchmark"
  {
    nativeBuildInputs = [ python3 ];
    passthru = { inherit benchmarks; };
  }
  ''
    mkdir $out
    python3 - ${lib.concatMapStringsSep " " (b: "${b}/results.json") benchmarks} <<'EOF'
    import json
    import os
    import sys

    results = [r for path in sys.argv[1:] for r in json.load(open(path))]
    out = os.environ["out"]
    with open(f"{out}/results.json", "w") as f:
        json.dump(results, f, indent=2)

    variants = list(dict.fromkeys(r["variant"] for r in results))
    settings = list(dict.fromkeys((r["rate_mibps"], r["latency_ms"]) for r in results))
    lines = ["     rate  latency  variant    boot (median, s)  fetches  fetched"]
    for rate_mibps, latency_ms in settings:
        for name in variants:
            rs = [
                r for r in results
                if (r["variant"], r["rate_mibps"], r["latency_ms"]) == (name, rate_mibps, latency_ms)
            ]
            boots = sorted(r["boot_s"] for r in rs)
            lines.append(
                f"{rate_mibps:>3} MiB/s  {latency_ms:>4} ms  {name:<9}  {boots[len(boots) // 2]:>16.2f}  "
                f"{rs[0]['fetches']:>7}  {rs[0]['fetched']}"
            )
    with open(f"{out}/summary.txt", "w") as f:
        f.write("\n".join(lines) + "\n")
    EOF
    cat $out/summary.txt
  ''
