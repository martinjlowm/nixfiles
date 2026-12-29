# Common Darwin packages
{
  config,
  pkgs,
  nextPkgs,
  nextPkgsDevenv,
  nextPkgsClaude,
  ...
}: let
  pnpWrap = {
    name,
    bin,
  }:
    pkgs.writers.writeBashBin name ''
      export NODE_OPTIONS="";
      ${pkgs.yarn}/bin/yarn node ${bin} "$@"
    '';

  typescript-language-server = pnpWrap {
    name = "typescript-language-server";
    bin = "${pkgs.typescript-language-server}/lib/node_modules/typescript-language-server/lib/cli.mjs";
  };

  vscode-css-language-server = pnpWrap {
    name = "vscode-css-language-server";
    bin = "${pkgs.vscode-langservers-extracted}/lib/node_modules/vscode-langservers-extracted/bin/vscode-css-language-server";
  };

  vscode-eslint-language-server = pnpWrap {
    name = "vscode-eslint-language-server";
    bin = "${pkgs.vscode-langservers-extracted}/lib/node_modules/vscode-langservers-extracted/bin/vscode-eslint-language-server";
  };

  vscode-html-language-server = pnpWrap {
    name = "vscode-html-language-server";
    bin = "${pkgs.vscode-langservers-extracted}/lib/node_modules/vscode-langservers-extracted/bin/vscode-html-language-server";
  };

  vscode-json-language-server = pnpWrap {
    name = "vscode-json-language-server";
    bin = "${pkgs.vscode-langservers-extracted}/lib/node_modules/vscode-langservers-extracted/bin/vscode-json-language-server";
  };
  agent-browser = let
    unwrapped = pkgs.rustToolchain.rustPlatform.buildRustPackage rec {
      pname = "agent-browser";
      version = "0.25.3";

      src = pkgs.fetchFromGitHub {
        owner = "vercel-labs";
        repo = "agent-browser";
        tag = "v${version}";
        hash = "sha256-9wunuGSsxKqy9h3MMahW3hzZ+5iJrz/SotPRRGDu+kg=";
      };

      buildAndTestSubdir = "cli";
      cargoRoot = "cli";
      cargoHash = "sha256-vCxv2vKSWj5kIWhzWlbWNfEHrxnSg1i0nUBq6hWoQlM=";

      doCheck = false;

      nativeBuildInputs =
        [
          pkgs.pkg-config
        ]
        ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
          pkgs.apple-sdk_15
        ];
    };
  in
    pkgs.writeShellScriptBin "agent-browser" ''
      exec ${unwrapped}/bin/agent-browser --args "--no-sandbox,--ignore-certificate-errors" "$@"
    '';
  safehouse = let
    unwrapped = pkgs.stdenvNoCC.mkDerivation rec {
      pname = "agent-safehouse";
      version = "a7377924efadf5e3b9eac6924dcf979f1dec0f8e";

      src = pkgs.fetchurl {
        url = "https://raw.githubusercontent.com/eugene1g/agent-safehouse/${version}/dist/safehouse.sh";
        hash = "sha256-SRLuZQUqqLb8ZMbaWfHqusxs20HedwIccM3gWQIUC0I=";
      };

      dontUnpack = true;

      installPhase = ''
        install -Dm755 $src $out/bin/safehouse
      '';
    };
  in
    pkgs.writeShellScriptBin "safehouse" ''
      exec ${unwrapped}/bin/safehouse --add-dirs-ro=/nix --add-dirs-ro=/private/etc "$@"
    '';

  zeroshot = pkgs.buildNpmPackage rec {
    pname = "zeroshot";
    version = "5.4.0";

    src = pkgs.fetchFromGitHub {
      owner = "covibes";
      repo = "zeroshot";
      tag = "v${version}";
      hash = "sha256-Q4k2s3lqdaKbSI7FdhztQl9ARFIk2aAK95QPp6RcjD0=";
    };

    postPatch = ''
      cp ${../../lockfiles/zeroshot.json} package-lock.json
    '';

    npmDepsHash = "sha256-8z6vRWSZTftxTcWoG5AnyCqBnCdc7ond4TiSJxq4zVE=";

    dontNpmBuild = true;
    PUPPETEER_SKIP_DOWNLOAD = "true";
  };
in {
  environment.systemPackages = with pkgs;
    [
      # Shell & CLI tools
      starship
      gh
      opnix
      ripgrep
      nix-tree
      nix-index
      delta
      alejandra

      magic-wormhole
      tuios

      # Development - Node.js
      nodejs_24
      bun
      yarn
      typescript-language-server
      vscode-css-language-server
      vscode-eslint-language-server
      vscode-html-language-server
      vscode-json-language-server

      agent-browser
      safehouse
      zeroshot

      # Development - Rust
      (rust-analyzer.override {inherit (rustToolchain) rustPlatform;})
      rustToolchain.cargo
      biome

      # Development - Java
      jdk

      # Development - Other
      ast-grep
      git-lfs
      nextPkgsDevenv.devenv

      # Reverse engineering. REA needs Ghidra 12.2 or a later 12.x.
      nextPkgsClaude.ghidra

      # Image processing
      imagemagick

      # Media
      yt-dlp
      (ffmpeg.override {withWebp = true;})
      audacity

      # macOS specific
      karabiner-elements
      maccy

      # Cloud & Infrastructure
      heroku
      opentelemetry-collector
      influxdb2-cli
      ssm-session-manager-plugin
      attic-client
      podman
      podman-compose
      inkscape

      # Apps. The browsers and WhatsApp come from Homebrew, see homebrew.nix.
      discord

      # LaTeX
      (texlive.combine {
        inherit (texlive) scheme-medium inter titlesec svg transparent;
      })
      texlab

      # localproxy

      zstd
    ]
    ++ (let
      scripts = pkgs.callPackage ../../scripts {
        inherit nextPkgsClaude;
        signozPort = config.services.signoz.port;
      };
    in [
      scripts.worktree
      scripts.rmtree
      # `sudo rebuild`: darwin-rebuild needs root, and root's PATH reaches
      # /run/current-system/sw/bin rather than the home-manager profile.
      scripts.rebuild
      scripts.loop
      scripts.fix
      scripts.prq
      scripts.pr-pr
      scripts.pr-attn
      scripts.pr-ready
      scripts.zendesk-ticket
      scripts.gh-as-owner
      scripts.agent-pr-digest
      scripts.agent-mono-items
      scripts.roadmap-sync
      scripts.claude-pm
      scripts.claude-ops
      scripts.claude-dbg
      scripts.claude-rea
      scripts.git-most-changed
      scripts.git-contributor-rankings
      scripts.git-recent-contributors
      scripts.git-bug-hotspots
      scripts.git-commit-velocity
      scripts.git-firefighting
      scripts.playwright-at
    ]);
}
