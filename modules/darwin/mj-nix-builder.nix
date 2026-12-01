# The mj-nix-builder ECS task in the mj AWS account, reached through an SSM
# port forward to localhost. Nix does not start the task or the tunnel. While
# either is down, Nix fails to connect and builds on the next machine.
{
  config,
  lib,
  ...
}: let
  cfg = config.services.mj-nix-builder;
  clientPublicKeyPath = "/etc/ssh/mj-nix-builder-client.pub";
in {
  options.services.mj-nix-builder = {
    enable = lib.mkEnableOption "the mj-nix-builder ECS task as an aarch64-linux build machine";
    hostPublicKey = lib.mkOption {
      type = lib.types.str;
      description = ''
        Base64 of the builder's ed25519 host public key, the value of the
        /mj/nix-builder/host-public-key SSM parameter.
      '';
    };
    clientPublicKey = lib.mkOption {
      type = lib.types.str;
      description = ''
        Public key the builder authorizes, the value of the
        /mj/nix-builder/client-public-key SSM parameter. The SSH agent must
        hold its private half.
      '';
    };
    identityAgent = lib.mkOption {
      type = lib.types.str;
      description = "Socket of the SSH agent that holds the client private key.";
    };
    localPort = lib.mkOption {
      type = lib.types.port;
      default = 2222;
      description = "Local port of the SSM port forward to the builder's port 22.";
    };
  };

  config = lib.mkIf cfg.enable {
    nix.buildMachines = [
      {
        hostName = "mj-nix-builder";
        protocol = "ssh-ng";
        sshUser = "root";
        systems = ["aarch64-linux"];
        maxJobs = 16;
        # rosetta-builder has speed factor 1, so Nix tries this machine first.
        speedFactor = 16;
        # The task is a container without KVM, so kvm and nixos-test stay on rosetta-builder.
        supportedFeatures = ["benchmark" "big-parallel"];
        publicHostKey = cfg.hostPublicKey;
      }
    ];

    environment.etc."ssh/mj-nix-builder-client.pub".text = cfg.clientPublicKey + "\n";

    # A short timeout keeps a closed tunnel from stalling each build. With
    # IdentitiesOnly, the public key file picks the one key the agent offers.
    # Nix pins publicHostKey under the machine's hostName, so HostKeyAlias makes
    # SSH look the key up by that name and not as [localhost]:port. The SSM
    # tunnel carries under 1 MiB/s, so compression shortens output copies.
    environment.etc."ssh/ssh_config.d/200-mj-nix-builder.conf".text = ''
      Host mj-nix-builder
        HostName localhost
        HostKeyAlias mj-nix-builder
        Port ${toString cfg.localPort}
        Compression yes
        ConnectTimeout 3
        IdentityAgent "${cfg.identityAgent}"
        IdentityFile ${clientPublicKeyPath}
        IdentitiesOnly yes
    '';
  };
}
