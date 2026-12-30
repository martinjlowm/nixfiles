# The tasks of the mj-nix-builder ECS service in the mj AWS account as
# aarch64-linux build machines. While Nix cannot reach a task, it builds on the
# next machine.
#
# transport = "tailscale": Nix connects to each task's tailnet node. A
# LaunchDaemon lists the nodes that answer in machinesFile, which
# /etc/nix/machines includes. Nix reads both files again for each remote build,
# so a builder that the service adds takes builds of a running `nix build`.
#
# If a node does not answer, the ProxyCommand touches wakeFile and fails at
# once. A LaunchAgent sees the file and wakes the service with aws-sso, which
# keeps its token in the login keychain that nix-daemon, running as root,
# cannot read.
# A task exits after 5 minutes without an SSH session, and Nix's own build
# connections count as sessions.
#
# transport = "ssm": Nix connects to localhost:localPort, which `just
# nix-builder` in factbird-software-factory forwards through SSM. Nix starts
# neither the task nor the forward.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.mj-nix-builder;
  clientPublicKeyPath = "/etc/ssh/mj-nix-builder-client.pub";
  wakeFile = "/private/var/tmp/mj-nix-builder.wake";
  # Login users cannot write to /var/run, so none can add a build machine.
  machinesFile = "/var/run/mj-nix-builder.machines";

  machineLine = import ./machine-line.nix {inherit lib;};

  machine = hostName: {
    inherit hostName;
    protocol = "ssh-ng";
    sshUser = "root";
    sshKey = null;
    systems = ["aarch64-linux"];
    maxJobs = 8;
    # rosetta-builder has speed factor 1, so Nix tries this machine first.
    speedFactor = 16;
    # The task is a container without KVM, so kvm and nixos-test stay on rosetta-builder.
    supportedFeatures = ["benchmark" "big-parallel"];
    mandatoryFeatures = [];
    publicHostKey = cfg.hostPublicKey;
  };

  # The service runs at most 3 tasks. Every task asks for the name
  # mj-nix-builder, and the tailnet numbers the ones that find it taken.
  candidateMachines = pkgs.writeText "mj-nix-builder-candidates" (
    lib.concatMapStrings (hostName: machineLine (machine hostName) + "\n")
    ["mj-nix-builder" "mj-nix-builder-1" "mj-nix-builder-2"]
  );

  listMachines = pkgs.writeShellApplication {
    name = "mj-nix-builder-list-machines";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      reachable=()
      while read -r line; do
        host=''${line#*@}
        host=''${host%% *}
        if /usr/bin/nc -z -G 2 "$host.${cfg.tailnetDomain}" 22 </dev/null 2>/dev/null; then
          reachable+=("$line")
        fi
      done <${candidateMachines}
      # A build wakes the service only by connecting to a listed machine.
      if [ "''${#reachable[@]}" -eq 0 ]; then
        reachable=("$(head -n 1 ${candidateMachines})")
      fi
      printf '%s\n' "''${reachable[@]}" >${machinesFile}.next
      mv ${machinesFile}.next ${machinesFile}
    '';
  };

  proxy = pkgs.writeShellApplication {
    name = "mj-nix-builder-proxy";
    text = ''
      host=$1
      port=$2
      # macOS nc, because -G sets the connect timeout.
      if /usr/bin/nc -z -G 2 "$host" "$port" 2>/dev/null; then
        exec /usr/bin/nc "$host" "$port"
      fi
      touch ${wakeFile}
      echo "mj-nix-builder is not on the tailnet, so the wake agent starts it" >&2
      exit 1
    '';
  };

  startTask = pkgs.writeShellApplication {
    name = "mj-nix-builder-start";
    runtimeInputs = [pkgs.awscli2];
    text = ''
      export AWS_REGION=eu-west-1
      # The function sets the service to one task if it has none.
      if result=$(aws lambda invoke --function-name mj-nix-builder-wake \
        --query FunctionError --output text /dev/null) && [ "$result" = None ]; then
        echo "woke the builder service"
        exit 0
      fi
      # Transitional: the path from before the service. Remove after the deploy.
      echo "the wake function did not answer, so starting a task directly" >&2
      cluster=mj-nix-builder
      task_arn=$(aws ecs list-tasks --cluster "$cluster" --desired-status RUNNING \
        --query 'taskArns[0]' --output text)
      if [ "$task_arn" != None ]; then
        echo "builder task ''${task_arn##*/} already runs"
        exit 0
      fi
      capacity_provider=$(aws ecs describe-clusters --clusters "$cluster" \
        --query 'clusters[0].capacityProviders[0]' --output text)
      task_arn=$(aws ecs run-task --cluster "$cluster" --task-definition mj-nix-builder \
        --capacity-provider-strategy "capacityProvider=$capacity_provider,weight=1" \
        --query 'tasks[0].taskArn' --output text)
      echo "started builder task ''${task_arn##*/}"
    '';
  };

  wake = pkgs.writeShellApplication {
    name = "mj-nix-builder-wake";
    runtimeInputs = [pkgs.aws-sso-cli startTask];
    text = ''
      # Every failed build connection touches the wake file, so one wake per
      # cooldown keeps a burst of builds to one aws-sso session.
      cooldown_seconds=120
      stamp="$HOME/Library/Caches/mj-nix-builder-wake.stamp"
      now=$(date +%s)
      if [ -f "$stamp" ] && [ $((now - $(/usr/bin/stat -f %m "$stamp"))) -lt "$cooldown_seconds" ]; then
        exit 0
      fi
      touch "$stamp"
      echo "$(date -u +%FT%TZ) waking mj-nix-builder"
      aws-sso -S ${lib.escapeShellArg cfg.wake.ssoInstance} exec \
        --arn ${lib.escapeShellArg cfg.wake.roleArn} -- mj-nix-builder-start
    '';
  };

  sshHostOptions =
    if cfg.transport == "tailscale"
    then ''
      ProxyCommand ${proxy}/bin/mj-nix-builder-proxy %h.${cfg.tailnetDomain} %p
    ''
    else ''
      HostName localhost
      HostKeyAlias mj-nix-builder
      Port ${toString cfg.localPort}
      Compression yes
    '';
in {
  options.services.mj-nix-builder = {
    enable = lib.mkEnableOption "the mj-nix-builder ECS task as an aarch64-linux build machine";
    transport = lib.mkOption {
      type = lib.types.enum ["tailscale" "ssm"];
      default = "tailscale";
      description = "Path to the builder's port 22: its tailnet node, or an SSM port forward to localhost.";
    };
    tailnetDomain = lib.mkOption {
      type = lib.types.str;
      example = "tailb62bee.ts.net";
      description = "MagicDNS suffix of the tailnet the builder joins.";
    };
    wake = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = cfg.transport == "tailscale";
        defaultText = lib.literalExpression ''config.services.mj-nix-builder.transport == "tailscale"'';
        description = "Start the builder task when a build cannot reach its tailnet node.";
      };
      ssoInstance = lib.mkOption {
        type = lib.types.str;
        default = "Factbird";
        description = "aws-sso instance whose portal holds the role in roleArn.";
      };
      roleArn = lib.mkOption {
        type = lib.types.str;
        example = "arn:aws:iam::121899605571:role/mj-nix-builder-user";
        description = "Role the wake agent assumes, chained in aws-sso. mj-nix-builder-user may wake the builder and find its tasks, and nothing else.";
      };
    };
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

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      environment.etc."ssh/mj-nix-builder-client.pub".text = cfg.clientPublicKey + "\n";

      # A short timeout keeps an unreachable builder from stalling each build.
      # With IdentitiesOnly, the public key file picks the one key the agent
      # offers. Nix pins publicHostKey under the machine's hostName, and SSH looks
      # the key up by that name while HostName is unset. The SSM forward sets
      # HostName, so HostKeyAlias restores the name there. The forward carries
      # under 1 MiB/s, so compression shortens output copies.
      environment.etc."ssh/ssh_config.d/200-mj-nix-builder.conf".text = ''
        Host mj-nix-builder mj-nix-builder-*
          ${lib.concatStringsSep "\n  " (lib.splitString "\n" (lib.removeSuffix "\n" sshHostOptions))}
          ConnectTimeout 3
          IdentityAgent "${cfg.identityAgent}"
          IdentityFile ${clientPublicKeyPath}
          IdentitiesOnly yes
      '';
    }

    (lib.mkIf (cfg.transport == "ssm") {
      nix.buildMachines = [(machine "mj-nix-builder")];
    })

    (lib.mkIf (cfg.transport == "tailscale") {
      environment.etc."nix/machines".text = "@${machinesFile}\n";
      launchd.daemons.mj-nix-builder-list-machines.serviceConfig = {
        Label = "com.factbird.mj-nix-builder-list-machines";
        ProgramArguments = ["${listMachines}/bin/mj-nix-builder-list-machines"];
        RunAtLoad = true;
        StartInterval = 30;
        StandardErrorPath = "/var/log/mj-nix-builder-list-machines.log";
      };
    })

    (lib.mkIf cfg.wake.enable {
      launchd.user.agents.mj-nix-builder-wake.serviceConfig = {
        Label = "com.factbird.mj-nix-builder-wake";
        ProgramArguments = ["${wake}/bin/mj-nix-builder-wake"];
        WatchPaths = [wakeFile];
        StandardOutPath = "/tmp/mj-nix-builder-wake.log";
        StandardErrorPath = "/tmp/mj-nix-builder-wake.log";
      };
    })
  ]);
}
