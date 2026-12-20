# A Nitro Sandbox is a lightweight VM that the Nitro hypervisor runs next to
# its parent EC2 instance, not nested inside it. This makes the machine a
# parent: it runs a kernel with AWS's extension of the Nitro Enclaves driver,
# reserves the memory pool sandboxes run in, launches a sandbox at boot with
# Firecracker, can print what the sandbox sends over vsock to the console, and
# can give the sandbox a network through the parent.
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.services.nitro-sandbox;
  source = pkgs.callPackage ./source.nix { };

  # Part of the image, whose flags Firecracker requires to match its own.
  cpuOvercommit = true;

  tap = "nitro-sandbox";
  tapDevice = "${utils.escapeSystemdPath "/sys/subsystem/net/devices/${tap}"}.device";

  # The image the sandbox boots, built here rather than by Firecracker, which
  # doesn't tell the PCRs of an image it builds. `pcrs.json` has the ones that
  # `eif_build` computes. The image records its build time, which only PCR6
  # measures.
  image =
    pkgs.runCommand "nitro-sandbox-image"
      {
        nativeBuildInputs = [
          (pkgs.buildPackages.callPackage ./eif-build.nix { })
          pkgs.buildPackages.jq
        ];
      }
      ''
        mkdir $out
        eif_build \
          --kernel ${cfg.kernel} \
          --cmdline "$(cat ${cfg.cmdline})" \
          --ramdisk ${cfg.initrd} \
          --arch ${pkgs.stdenv.hostPlatform.parsed.cpu.name} \
          --pcie \
          --pcie-virtio \
          ${lib.optionalString cpuOvercommit "--cpu-overcommit"} \
          --build-time 1970-01-01T00:00:00+00:00 \
          --output $out/image.eif > eif_build.out
        sed -n '/^{/,$p' eif_build.out | jq . > $out/pcrs.json
      '';

  firecrackerConfig = pkgs.writeText "nitro-sandbox.json" (
    builtins.toJSON {
      # The image holds the initrd and the command line too.
      boot-source.kernel_image_path = "${image}/image.eif";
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
      network-interfaces = lib.optional cfg.network.enable {
        iface_id = "eth0";
        host_dev_name = tap;
      };
      # Makes it a sandbox rather than a KVM microVM. Confidential mode, the
      # default, keeps the sandbox's memory out of the parent's reach.
      enclave.cpu_overcommit = cpuOvercommit;
    }
  );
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
      type = lib.types.path;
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

    network = {
      enable = lib.mkEnableOption ''
        a network interface for the sandbox, whose traffic the parent routes
        to its own network with NAT. It hands the sandbox an address and DNS
        servers by DHCP. The parent sees and controls all of the sandbox's
        traffic, so the sandbox has to protect what it sends itself, for
        example with TLS
      '';

      address = lib.mkOption {
        type = lib.types.str;
        default = "192.168.254.1/30";
        description = ''
          The parent's address on the sandbox's link, with the prefix of the
          subnet from which the sandbox gets its own.
        '';
      };

      dns = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "169.254.169.253" ];
        description = "The DNS servers the sandbox is told to use: by default the VPC's resolver.";
      };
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

    systemd.network = lib.mkIf cfg.network.enable {
      enable = true;
      netdevs.${tap} = {
        netdevConfig = {
          Name = tap;
          Kind = "tap";
        };
        # As Firecracker opens it.
        tapConfig.VNetHeader = true;
      };
      networks.${tap} = {
        matchConfig.Name = tap;
        address = [ cfg.network.address ];
        networkConfig = {
          # Ready before the sandbox starts, and after it stops.
          ConfigureWithoutCarrier = true;
          DHCPServer = true;
          IPMasquerade = "ipv4";
        };
        dhcpServerConfig = {
          EmitDNS = true;
          DNS = cfg.network.dns;
        };
        # It has no carrier until the sandbox runs.
        linkConfig.RequiredForOnline = "no";
      };
    };

    # DHCP requests from the sandbox.
    networking.firewall.interfaces.${tap}.allowedUDPPorts = lib.mkIf cfg.network.enable [ 67 ];

    system.build.nitro-sandbox-image = image;

    systemd.services.nitro-sandbox = {
      description = "Nitro Sandbox";
      wantedBy = [ "multi-user.target" ];
      wants = lib.optional cfg.network.enable tapDevice;
      after = [ "sockets.target" ] ++ lib.optional cfg.network.enable tapDevice;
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
