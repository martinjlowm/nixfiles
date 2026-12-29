# Claude Code configuration
{
  nextPkgsClaude,
  pkgs,
  lib,
  inputs,
  ...
}: let
  claudeDirectory = ../../config/claude;
  stripMdExt = name: lib.removeSuffix ".md" name;
  # Every file in config/claude/rules/, appended to ~/.claude/CLAUDE.md in
  # name order. FactbirdHQ/agents-mj builds its fleet house rules from the same
  # directory of the commit its claude-config input pins.
  sharedRules =
    builtins.filter (lib.hasSuffix ".md")
    (builtins.attrNames (builtins.readDir "${claudeDirectory}/rules"));
  # Skills taken from FactbirdHQ/agent-skills (the `agent-skills` flake input)
  # rather than copied into config/claude/skills, so a `nix flake update
  # agent-skills` picks up their changes.
  sharedSkills = ["fleet-conversation"];
  # The dial9 trace-analysis skills, from the dial9 repository that
  # agent-skills pins. Their scripts find dial9-toolkit's scripts/ in a
  # sibling directory, so the whole directory installs as one set.
  dial9SkillSource = import "${inputs.agent-skills}/dial9";
  dial9Skills = builtins.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir dial9SkillSource));
  # Upstream links the toolkit's parser and each viewer-urls.md into
  # dial9-viewer/ui/. Home Manager links those links as they are, and
  # ~/.claude/skills holds no ui/ for them to reach, so this copy follows them.
  dial9SkillDirectory = pkgs.runCommand "dial9-skills" {} "cp -RL ${dial9SkillSource} $out";
  # Skills taken from humanlayer/skills (the `humanlayer-skills` input), each
  # under plugins/<name>/skills/<name>.
  humanlayerSkills = ["show-me"];
  # Skills taken from mattpocock/skills (the `mattpocock-skills` input), each
  # under skills/<category>/<name>. `retro` loads `writing-for-agents` by name,
  # so the two ship together.
  mattpocockSkills = {
    codebase-design = "engineering/codebase-design";
    grilling = "productivity/grilling";
    retro = "engineering/retro";
    wait-what = "productivity/wait-what";
    writing-for-agents = "productivity/writing-for-agents";
  };
  # Skills taken from the pstack plugin in cursor/plugins (the `cursor-plugins`
  # input), each under pstack/skills/<name>. `ketchup` reads the voice in
  # ../bro/SKILL.md, so the two ship together.
  pstackSkills = ["benchmark-checklist" "bro" "ketchup"];
  scripts = pkgs.callPackage ../../scripts {
    asd-ste100-skill = inputs.asd-ste100-skill;
    claude-code = nextPkgsClaude.claude-code;
  };
