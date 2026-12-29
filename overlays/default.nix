# Overlays for customizing packages
{
  # Main overlay for package customizations
  default = final: prev: {
    # The Rust release for the shell and for the packages this repo builds.
    # It stays apart from nixpkgs' own `rust`, because an override of that
    # rebuilds every Rust package in the closure from source.
    rustToolchain = prev.rustPackages_1_100;
    vorbis-tools = prev.vorbis-tools.overrideAttrs (old: {
      postPatch = null;
    });
    # nixpkgs 26.05 carries aws-sso-cli 2.1.0, which asks AWS SSO for more
    # ListAccounts results per page than the API's 1-100 range allows. Every
    # page comes back 400 InvalidRequestException, so `aws-sso login` fills no
    # role cache and every later command dies on `FATAL Must run aws-sso
    # login`. Upstream capped the page size at 100 in 2.2.0
    # (synfinatic/aws-sso-cli#1342). The test setup below is the nixpkgs master
    # expression for 2.3.2, whose suite wants a writable HOME and skips a wider
    # set of console-URL cases than 2.1.0 did. Drop the override once the
    # nixpkgs pin reaches 2.2.0 or newer.
    aws-sso-cli = prev.aws-sso-cli.overrideAttrs (finalAttrs: {
      version = "2.3.2";
      src = final.fetchFromGitHub {
        owner = "synfinatic";
        repo = "aws-sso-cli";
        rev = "v${finalAttrs.version}";
        hash = "sha256-u9fgfLhsdpEQ9T1T8jbGWl87vu61bWX9SzELktihBg8=";
      };
      vendorHash = "sha256-lpp3Fji/EChMukRpypN98h9c5iN5z2S9RyrghFpxLbk=";

      nativeCheckInputs = [
        final.getent
        final.writableTmpDirAsHomeHook
      ];

      preCheck = ''
        mkdir -p "$HOME/.config/aws-sso"
      '';

      checkFlags = let
        skippedTests =
          [
            "TestAWSFederatedUrl"
            "TestAWSConsoleUrlChina"
            "TestAWSConsoleUrlEU"
            "TestAWSConsoleUrlUSEast"
            "TestAWSConsoleUrlUSGov"
            "TestGetScriptsAutoDetect"
          ]
          ++ final.lib.optionals final.stdenv.hostPlatform.isDarwin ["TestDetectShellBash"];
      in ["-skip=^${builtins.concatStringsSep "$|^" skippedTests}$"];

      __darwinAllowLocalNetworking = true;
    });
    localproxy = prev.localproxy.overrideAttrs (old: {
      version = "3.2.0";
      src = final.fetchFromGitHub {
        owner = "aws-samples";
        repo = "aws-iot-securetunneling-localproxy";
        rev = "v3.2.0";
        hash = "sha256-bIJLGJhSzBVqJaTWJj4Pmw/shA4Y0CzX4HhHtQZjfj0=";
      };
      postPatch =
        (old.postPatch or "")
        + ''
          substituteInPlace CMakeLists.txt --replace-fail \
                    "REQUIRED COMPONENTS system log log_setup thread program_options date_time filesystem chrono" \
                    "REQUIRED COMPONENTS log log_setup thread program_options date_time filesystem chrono"
        '';
    });
    # Semantic code intelligence MCP server for Claude Code. Built from
    # source instead of the upstream `npx @colbymchenry/codegraph` installer;
    # the MCP entry it would write is wired via codegraph-mcp-servers below,
    # and the permissions live in modules/home/claude-code.nix. Pure JS/wasm
    # deps — no native addons.
    codegraph = final.buildNpmPackage rec {
      pname = "codegraph";
      version = "1.6.2";
      src = final.fetchFromGitHub {
        owner = "colbymchenry";
        repo = "codegraph";
        rev = "v${version}";
        hash = "sha256-G/rBBP1dk1JB17Y4+xubUlPd3iDU2oKLuoiaxZh6Lnw=";
      };
      npmDepsHash = "sha256-J8viY38M/loCoJmpxEOIApN6cpf6sU2aa80knVNRSvI=";
      # Upstream bundles Node 24; Node 25 is hard-blocked (V8 wasm JIT bug).
      nodejs = final.nodejs_24;
      # The `ui` workspace pins vite 7 in its own node_modules, but npm in the
      # build sandbox does not put that bin directory on PATH. Without it,
      # `vite build` resolves the root vite 5 and fails on the svelte plugin.
      preBuild = ''
        export PATH="$PWD/ui/node_modules/.bin:$PATH"
      '';
      # The package ships the built viewer in dist/viewer, not the ui/ source
      # that this workspace link points at.
      postInstall = ''
        rm $out/lib/node_modules/@colbymchenry/codegraph/node_modules/@colbymchenry/codegraph-ui
      '';
      meta = {
        description = "Semantic code intelligence for coding agents";
        homepage = "https://github.com/colbymchenry/codegraph";
        license = final.lib.licenses.mit;
        mainProgram = "codegraph";
      };
    };
    # Token-optimizing CLI proxy for coding agents (rewrites Bash commands
    # like `git status` -> `rtk git status` via a Claude Code PreToolUse
    # hook). Built from source instead of the upstream `rtk init -g`
    # installer; the hook entry and CLAUDE.md awareness block it would write
    # are declared in modules/home/claude-code.nix.
    rtk = final.rustToolchain.rustPlatform.buildRustPackage rec {
      pname = "rtk";
      version = "0.42.3";
      src = final.fetchFromGitHub {
        owner = "rtk-ai";
        repo = "rtk";
        rev = "v${version}";
        hash = "sha256-UWiu6y3Ci5F5OYQZIB0QuFmgv+tRUTouD9RZfX+PcsA=";
      };
      # Vendored via importCargoLock instead of cargoHash: fetchCargoVendor's
      # python-requests UA is blocked by the crates.io API WAF (403), so the
      # index is remapped to the static CDN, which serves the same download
      # paths. That remap makes importCargoLock emit a second source section
      # for the crates.io index, which cargo rejects as a duplicate of its
      # builtin `crates-io` source — scrub it from the generated config.
      cargoDeps = let
        vendor = final.rustToolchain.rustPlatform.importCargoLock {
          lockFile = ../lockfiles/rtk-Cargo.lock;
          extraRegistries = {
            "https://github.com/rust-lang/crates.io-index" = "https://static.crates.io/crates";
          };
        };
      in
        # Must be named cargo-vendor-dir: the generated config references the
        # vendor directory by that literal (hash-stripped) name.
        final.runCommand "cargo-vendor-dir" {} ''
          cp -r ${vendor} $out
          chmod -R u+w $out/.cargo
          ${final.gnused}/bin/sed -i \
            '/^\[source\."https:\/\/github\.com\/rust-lang\/crates\.io-index"\]$/,+2d' \
            $out/.cargo/config.toml
        '';
      # Unit tests probe the environment (git on PATH, network-ish curl
      # fixtures) and fail in the build sandbox.
      doCheck = false;
      meta = {
        description = "CLI proxy that compresses command output to cut LLM token consumption";
        homepage = "https://github.com/rtk-ai/rtk";
        license = final.lib.licenses.asl20;
        mainProgram = "rtk";
      };
    };
    # gh extension for uploading attachments to GitHub; the github-session
    # backend of the image-upload Claude skill.
    gh-image = final.buildGoModule rec {
      pname = "gh-image";
      version = "1.2.0";
      src = final.fetchFromGitHub {
        owner = "drogers0";
        repo = "gh-image";
        rev = "v${version}";
        hash = "sha256-It7DivJXX0PrCRTuZr/tFq89OjheMUiyYCMs69y2qsI=";
      };
      vendorHash = "sha256-TzVyLcfpa3eN9bHQJnuPuGeiOgxYbBurFdKq0EfpJL4=";
      ldflags = ["-s" "-w" "-X main.version=v${version}"];
      meta = {
        description = "gh CLI extension that uploads attachments to GitHub from the command line";
        homepage = "https://github.com/drogers0/gh-image";
        license = final.lib.licenses.mit;
        mainProgram = "gh-image";
      };
    };
    # gh extension for stacked pull requests, the CLI the gh-stack Claude skill
    # drives. Pinned to the tag the skill's frontmatter records (github-ref:
    # refs/tags/v0.1.0), the same tag FactbirdHQ/factbird-factory fetches the
    # fleet's copy of the skill from.
    gh-stack = final.buildGoModule rec {
      pname = "gh-stack";
      version = "0.1.0";
      src = final.fetchFromGitHub {
        owner = "github";
        repo = "gh-stack";
        rev = "v${version}";
        hash = "sha256-48JkOeqbvHlCZ2u3LnwJymw55xMQWLTPJLDbV44clGI=";
      };
      vendorHash = "sha256-0Xtr/MOpX4u5GnbRdNxKPA0GpSzi8PIbVc9MmP05De4=";
      ldflags = ["-s" "-X=github.com/github/gh-stack/cmd.Version=${version}"];
      nativeCheckInputs = [final.gitMinimal];
      # Some tests resolve branches through git and need a repository.
      preCheck = ''
        git init --quiet
      '';
      meta = {
        description = "GitHub CLI extension to use stacked PRs";
        homepage = "https://github.com/github/gh-stack";
        license = final.lib.licenses.mit;
        mainProgram = "gh-stack";
      };
    };
    # gh with gh-image and gh-stack baked in. There is no GH_DATA_DIR, so
    # XDG_DATA_HOME is pinned to a store path holding just these extensions
    # (auth is unaffected; imperatively-installed extensions are hidden).
    gh-with-image = let
      extensionsDir = final.runCommand "gh-extensions" {} ''
        mkdir -p $out/gh/extensions/gh-image $out/gh/extensions/gh-stack
        ln -s ${final.lib.getExe final.gh-image} $out/gh/extensions/gh-image/gh-image
        ln -s ${final.lib.getExe final.gh-stack} $out/gh/extensions/gh-stack/gh-stack
      '';
    in
      final.symlinkJoin {
        name = "gh-with-image";
        paths = [final.gh];
        nativeBuildInputs = [final.makeWrapper];
        postBuild = ''
          wrapProgram $out/bin/gh --set XDG_DATA_HOME ${extensionsDir}
        '';
        inherit (final.gh) meta;
      };
    # The `gh` a Claude session gets: first on PATH in the claude-code wrapper
    # below, and the `gh` every agent-facing script in scripts/default.nix
    # runs. gh-with-image so `gh image` works in-sandbox; browser cookies are
    # unreachable there, so auth comes from GH_SESSION_TOKEN (see envVars).
    # --admin is dropped, so `gh pr merge --admin` cannot bypass branch protection.
    # Merging, marking ready, approving and opening a non-draft PR are refused,
    # through the CLI and through `gh api` (REST and GraphQL), because they
    # finish work under the user's name. gh-axi resolves `gh` to this script.
    gh-agent = final.writeShellScriptBin "gh" ''
      refuse() {
        echo "gh: refused $1 in an agent session. Merging, marking ready and approving are the user's to do." >&2
        exit 1
      }
      case "''${1:-} ''${2:-}" in
        "pr merge") refuse "gh pr merge" ;;
        "pr ready") refuse "gh pr ready" ;;
        "pr review")
          for arg in "$@"; do
            case "$arg" in --approve | -a) refuse "an approving review" ;; esac
          done
          ;;
        "pr create")
          draft=""
          for arg in "$@"; do
            case "$arg" in --draft | -d) draft=1 ;; esac
          done
          [ -n "$draft" ] || refuse "a pull request opened without --draft"
          ;;
      esac
      if [ "''${1:-}" = "api" ]; then
        request="$*"
        previous=""
        for arg in "$@"; do
          if [ "$previous" = "--input" ] && [ -r "$arg" ]; then
            request="$request $(cat -- "$arg")"
          fi
          previous="$arg"
        done
        if ${final.gnugrep}/bin/grep -Eiq -- "(^|[^[:alnum:]_])event[\"']?[[:space:]]*[:=][[:space:]]*[\"']?approve([^[:alnum:]_]|$)" <<<"$request"; then
          refuse "an approving review"
        fi
        if ${final.gnugrep}/bin/grep -Eiq -- "pulls/[0-9]+/merge([?[:space:]]|$)|mergePullRequest|enablePullRequestAutoMerge|markPullRequestReadyForReview" <<<"$request"; then
          refuse "a merge or a ready-for-review through the API"
        fi
      fi
      args=()
      for arg in "$@"; do
        case "$arg" in
          --admin) ;;
          *) args+=("$arg") ;;
        esac
      done
      exec ${final.gh-with-image}/bin/gh "''${args[@]}"
    '';
    # Agent-facing GitHub CLI (https://github.com/kunchenguid/gh-axi): wraps
    # `gh` with TOON output, pre-computed totals and next-step hints. Built
    # from the npm tarball, which ships the compiled dist/; the lockfile pins
    # its two runtime dependencies only, so postPatch drops the dev manifest
    # to match. It resolves `gh` through PATH, so inside the sandbox it runs
    # the gh-agent shim above.
    gh-axi = final.buildNpmPackage rec {
      pname = "gh-axi";
      version = "0.1.35";
      src = final.fetchurl {
        url = "https://registry.npmjs.org/gh-axi/-/gh-axi-${version}.tgz";
        hash = "sha256-9yWr5EfJkqPWzA2aYyWGcj7RzxbHlRpAvODHPgkD5q4=";
      };
      postPatch = ''
        ${final.lib.getExe final.jq} 'del(.devDependencies, .scripts)' package.json > package.json.tmp
        mv package.json.tmp package.json
        cp ${../lockfiles/gh-axi.json} package-lock.json
      '';
      npmDepsHash = "sha256-NHsvrHpb+dvOef2qN1HJlpg8OAcgie3UI8BdgF1HE0o=";
      dontNpmBuild = true;
      meta = {
        description = "GitHub CLI for agents, wrapping gh with token-efficient output";
        homepage = "https://github.com/kunchenguid/gh-axi";
        license = final.lib.licenses.mit;
        mainProgram = "gh-axi";
      };
    };
    # Canonical codegraph MCP entry, merged into every claude entry point:
    # the base wrapper below and each mkClaudeFlavor in scripts/default.nix.
    # Claude Code only reads server definitions from mutable state files
    # (~/.claude.json, .mcp.json) — never settings.json — so the declarative
    # channel is the --mcp-config flag.
    codegraph-mcp-servers = {
      codegraph = {
        type = "stdio";
        command = final.lib.getExe final.codegraph;
        args = ["serve" "--mcp"];
      };
    };
    claude-code = let
      isDarwin = final.stdenv.isDarwin;

      safehouse = let
        src = final.fetchurl {
          url = "https://raw.githubusercontent.com/eugene1g/agent-safehouse/3b6261ae75a0ee3c8b93edf08e1cd64fa13e09fc/dist/safehouse.sh";
          hash = "sha256-3ChG6ASozqjyRw2vBoympAqDVTFUcBc4buX6ZPno45s=";
        };
      in
        final.stdenvNoCC.mkDerivation {
          pname = "agent-safehouse";
          version = "a7377924efadf5e3b9eac6924dcf979f1dec0f8e";
          inherit src;
          dontUnpack = true;
          installPhase = ''
            install -Dm755 $src $out/bin/safehouse
          '';
        };
      unwrapped = prev.claude-code;

      triple = final.stdenv.hostPlatform.config;
      suffix = builtins.replaceStrings ["-"] ["_"] triple;

      # --- macOS-specific ---
      nixRunProfile = final.writeText "nix-run-symlink.sb" ''
        ;; Allow reading /run symlink so /run/current-system/sw/bin resolves.
        ;; safehouse's --add-dirs-ro resolves symlinks via realpath, so /run
        ;; is never emitted as a literal in the sandbox profile.
        (allow file-read* (literal "/run"))
      '';

      # nix reads ~/.config/nix for user settings and the flake registry, and a
      # denied stat there aborts the command instead of falling back. Read
      # access suffices because nix never writes that directory. An appended
      # profile grants it, because safehouse refuses to start when an
      # --add-dirs-ro path is absent and this directory need not exist.
      nixUserConfProfile = final.writeText "nix-user-conf.sb" ''
        (allow file-read* (home-subpath "/.config/nix"))
      '';

      # ~/.nix-profile/bin sits on PATH ahead of /etc/profiles/per-user, and
      # node's spawn aborts on the first EPERM in a PATH lookup instead of
      # trying the next entry. The links resolve into /nix, which is already
      # readable, so reading the links themselves is all a lookup needs.
      nixUserProfileProfile = final.writeText "nix-user-profile.sb" ''
        (allow file-read*
          (home-literal "/.nix-profile")
          (home-subpath "/.local/state/nix/profiles"))
      '';

      opnix = final.opnix;
      coreutils = final.coreutils;
      opnixEnvConfig = final.writeText "claude-opnix-env.json" (builtins.toJSON {
        vars = [
          {
            name = "GH_TOKEN";
            reference = "op://Developer/Claude Code GitHub/Section_hkqdyxymn2ko5dudp7hdld6cre/token";
          }
          {
            name = "TYPESAFE_API_KEY";
            reference = "op://Developer/Jev/credential";
          }
        ];
      });

      # Jev/TypeSafe agent skill (https://docs.typesafe.ai). The marketplace
      # manifest at .claude-plugin/marketplace.json declares its one plugin's
      # source as the repo root, so --plugin-dir points there directly.
      typesafePlugin = final.fetchFromGitHub {
        owner = "typesafe-ai";
        repo = "skills";
        rev = "65a39f393687675ce170e6094757de20370365b9";
        hash = "sha256-Lh2Y90TFv+njKqo/g5WXEHw0Rk1jQSH5POqKtrvy5kM=";
      };

      # The agent-guard hook (FactbirdHQ/agent-skills) runs TypeScript, which
      # needs Node 22.18 or later. Its hook command resolves `node` from PATH,
      # where a project's dev shell can put an older one first, so this copy
      # names Node 24 by store path.
      agentGuardPlugin = final.runCommand "agent-guard" {} ''
        cp -r ${final.agent-skills-src}/agent-guard $out
        chmod -R u+w $out
        substituteInPlace $out/hooks/hooks.json \
          --replace-fail '"node ' '"${final.nodejs_24}/bin/node '
      '';

      # treefmt keeps its eval cache under the XDG cache home, which is
      # ~/Library/Caches on macOS instead of the ~/.cache the sandbox grants.
      # The grant covers only treefmt's own subdirectory, so the caches of
      # other applications stay denied.
      treefmtCacheProfile = final.writeText "treefmt-cache.sb" ''
        (allow file-read* file-write* (home-subpath "/Library/Caches/treefmt"))
      '';

      denyGhConfig = final.writeText "deny-gh-config.sb" ''
        (deny file-read* file-write* (home-subpath "/.config/gh"))
      '';

      # --- Shared ---
      ghEmptyConfig = final.runCommand "gh-empty-config" {} "mkdir -p $out";

      codegraphMcpConfig = final.writeText "codegraph-mcp.json" (builtins.toJSON {
        mcpServers = final.codegraph-mcp-servers;
      });


      envVars = [
        "PATH" "HOME" "USER" "TERM"
        "GH_TOKEN" "GH_CONFIG_DIR" "GH_SESSION_TOKEN"
        "ZENDESK_SUBDOMAIN" "ZENDESK_EMAIL"
        "AWS_ACCESS_KEY_ID" "AWS_SECRET_ACCESS_KEY" "AWS_SESSION_TOKEN"
        "AWS_REGION" "AWS_DEFAULT_REGION"
        "NIX_CFLAGS_COMPILE" "NIX_CFLAGS_COMPILE_FOR_BUILD"
        "NIX_LDFLAGS" "NIX_LDFLAGS_FOR_BUILD"
        "CARGO_TARGET_DIR" "RUST_SRC_PATH"
        "NODE_OPTIONS" "PLAYWRIGHT_BROWSERS_PATH" "PUPPETEER_EXECUTABLE_PATH"
        "NIX_SSL_CERT_FILE" "NODE_EXTRA_CA_CERTS"
        "NIX_CC_WRAPPER_TARGET_HOST_${suffix}" "NIX_CC_WRAPPER_TARGET_BUILD_${suffix}"
        "SIGNOZ_API_KEY"
        "TYPESAFE_API_KEY"
      ];

      envPassMacOS = builtins.concatStringsSep "," envVars;

      # bwrap: --setenv VAR "$VAR" for each set variable
      envPassLinux = builtins.concatStringsSep "\n" (map (v: ''
        if [[ -n "''${${v}:-}" ]]; then
          sandbox_args+=(--setenv "${v}" "''${${v}}")
        fi
      '') envVars);

      wrapper = final.writeShellScript "claude" ''
        ${if isDarwin then ''
        # Resolving the service-account reference costs ~2.4s -- almost all of
        # it local key derivation, not network -- and it dominated startup.
        # Cache the resolved exports and serve them stale-while-revalidate, so
        # only the very first launch pays. The cache lives under ~/.config,
        # which the sandbox denies by default (unlike ~/.cache or ~/.claude),
        # and is written 0600 via mktemp inside a 0700 directory.
        opnix_cache="$HOME/.config/opnix/cache/claude-env"
        opnix_ttl="''${CLAUDE_OPNIX_TTL:-43200}"

        opnix_fetch() {
          local dir tmp
          dir="''${opnix_cache%/*}"
          mkdir -p "$dir" || return 1
          chmod 700 "$dir" || return 1
          tmp="$(${coreutils}/bin/mktemp "$opnix_cache.XXXXXX")" || return 1
          if ${opnix}/bin/opnix env -config ${opnixEnvConfig} \
               -token-file "''${OPNIX_ENV_TOKEN_FILE:-$HOME/.config/opnix/token}" \
               >"$tmp" 2>/dev/null && grep -q '^export ' "$tmp"; then
            mv -f "$tmp" "$opnix_cache"
          else
            rm -f "$tmp"
            return 1
          fi
        }

        opnix_age=-1
        if [[ -f $opnix_cache ]]; then
          # Pinned coreutils: whichever stat PATH resolves to differs on the
          # mtime flag (-c %Y vs -f %m), so don't leave it to PATH order.
          opnix_age=$(( $(${coreutils}/bin/date +%s) - $(${coreutils}/bin/stat -c %Y "$opnix_cache") ))
        fi

        # Cold cache, or an explicit refresh after rotating the token: block.
        if (( opnix_age < 0 )) || [[ -n "''${CLAUDE_OPNIX_REFRESH:-}" ]]; then
          opnix_fetch || true
          opnix_age=0
        fi

        if [[ -f $opnix_cache ]]; then
          eval "$(<"$opnix_cache")"
          # Past its TTL: use the cached token now, refresh for the next launch.
          if (( opnix_age >= opnix_ttl )); then
            ( opnix_fetch >/dev/null 2>&1 & )
          fi
        fi
        '' else ""}
        export GH_CONFIG_DIR="${ghEmptyConfig}"
        export PATH="${final.gh-agent}/bin:${final.gh-axi}/bin:$PATH"

        add_dirs="$PWD"
        if [[ -n "''${CARGO_TARGET_DIR:-}" ]]; then
          add_dirs="$add_dirs:$CARGO_TARGET_DIR"
        fi

        extra_ro_dirs=""
        extra_rw_dirs=""
        claude_args=()
        while [[ $# -gt 0 ]]; do
          case "$1" in
            --add-dirs-ro=*)
              extra_ro_dirs="''${extra_ro_dirs:+$extra_ro_dirs:}''${1#--add-dirs-ro=}"
              shift
              ;;
            --add-dirs-ro)
              extra_ro_dirs="''${extra_ro_dirs:+$extra_ro_dirs:}$2"
              shift 2
              ;;
            --add-dirs=*)
              extra_rw_dirs="''${extra_rw_dirs:+$extra_rw_dirs:}''${1#--add-dirs=}"
              shift
              ;;
            --add-dirs)
              extra_rw_dirs="''${extra_rw_dirs:+$extra_rw_dirs:}$2"
              shift 2
              ;;
            *)
              claude_args+=("$1")
              shift
              ;;
          esac
        done

        # Enable codegraph, the TypeSafe agent skill, the agent-guard hook and
        # the working-style prompt in config/claude/system-prompt.md for every
        # session.
        # Trailing placement is load-bearing: --mcp-config and --plugin-dir
        # are variadic, so ahead of the user args they swallow positional
        # prompts as config paths. Subcommands (claude mcp list, claude
        # doctor, ...) reject the flags outright, so skip those.
        mcp_args=(--mcp-config ${codegraphMcpConfig})
        plugin_args=(--plugin-dir ${typesafePlugin} --plugin-dir ${agentGuardPlugin})
        prompt_args=(--append-system-prompt-file ${../config/claude/system-prompt.md})
        case "''${claude_args[0]:-}" in
          agents|auth|auto-mode|config|doctor|install|mcp|migrate-installer|plugin|plugins|project|setup-token|ultrareview|update|upgrade)
            mcp_args=()
            plugin_args=()
            prompt_args=()
            ;;
        esac

        ${if isDarwin then ''
        ro_dirs="/nix:/private/etc:$HOME/.nix-defexpr"
        '' else ''
        ro_dirs="/nix:/etc:/run:$HOME/.nix-defexpr"
        ''}
        if [[ -n "$extra_ro_dirs" ]]; then
          ro_dirs="$ro_dirs:$extra_ro_dirs"
        fi

        rw_dirs="$add_dirs:$HOME/.cache:$HOME/.local/share:$HOME/.claude"
        if [[ -n "$extra_rw_dirs" ]]; then
          rw_dirs="$rw_dirs:$extra_rw_dirs"
        fi

        ${if isDarwin then ''
        exec ${safehouse}/bin/safehouse \
          --add-dirs-ro="$ro_dirs" \
          --append-profile=${nixRunProfile} \
          --append-profile=${nixUserConfProfile} \
          --append-profile=${nixUserProfileProfile} \
          --append-profile=${treefmtCacheProfile} \
          --append-profile=${denyGhConfig} \
          --enable agent-browser \
          --add-dirs="$rw_dirs" \
          --env-pass=${envPassMacOS} \
          -- ${unwrapped}/bin/claude --dangerously-skip-permissions "''${claude_args[@]}" "''${mcp_args[@]}" "''${plugin_args[@]}" "''${prompt_args[@]}"
        '' else ''
        sandbox_args=()

        # Essential system mounts
        sandbox_args+=(--dev /dev --proc /proc --tmpfs /tmp)

        # Read-only bind mounts
        IFS=':' read -ra _ro_paths <<< "$ro_dirs"
        for p in "''${_ro_paths[@]}"; do
          if [[ -n "$p" ]] && [[ -e "$p" ]]; then
            sandbox_args+=(--ro-bind "$p" "$p")
          fi
        done

        # Read-write bind mounts
        IFS=':' read -ra _rw_paths <<< "$rw_dirs"
        for p in "''${_rw_paths[@]}"; do
          if [[ -n "$p" ]]; then
            mkdir -p "$p"
            sandbox_args+=(--bind "$p" "$p")
          fi
        done

        # Pass through environment variables
        ${envPassLinux}

        # Namespace isolation with network access preserved
        sandbox_args+=(--unshare-all --share-net)

        exec ${final.bubblewrap}/bin/bwrap "''${sandbox_args[@]}" \
          -- ${unwrapped}/bin/claude --dangerously-skip-permissions "''${claude_args[@]}" "''${mcp_args[@]}" "''${plugin_args[@]}" "''${prompt_args[@]}"
        ''}
      '';
    in
      final.symlinkJoin {
        name = "claude-code-safehouse";
        paths = [unwrapped];
        inherit (unwrapped) meta;
        passthru.unwrapped = unwrapped;
        postBuild = ''
          rm $out/bin/claude
          ln -s ${wrapper} $out/bin/claude
        '';
      };
  };
}
