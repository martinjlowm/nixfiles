{
  pkgs,
  signozPort ? 8080,
  # The asd-ste100-skill flake input's source tree, for claude-ste-check's
  # ste-lint.py. Only claude-code.nix passes this; it is unused, so unforced,
  # wherever else this file is called.
  asd-ste100-skill ? null,
  # The wrapped claude-code package, for claude-system-prompt, which captures
  # the prompt of the binary inside it. Only claude-code.nix passes this.
  claude-code ? null,
  # The package set of the nextNixpkgsClaude flake input, for claude-rea and
  # signoz-mcp-server. Only modules/darwin/packages.nix passes this.
  nextPkgsClaude ? null,
  ...
}: let
  wezterm = pkgs.wezterm;

  chrome-devtools-mcp = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "chrome-devtools-mcp";
    version = "0.21.0";
    src = pkgs.fetchurl {
      url = "https://registry.npmjs.org/chrome-devtools-mcp/-/chrome-devtools-mcp-${version}.tgz";
      hash = "sha512-d+iqrRmcwpRFV3Q4DRCF2LCoq+WCRU3GhISKQ9v8g+1C2Uh8upj3urkjxNO4QIjhBMIYei/VQ1OQLFceby80Og==";
    };
    nativeBuildInputs = [pkgs.makeWrapper];
    unpackPhase = ''
      mkdir -p $out/lib/chrome-devtools-mcp
      tar xzf $src --strip-components=1 -C $out/lib/chrome-devtools-mcp
    '';
    installPhase = ''
      mkdir -p $out/bin
      makeWrapper ${pkgs.nodejs}/bin/node $out/bin/chrome-devtools-mcp \
        --add-flags "$out/lib/chrome-devtools-mcp/build/src/bin/chrome-devtools-mcp.js"
    '';
  };

  # The npm tarball bundles its dependencies. Upstream's flake builds for Linux
  # only. REA 7 refuses a Node.js 24 older than 24.22.1.
  rea = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "rea-agents";
    version = "7.2.0";
    src = pkgs.fetchurl {
      url = "https://registry.npmjs.org/rea-agents/-/rea-agents-${version}.tgz";
      hash = "sha512-cI5q3PhNHIhvpKtY3tqkIDcdfo79S2gcM3xtzzkkz1YYqEyfk7uvu20niLCqvMqyS4Eel03cEfxzg3xj8Ku4pg==";
    };
    nativeBuildInputs = [pkgs.makeWrapper];
    unpackPhase = ''
      mkdir -p $out/lib/rea-agents
      tar xzf $src --strip-components=1 -C $out/lib/rea-agents
    '';
    # /bin/ps is setuid, and the sandbox refuses to execute a setuid binary.
    patchPhase = ''
      grep -rlF '"/bin/ps"' $out/lib/rea-agents/dist | while read -r file; do
        substituteInPlace "$file" --replace-fail '"/bin/ps"' '"${pkgs.unixtools.ps}/bin/ps"'
      done
    '';
    dontFixup = true;
    # A project shell can preload its own modules through NODE_OPTIONS, and
    # select an SDK that the Command Line Tools' swiftc rejects.
    installPhase = ''
      makeWrapper ${nextPkgsClaude.nodejs_24}/bin/node $out/bin/rea \
        --unset NODE_OPTIONS \
        --unset SDKROOT \
        --unset DEVELOPER_DIR \
        --add-flags "$out/lib/rea-agents/scripts/rea.mjs"
    '';
  };

  claude-follow = pkgs.writeShellApplication {
    name = "claude-follow";
    runtimeInputs = [pkgs.jq];
    checkPhase = "";
    text = builtins.readFile ./claude-follow.sh;
  };

  claude-sleep = pkgs.writeShellApplication {
    name = "claude-sleep";
    runtimeInputs = [pkgs.coreutils];
    checkPhase = "";
    text = builtins.readFile ./claude-sleep.sh;
  };

  mux-spawn = pkgs.writeShellApplication {
    name = "mux-spawn";
    runtimeInputs = [wezterm pkgs.tmux pkgs.coreutils];
    checkPhase = "";
    text = builtins.readFile ./mux-spawn.sh;
  };

  # Loop prompts are read from the store, not from ~/.claude, so the prompt a
  # loop runs is the one built with its script.
  loopPrompts = ../config/claude/loops;

  mkWeztermScript = name:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [wezterm mux-spawn claude-follow claude-sleep];
      checkPhase = "";
      text = ''
        export LOOP_PROMPT="${loopPrompts}/${name}.md"
        export LOOP_CI_TRIAGE_PROMPT="${loopPrompts}/ci-triage.md"
        export LOOP_SLEEP_PROMPT="${loopPrompts}/loop-sleep.md"
        export LOOP_DISCLOSURE_PROMPT="${loopPrompts}/loop-disclosure.md"
        ${builtins.readFile ./${name}.sh}
      '';
    };

  mkClaudeFlavor = {
    name,
    purpose,
    mcpServers,
    runtimeInputs ? [],
    preExec ? "",
  }: let
    mcpConfig = pkgs.writeText "${name}-mcp.json" (builtins.toJSON {
      # codegraph is enabled in every flavor; explicitly defined servers
      # win on a name clash.
      mcpServers = pkgs.codegraph-mcp-servers // mcpServers;
    });
  in
    pkgs.writeShellApplication {
      inherit name runtimeInputs;
      checkPhase = "";
      text = ''
        ${preExec}
        # Skip --session-id when resuming or continuing an existing session
        SESSION_ARGS=()
        if [[ " $* " != *" --resume "* ]] && [[ " $* " != *" --continue "* ]]; then
          SESSION_ID=$(uuidgen)
          SESSION_ARGS+=(--session-id "$SESSION_ID")
          echo "Session: $SESSION_ID"
        fi
        echo "🎯 ${name}: ${purpose}"
        # --mcp-config last: it is variadic and would swallow a positional
        # prompt in "$@" as config file paths if it came first.
        exec claude "''${SESSION_ARGS[@]}" "$@" --mcp-config ${mcpConfig}
      '';
    };

  # Its go.mod requires Go 1.26.12, which is newer than the one in `pkgs`.
  signoz-mcp-server = (pkgs.buildGoModule.override {go = nextPkgsClaude.go_1_26;}) rec {
    pname = "signoz-mcp-server";
    version = "1.3.0";

    src = pkgs.fetchFromGitHub {
      owner = "SigNoz";
      repo = "signoz-mcp-server";
      tag = "v${version}";
      hash = "sha256-das0e27nm94M+ZctANgdvOHTo/bsbpnglZbdMc9tfAk=";
    };

    vendorHash = "sha256-OxfaStD5Wy9Q1BUvsJ7tiZrqt9kPaCV6YRpTZyRWPj4=";

    subPackages = ["cmd/server"];

    postInstall = ''
      mv $out/bin/server $out/bin/signoz-mcp-server
    '';
  };
  # Fetches the codegraph index the mj fleet publishes per master merge, rather
  # than indexing locally. Defined here in the `let` so worktree can put it on
  # its own PATH.
  codegraph-pull = pkgs.writeShellApplication {
    name = "codegraph-pull";
    runtimeInputs = [
      pkgs.awscli2
      pkgs.codegraph
      pkgs.coreutils
      pkgs.git
      pkgs.jq
      pkgs.zstd
    ];
    checkPhase = "";
    text = builtins.readFile ./codegraph-pull.sh;
  };
  # The PR-review subagents (config/claude/agents) read review endpoints through
  # `gh-as-owner`, which in the mj-agents fleet swaps the bot's token for the
  # owner's. Here it is the same gh-agent the Claude wrapper puts on PATH, which
  # already acts as the owner. Defined in the `let` so agent-pr-digest can put
  # it on its own PATH.
  gh-as-owner = pkgs.writeShellApplication {
    name = "gh-as-owner";
    runtimeInputs = [pkgs.gh-agent];
    text = ''exec gh "$@"'';
  };