in {
  # CLI on PATH for manual use (codegraph status/query/impact ...). The MCP
  # server itself is injected via pkgs.codegraph-mcp-servers: the claude-code
  # overlay wrapper and every mkClaudeFlavor pass it with --mcp-config.
  # NOT declared via programs.claude-code.mcpServers: that option never
  # writes config files — it wraps the binary with the variadic --mcp-config
  # flag ahead of "$@", which swallows positional args (`claude "prompt"`
  # and `claude mcp list` both break with "MCP config file not found").
  # rtk must resolve by bare name: the hook below rewrites commands to
  # literal `rtk ...`, and rtk's self-check warns daily unless the hook
  # command in settings.json is exactly "rtk hook claude".
  home.packages = [
    pkgs.codegraph
    pkgs.rtk
    scripts.claude-block-new-python
    scripts.claude-ste-check
    scripts.claude-system-prompt
  ];

  programs.claude-code = {
    enable = true;
    package = nextPkgsClaude.claude-code;
    # Global context: the laptop-only CLAUDE.md, which carries the RTK
    # awareness block `rtk init -g` would embed, followed by the shared rules.
    # (Renamed from memory.source in HM 26.05.)
    context = lib.concatMapStringsSep "\n" builtins.readFile (
      [(claudeDirectory + "/CLAUDE.md")]
      ++ map (name: claudeDirectory + "/rules/${name}") sharedRules
    );
    agents = builtins.listToAttrs (builtins.map (name: {
        name = stripMdExt name;
        value = claudeDirectory + "/agents/${name}";
      })
      (builtins.attrNames (builtins.readDir "${claudeDirectory}/agents")));
    commands = builtins.listToAttrs (builtins.map (name: {
        name = stripMdExt name;
        value = claudeDirectory + "/commands/${name}";
      })
      (builtins.attrNames (builtins.readDir "${claudeDirectory}/commands")));
    skills =
      builtins.listToAttrs (builtins.map (name: {
          inherit name;
          value = claudeDirectory + "/skills/${name}";
        })
        (builtins.attrNames (builtins.readDir "${claudeDirectory}/skills")))
      // lib.genAttrs sharedSkills (name: "${inputs.agent-skills}/${name}")
      // lib.genAttrs dial9Skills (name: "${dial9SkillDirectory}/${name}")
      // lib.genAttrs humanlayerSkills (name: "${inputs.humanlayer-skills}/plugins/${name}/skills/${name}")
      // lib.mapAttrs (_: path: "${inputs.mattpocock-skills}/skills/${path}") mattpocockSkills
      // lib.genAttrs pstackSkills (name: "${inputs.cursor-plugins}/pstack/skills/${name}")
      // {
        # danyuchn/asd-ste100-skill ships as a marketplace plugin, but its
        # whole payload is one ordinary skill directory with SKILL.md at the
        # repo root, the same shape show-me and typesafe-ai are in. The fleet
        # copies skill directories, not marketplace plugins, so this stays a
        # directory reference rather than extraKnownMarketplaces, and the
        # laptop and the fleet run identical skill text either way.
        asd-ste100 = "${inputs.asd-ste100-skill}";
      };
    settings = {
      model = "opus";
      # model = "fable";
      # Auto-allow list codegraph's installer would add. Redundant while the
      # sandbox wrapper passes --dangerously-skip-permissions, but kept for
      # parity in case that ever changes.
      permissions.allow = [
        "mcp__codegraph__codegraph_explore"
        "mcp__codegraph__codegraph_search"
        "mcp__codegraph__codegraph_node"
        "mcp__codegraph__codegraph_callers"
        "mcp__codegraph__codegraph_callees"
        "mcp__codegraph__codegraph_impact"
        "mcp__codegraph__codegraph_files"
        "mcp__codegraph__codegraph_status"
      ];
      hooks = {
        PreToolUse = [
          # Connector tools that send under the user's name. A hook, not
          # permissions.deny, because hooks run under
          # --dangerously-skip-permissions. A session drafts and the user sends.
          {
            matcher = "mcp__claude_ai_Slack__slack_(send|schedule)_message|mcp__claude_ai_Microsoft_365__(outlook_(send_mail|send_draft|forward_mail)|teams_(send_chat_message|send_channel_message|reply_channel_message))";
            hooks = [
              {
                type = "command";
                command = "echo 'Blocked: a session never sends a message under the user name. Draft it with slack_send_message_draft or outlook_create_draft, or show the text, and the user sends it.' >&2; exit 2";
              }
            ];
          }
          # Blocks a newly generated Python script (Write/Edit, or a Bash
          # redirect into a .py path). Running or editing an existing .py
          # file, such as a vendored dependency's own script, is unaffected:
          # the rule is about what this session authors, not every file that
          # happens to be Python.
          {
            matcher = "Write|Edit|Bash";
            hooks = [
              {
                type = "command";
                command = "claude-block-new-python";
              }
            ];
          }
          # Lints a gh/git commit's --body-file (or -F) text against
          # ASD-STE100's structural rules before the post happens.
          {
            matcher = "Bash";
            hooks = [
              {
                type = "command";
                command = "claude-ste-check";
              }
            ];
          }
          # Declarative replacement for `rtk init -g`: rewrites Bash commands
          # (git status -> rtk git status) to compress output before it
          # reaches context.
          {
            matcher = "Bash";
            hooks = [
              {
                type = "command";
                command = "rtk hook claude";
              }
            ];
          }
        ];
      };
      env = {
        # agent-guard lets an agent arm auto-merge only on this login's PRs.
        AGENT_GUARD_OWNER = "martinjlowm";
        DEVENV_TUI = "false";
        CLAUDE_CODE_ENABLE_TELEMETRY = "1";
        OTEL_METRICS_EXPORTER = "otlp";
        OTEL_LOGS_EXPORTER = "otlp";
        OTEL_EXPORTER_OTLP_PROTOCOL = "grpc";
        OTEL_EXPORTER_OTLP_ENDPOINT = "http://localhost:4317";
        OTEL_METRIC_EXPORT_INTERVAL = "10000";
        OTEL_LOGS_EXPORT_INTERVAL = "5000";
        OTEL_LOG_TOOL_DETAILS = "1";
        OTEL_LOG_USER_PROMPTS = "1";
        OTEL_METRICS_INCLUDE_SESSION_ID = "true";
      };
      enabledPlugins = {
        "ralph-loop@claude-plugins-official" = true;
        "rust-analyzer-lsp@claude-plugins-official" = true;
        "typescript-lsp@claude-plugins-official" = true;
        "aws-cdk@aws-skills" = true;
        "aws-cost-ops@aws-skills" = true;
        "document-skills@anthropic-agent-skills" = true;
      };
      skipDangerousModePermissionPrompt = true;
      attribution = {
        commit = "";
        pr = "";
      };
      extraKnownMarketplaces = {
        impeccable = {
          source = {
            source = "github";
            repo = "pbakaus/impeccable";
          };
        };
      };
    };
  };
}
