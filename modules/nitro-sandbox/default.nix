# A Nitro Sandbox is a lightweight VM that the Nitro hypervisor runs next to
# its parent EC2 instance, not nested inside it. This makes the machine a
# parent: it runs a kernel with AWS's extension of the Nitro Enclaves driver,
# reserves the memory pool sandboxes run in, launches a sandbox at boot with
# Firecracker, and can print what the sandbox sends over vsock to the console.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.nitro-sandbox;
  source = pkgs.callPackage ./source.nix { };

  firecrackerConfig =
    pkgs.runCommand "nitro-sandbox.json"
      {
        nativeBuildInputs = [ pkgs.buildPackages.jq ];
        config = builtins.toJSON {
          boot-source = {
            kernel_image_path = cfg.kernel;
          }
          // lib.optionalAttrs (cfg.initrd != null) { initrd_path = cfg.initrd; };
          machine-config = {
            vcpu_count = cfg.vcpus;
            mem_size_mib = cfg.memory;
          };
          drives = lib.mapAttrsToList (name: drive: {
            drive_id = name;
            path_on_host = drive.path;
            is_root_device = false;
            is_read_only = drive.readOnly;
          }) cfg.drives;
          vsock = {
            guest_cid = 3;
            uds_path = cfg.vsockSocket;
          };
          # Makes it a sandbox rather than a KVM microVM. Confidential mode,
          # the default, keeps the sandbox's memory out of the parent's reach.
          enclave.cpu_overcommit = true;
        };
        passAsFile = [ "config" ];
      }
      ''
        jq --rawfile cmdline ${cfg.cmdline} '."boot-source".boot_args = $cmdline' \
          $configPath > $out
      '';
in
{
  options.services.nitro-sandbox = {
    enable = lib.mkEnableOption "launching a Nitro Sandbox at boot";

    kernel = lib.mkOption {
      type = lib.types.path;
      description = ''
        The sandbox's kernel image. Sandboxes boot through UEFI, so it needs
        an EFI stub: a bzImage on x86_64, an Image on aarch64.
      '';
    };

    initrd = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "The sandbox's initrd.";
    };

    cmdline = lib.mkOption {
      type = lib.types.path;
      example = lib.literalExpression ''pkgs.writeText "cmdline" "console=ttyS0"'';
      description = ''
        A file with the sandbox's kernel command line, so that it can be
        computed at build time, for example to pin a dm-verity root hash.
        The sandbox measures it along with the kernel and the initrd.
      '';
    };

    drives = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            path = lib.mkOption {
              type = lib.types.path;
              description = "The image the drive is backed by.";
            };
            readOnly = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether the sandbox may only read the drive.";
            };
          };
        }
      );
      default = { };
      description = ''
        Virtio block devices of the sandbox, by drive ID. The sandbox sees
        them in the order of their IDs: the first ID is `/dev/vda`.
      '';
    };

    vcpus = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1;
      description = "The number of vCPUs of the sandbox.";
    };

    memory = lib.mkOption {
      type = lib.types.ints.positive;
      default = 512;
      description = "The memory of the sandbox in MiB.";
    };

    memoryPool = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2048;
      description = ''
        The size in MiB of the memory pool that the parent reserves at boot
        and sandboxes get their memory from. It must hold the sandbox's
        {option}`services.nitro-sandbox.memory`.
      '';
    };

    vsockSocket = lib.mkOption {
      type = lib.types.pathWith {
        inStore = false;
        absolute = true;
      };
      default = "/run/nitro-sandbox/v.sock";
      description = ''
        The Unix socket that stands for the sandbox's vsock device on the
        parent. The parent connects to the sandbox's port N here, and the
        sandbox's connections to the parent's (CID 2) port N arrive at
        `<vsockSocket>_N`.
      '';
    };

    logPort = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.u32;
      default = null;
      example = 5000;
      description = ''
        A vsock port of the parent on which to print whatever the sandbox
        sends to the parent's journal and console.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.memory <= cfg.memoryPool;
        message = "services.nitro-sandbox.memory (${toString cfg.memory} MiB) does not fit in services.nitro-sandbox.memoryPool (${toString cfg.memoryPool} MiB).";
      }
    ];

    boot.kernelPackages = pkgs.linuxPackagesFor (
      pkgs.linuxKernel.kernels.linux_6_18.override {
        argsOverride = {
          inherit (source) version src;
          modDirVersion = source.version;
        };
      }
    );
    boot.kernelPatches = source.kernelPatches ++ [
      {
        name = "nitro-enclaves-config";
        patch = null;
        structuredExtraConfig = with lib.kernel; {
          # Built in, to reserve the memory pool early in boot.
          NITRO_ENCLAVES = yes;
          PARAVIRT_GUEST_CLOCK = yes;
        };
      }
    ];
    boot.kernelParams = [ "nitro_enclaves.mempool=${toString cfg.memoryPool}M@0" ];

    systemd.sockets.nitro-sandbox-log = lib.mkIf (cfg.logPort != null) {
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = "${cfg.vsockSocket}_${toString cfg.logPort}";
        Accept = true;
      };
    };
    systemd.services."nitro-sandbox-log@" = lib.mkIf (cfg.logPort != null) {
      description = "Print what the Nitro Sandbox sends";
      serviceConfig = {
        ExecStart = "${pkgs.coreutils}/bin/cat";
        StandardInput = "socket";
        StandardOutput = "journal+console";
      };
    };

    systemd.services.nitro-sandbox = {
      description = "Nitro Sandbox";
      wantedBy = [ "multi-user.target" ];
      after = [ "sockets.target" ];
      # Only on instances launched with enclaves enabled.
      unitConfig.ConditionPathExists = "/dev/nitro_enclaves";
      serviceConfig = {
        Type = "exec";
        # Firecracker binds the socket itself and refuses to reuse one a
        # previous run left behind.
        ExecStartPre = [
          "${pkgs.coreutils}/bin/mkdir -p ${dirOf cfg.vsockSocket}"
          "${pkgs.coreutils}/bin/rm -f ${cfg.vsockSocket}"
        ];
        ExecStart = "${lib.getExe pkgs.firecracker} --no-api --config-file ${firecrackerConfig}";
        # Why the sandbox didn't start, where it can be seen on a machine
        # nobody can log in to.
        StandardOutput = "journal+console";
        StandardError = "journal+console";
      };
    };
  };
}