in {
  inherit claude-follow codegraph-pull gh-as-owner;
  worktree = pkgs.writeShellApplication {
    name = "worktree";
    runtimeInputs = [
      # A fresh nest worktree pulls the published codegraph index instead of
      # indexing locally; codegraph itself stays for the local fallback path.
      codegraph-pull
      pkgs.codegraph
      pkgs.coreutils
      pkgs.direnv
      pkgs.git
      pkgs.gnugrep
    ];
    checkPhase = "";
    text = builtins.readFile ./worktree.sh;
  };
  rebuild = pkgs.writeShellApplication {
    name = "rebuild";
    runtimeInputs = [pkgs.coreutils];
    checkPhase = "";
    text = builtins.readFile ./rebuild.sh;
  };
  rmtree = pkgs.writeShellApplication {
    name = "rmtree";
    runtimeInputs = [
      pkgs.git
      pkgs.jq
    ];
    checkPhase = "";
    text = builtins.readFile ./rmtree.sh;
  };
  claude-block-new-python = pkgs.writeShellApplication {
    name = "claude-block-new-python";
    runtimeInputs = [pkgs.jq pkgs.gnugrep];
    checkPhase = "";
    text = builtins.readFile ./claude-block-new-python.sh;
  };
  claude-system-prompt = pkgs.writeShellApplication {
    name = "claude-system-prompt";
    runtimeInputs = [pkgs.nodejs_24] ++ pkgs.lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.util-linux;
    text = ''
      exec node --no-warnings ${./claude-system-prompt}/claude-system-prompt.ts "''${1:-${claude-code.unwrapped}/bin/claude}"
    '';
  };
  claude-ste-check = pkgs.writeShellApplication {
    name = "claude-ste-check";
    runtimeInputs = [pkgs.jq pkgs.gnugrep pkgs.gawk pkgs.python3];
    checkPhase = "";
    text = ''
      export STE_LINT_SCRIPT=${asd-ste100-skill}/scripts/ste-lint.py
      ${builtins.readFile ./claude-ste-check.sh}
    '';
  };
  loop = mkWeztermScript "loop";
  fix = mkWeztermScript "fix";
  roadmap-sync = pkgs.writeShellApplication {
    name = "roadmap-sync";
    runtimeInputs = [wezterm pkgs.gh];
    checkPhase = "";
    text = ''
      export ROADMAP_SYNC_PROMPT="${loopPrompts}/roadmap-sync.md"
      ${builtins.readFile ./roadmap-sync.sh}
    '';
  };
  prq = pkgs.writeShellApplication {
    name = "prq";
    runtimeInputs = [
      pkgs.nodejs_24
      pkgs.gh
      pkgs.git
      pkgs.fzf
      pkgs.gnutar
    ];
    text = ''
      export PRQ_COMMENT_SCORE=${../config/claude/skills/comment-audit}/scripts/comment-score.ts
      export PRQ_SCOPE_SCORE=${../config/claude/skills/scope-audit}/scripts/scope-score.ts
      exec node ${./prq}/prq.ts "$@"
    '';
  };
  pr-attn = pkgs.writeShellApplication {
    name = "pr-attn";
    runtimeInputs = [
      pkgs.gh
      pkgs.jq
      pkgs.fzf
      pkgs.gnugrep
    ];
    checkPhase = "";
    text = builtins.readFile ./pr-attn.sh;
  };
  pr-pr = pkgs.writeShellApplication {
    name = "pr-pr";
    runtimeInputs = [
      pkgs.git
      pkgs.gh
      pkgs.jq
      pkgs.fzf
    ];
    checkPhase = "";
    text = builtins.readFile ./pr-pr.sh;
  };
  pr-ready = pkgs.writeShellApplication {
    name = "pr-ready";
    runtimeInputs = [
      pkgs.gh
      pkgs.jq
      pkgs.fzf
      pkgs.gnugrep
    ];
    checkPhase = "";
    text = builtins.readFile ./pr-ready.sh;
  };
  # What pr-review-orchestrator runs before it fans out. mj-agents packages the
  # same script with its own gh identities.
  agent-pr-digest = pkgs.writeShellApplication {
    name = "agent-pr-digest";
    runtimeInputs = [pkgs.gh-agent gh-as-owner pkgs.jq pkgs.coreutils];
    text = builtins.readFile ./pr-digest.sh;
  };
  # What review-rust-mono-items runs. mj-agents packages the same files with
  # its own nix. Nix itself comes from PATH, so builds go through the daemon.
  agent-mono-items = pkgs.writeShellApplication {
    name = "agent-mono-items";
    runtimeInputs = [pkgs.git pkgs.jq pkgs.gawk pkgs.coreutils pkgs.nodejs_24];
    text = ''
      export MONO_ITEMS_NIX=${./mono-items/mono-items.nix}
      export MONO_ITEMS_DIFF=${./mono-items}/cli.ts
      ${builtins.readFile ./mono-items/mono-items.sh}
    '';
  };
  zendesk-ticket = pkgs.writeShellApplication {
    name = "zendesk-ticket";
    runtimeInputs = [
      pkgs.curl
      pkgs.jq
    ];
    checkPhase = "";
    text = builtins.readFile ./zendesk-ticket.sh;
  };
  claude-pm = mkClaudeFlavor {
    name = "claude-pm";
    purpose = "Project Management — Notion, Figma and Drata integrations for planning, design and compliance workflows";
    mcpServers = {
      notion = {
        type = "http";
        url = "https://mcp.notion.com/mcp";
      };
      figma = {
        type = "http";
        url = "https://mcp.figma.com/mcp";
      };
      drata = {
        type = "http";
        url = "https://mcp-euc1.drata.com/mcp/";
      };
    };
  };
  claude-ops = mkClaudeFlavor {
    name = "claude-ops";
    purpose = "Operations — Sentry and Datadog integrations for monitoring and incident response";
    mcpServers = {
      sentry = {
        type = "http";
        url = "https://mcp.sentry.dev/sse";
      };
      datadog-mcp = {
        type = "http";
        url = "https://mcp.datadoghq.eu/api/unstable/mcp-server/mcp";
      };
    };
  };
  claude-rea = mkClaudeFlavor {
    name = "claude-rea";
    purpose = "Reverse engineering — REA with Ghidra and Hopper for binaries, apps and recordings";
    # REA compiles a Swift helper before it starts an engine. The sandbox hides
    # swiftc, the helper cache and Hopper, and rejects a grant for a missing path.
    preExec = ''
      mkdir -p "$HOME/Library/Caches/rea"
      REA_RO_DIRS=/Library/Developer/CommandLineTools
      if [[ -d "/Applications/Hopper Disassembler.app" ]]; then
        REA_RO_DIRS+=":/Applications/Hopper Disassembler.app"
      fi
      set -- "$@" --add-dirs-ro="$REA_RO_DIRS" --add-dirs="$HOME/Library/Caches/rea"
    '';
    mcpServers = {
      rea = {
        command = "${rea}/bin/rea";
        args = ["mcp"];
        env = {
          GHIDRA_INSTALL_DIR = "${nextPkgsClaude.ghidra}/lib/ghidra";
          JAVA_HOME = nextPkgsClaude.openjdk25.home;
        };
      };
    };
  };
  claude-dbg = mkClaudeFlavor {
    name = "claude-dbg";
    purpose = "Debugging — SignOZ observability integration for traces, logs, and metrics analysis";
    runtimeInputs = [pkgs.jq pkgs._1password-cli pkgs.nodejs];
    preExec = ''
      OP_ACCOUNT=$(op account list --format=json | jq -r '.[] | select(.email == "martinjlowm@gmail.com") | .user_uuid')
      if [[ -z "$OP_ACCOUNT" ]]; then
        echo "ERROR: Could not find 1Password account for martinjlowm@gmail.com" >&2
        exit 1
      fi

      export SIGNOZ_API_KEY
      SIGNOZ_API_KEY=$(op item get "SigNoz API Token" --account "$OP_ACCOUNT" --fields credential --reveal) || {
        echo "ERROR: Failed to retrieve SigNoz API token from 1Password" >&2
        exit 1
      }
    '';
    mcpServers = {
      signoz = {
        command = "${signoz-mcp-server}/bin/signoz-mcp-server";
        args = [];
        env = {
          SIGNOZ_URL = "http://localhost:${toString signozPort}";
          SIGNOZ_API_KEY = "\${SIGNOZ_API_KEY}";
          LOG_LEVEL = "info";
        };
      };
      chrome-devtools = {
        command = "${chrome-devtools-mcp}/bin/chrome-devtools-mcp";
        args = [
          "--browser-url=http://127.0.0.1:9222"
        ];
      };
    };
  };
  tech-spec = let
    mcpConfig = pkgs.writeText "tech-spec-mcp.json" (builtins.toJSON {
      mcpServers =
        pkgs.codegraph-mcp-servers
        // {
          notion = {
            type = "http";
            url = "https://mcp.notion.com/mcp";
          };
        };
    });
    templatePath = ../config/claude/templates/tech-spec.md;
  in
    pkgs.writeShellApplication {
      name = "tech-spec";
      runtimeInputs = [pkgs.coreutils pkgs.git pkgs.gawk pkgs.gnugrep pkgs.gnused];
      checkPhase = "";
      text = ''
        export TECH_SPEC_PROMPT="${loopPrompts}/tech-spec.md"
        export TECH_SPEC_TEMPLATE="${templatePath}"
        export TECH_SPEC_MCP_CONFIG="${mcpConfig}"
        ${builtins.readFile ./tech-spec.sh}
      '';
    };
  git-most-changed = pkgs.writeShellApplication {
    name = "git-most-changed";
    runtimeInputs = [pkgs.git pkgs.coreutils];
    checkPhase = "";
    text = builtins.readFile ./git-most-changed.sh;
  };
  git-contributor-rankings = pkgs.writeShellApplication {
    name = "git-contributor-rankings";
    runtimeInputs = [pkgs.git];
    checkPhase = "";
    text = builtins.readFile ./git-contributor-rankings.sh;
  };
  git-recent-contributors = pkgs.writeShellApplication {
    name = "git-recent-contributors";
    runtimeInputs = [pkgs.git];
    checkPhase = "";
    text = builtins.readFile ./git-recent-contributors.sh;
  };
  git-bug-hotspots = pkgs.writeShellApplication {
    name = "git-bug-hotspots";
    runtimeInputs = [pkgs.git pkgs.coreutils];
    checkPhase = "";
    text = builtins.readFile ./git-bug-hotspots.sh;
  };
  git-commit-velocity = pkgs.writeShellApplication {
    name = "git-commit-velocity";
    runtimeInputs = [pkgs.git pkgs.coreutils];
    checkPhase = "";
    text = builtins.readFile ./git-commit-velocity.sh;
  };
  git-firefighting = pkgs.writeShellApplication {
    name = "git-firefighting";
    runtimeInputs = [pkgs.git pkgs.gnugrep];
    checkPhase = "";
    text = builtins.readFile ./git-firefighting.sh;
  };
  playwright-at = pkgs.writeShellApplication {
    name = "playwright-at";
    runtimeInputs = [pkgs.curl pkgs.jq pkgs.nodejs];
    checkPhase = "";
    text = builtins.readFile ./playwright-at.sh;
  };
}
