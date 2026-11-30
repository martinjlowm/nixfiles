# The mj-nix-builder ECS task in the mj AWS account, reached through an SSM
# port forward to localhost. Nix does not start the task or the tunnel. While
# either is down, Nix fails to connect and builds on the next machine.
{
  config,
  lib,
  ...
}: let
  cfg = config.services.mj-nix-builder;
in {
  options.services.mj-nix-builder = {
    hostPublicKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Base64 of the builder's ed25519 host public key, the value of the
        /mj/nix-builder/host-public-key SSM parameter. The builder joins
        nix.buildMachines only when this is set.
      '';
    };
    clientKeyPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/root/.ssh/nix-builder-client";
      description = "Private key that root's nix-daemon presents to the builder.";
    };
    localPort = lib.mkOption {
      type = lib.types.port;
      default = 2222;
      description = "Local port of the SSM port forward to the builder's port 22.";
    };
  };

  config = lib.mkIf (cfg.hostPublicKey != null) {
    nix.buildMachines = [
      {
        hostName = "mj-nix-builder";
        protocol = "ssh-ng";
        sshUser = "root";
        sshKey = cfg.clientKeyPath;
        systems = ["aarch64-linux"];
        maxJobs = 16;
        # rosetta-builder has speed factor 1, so Nix tries this machine first.
        speedFactor = 16;
        # The task is a container without KVM, so kvm and nixos-test stay on rosetta-builder.
        supportedFeatures = ["benchmark" "big-parallel"];
        publicHostKey = cfg.hostPublicKey;
      }
    ];

    # A short timeout keeps a closed tunnel from stalling each build.
    environment.etc."ssh/ssh_config.d/200-mj-nix-builder.conf".text = ''
      Host mj-nix-builder
        HostName localhost
        Port ${toString cfg.localPort}
        ConnectTimeout 3
    '';
  };
}
