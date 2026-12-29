# Claude Code configuration

`modules/home/claude-code.nix` deploys the contents of `config/claude/` through the
home-manager `programs.claude-code` module. The package comes from `nextPkgsClaude`.

## Deployed files

| Source | Deployed as |
| --- | --- |
| `config/claude/CLAUDE.md`, then every `config/claude/rules/*.md` in name order | `programs.claude-code.context`, concatenated into `~/.claude/CLAUDE.md` |
| `config/claude/agents/<name>.md` | Subagent `<name>` |
| `config/claude/commands/<name>.md` | Command `<name>` |
| `config/claude/skills/<name>/` | Skill `<name>` |

Rules, agents, commands and skills are enumerated by reading the directory at evaluation
time, so a new file is picked up by adding it and rebuilding. Agent and command names drop the
`.md` suffix; skill names are the directory names. `config/claude/loops/` and
`config/claude/templates/` are not deployed to `~/.claude`; the packages that use them read
them from the Nix store.

## Rules

`config/claude/rules/` holds the rules shared by laptop and fleet sessions.

| File | Covers |
| --- | --- |
| `code.md` | JSON types, logic apart from I/O, the premise of a change, types for rules, reuse, failures, message consumers, names, tests, checks before a push |
| `disclosure.md` | The line that marks agent-written text on GitHub |
| `github.md` | Mentions, draft PRs, `pr-description`, one change per PR, review requests and the merge queue, shared ground, review threads, posting once |
| `writing.md` | `unslop` and its six binding items, claiming only checked work, code comments, aligned diagrams, the four documentation modes |

The mj-agents fleet builds its house rules from the same files, read from its
`claude-config` flake input.

## Agents

Every file in `config/claude/agents/` is a subagent with YAML frontmatter.

| Agent | Role |
| --- | --- |
| `incident-root-cause` | Investigates one incident signal for the incident RCA routine |
| `pentest-surface-probe` | Probes one staging surface for the weekly pentest routine |
| `pr-review-orchestrator` | Runs the PR-review pipeline over the agents below. `/pr-review` spawns it on the laptop |
| `review-cdk-infra` | Reviews AWS CDK changes |
| `review-claim-verifier` | Verifies one review claim against dependency source and docs |
| `review-code-comments` | Reviews the code comments a PR adds or leaves |
| `review-datafusion` | Reviews DataFusion code against the docs for the lockfile's version |
| `review-patterns-types-errors` | Reviews patterns, types, error handling and naming |
| `review-perf-claim-verifier` | Verifies one review claim that rests on a measurement |
| `review-rust-mono-items` | Compares monomorphization output between a Rust PR and its base |
| `review-rust-performance` | Reviews hot-path cost and async use in the Rust code a PR changes |
| `review-tests-perf-security` | Reviews conventions, coupling, tests, performance and security |
| `review-ui-properties` | Explores the UI a PR changes with Bombadil |
| `review-verus` | Reports the Rust unit tests in a PR that a proved Verus contract can replace |
| `review-visual` | Runs `visual-comparison` for a PR that changes UI |

mj-agents bakes these into its image by name, from its `nixfilesAgentNames` list.

## Loop prompts

`config/claude/loops/` holds the prompts the loop packages send to `claude`. Each
derivation in `scripts/default.nix` exports the store path of its prompt in an environment
variable.

| File | Read by | Variable |
| --- | --- | --- |
| `loop.md` | `loop` | `LOOP_PROMPT` |
| `fix.md` | `fix` | `LOOP_PROMPT` |
| `ci-triage.md` | `loop`, `fix` | `LOOP_CI_TRIAGE_PROMPT` |
| `loop-sleep.md` | `loop`, `fix` | `LOOP_SLEEP_PROMPT` |
| `loop-disclosure.md` | `loop`, `fix` | `LOOP_DISCLOSURE_PROMPT` |
| `roadmap-sync.md` | `roadmap-sync`, as an appended system prompt | `ROADMAP_SYNC_PROMPT` |
| `tech-spec.md` | `tech-spec` | `TECH_SPEC_PROMPT` |

## Skills

`agent-browser`, `ffmpeg`, `frontend-design`, `gh-axi`, `image-upload`, `pr-comments`,
`pr-description`, `pr-review`, `prd`, `resolve`, `review-protocol`, `rust-performance`,
`tokio-async`, `ui-property-test`, `unslop`, `visual-comparison`, `zendesk-ticket`.

`pr-review` sets `disable-model-invocation`, so only the user can invoke it, as
`/pr-review [<number> | <url>] [mono]`. It checks out the PR head in a worktree under
`$TMPDIR/pr-review/`, spawns `pr-review-orchestrator` with `Delivery: by_author` and
`Visual review: none`, and audits the pending review or lists the draft findings it returns.
`mono` adds a `Mono-item review` block for `*.rs`, `Cargo.toml` and `Cargo.lock`.

`review-protocol` sets `user-invocable: false`. It holds the protocol the `review-*` agents
and claim verifiers read before their own instructions: constraints, evidence, comment
craft, the finding schema and the result file.

These skills come from flake inputs instead of `config/claude/skills/`. Every input is
`flake = false`.

| Skill | Input | Path in the input |
| --- | --- | --- |
| `fleet-conversation` | `agent-skills` (FactbirdHQ/agent-skills) | `fleet-conversation` |
| Every `dial9-*` skill | `agent-skills` (FactbirdHQ/agent-skills) | `import "${inputs.agent-skills}/dial9"` |
| `show-me` | `humanlayer-skills` (humanlayer/skills) | `plugins/show-me/skills/show-me` |
| `grilling` | `mattpocock-skills` (mattpocock/skills) | `skills/productivity/grilling` |
| `retro` | `mattpocock-skills` (mattpocock/skills) | `skills/engineering/retro` |
| `wait-what` | `mattpocock-skills` (mattpocock/skills) | `skills/productivity/wait-what` |
| `writing-for-agents` | `mattpocock-skills` (mattpocock/skills) | `skills/productivity/writing-for-agents` |
| `benchmark-checklist` | `cursor-plugins` (cursor/plugins) | `pstack/skills/benchmark-checklist` |
| `bro` | `cursor-plugins` (cursor/plugins) | `pstack/skills/bro` |
| `ketchup` | `cursor-plugins` (cursor/plugins) | `pstack/skills/ketchup` |

agent-skills pins dial9-rs/dial9 as its own `dial9` flake input. Its `dial9/default.nix`
reads that pin from agent-skills' `flake.lock` and evaluates to the skills directory. The
module copies it with `cp -RL` into the `dial9-skills` derivation and installs every
directory in the copy. Upstream's links into `dial9-viewer/ui/` then resolve under
`~/.claude/skills`. The `dial9-*` scripts find `dial9-toolkit/scripts/` in a sibling
directory.

`show-me`, `retro`, `wait-what`, `benchmark-checklist`, `bro` and `ketchup` set
`disable-model-invocation`, so only the user can invoke them as skills. `retro` loads
`writing-for-agents` as its first step. `ketchup` reads its voice from `bro`.
The diagram rule in `rules/writing.md` and `pr-description` read its `SKILL.md` from
`~/.claude/skills/show-me/` for the views a diagram or a PR body draws.

`image-upload` stores files with the backend named in an `Image uploads` section of the
instructions in context. `config/claude/CLAUDE.md` declares `github-session`, documented in
`config/claude/skills/image-upload/backends/github-session.md`. A project declaration
overrides it.

## Commands and templates

`config/claude/commands/` holds `quarter-summary.md`. `config/claude/templates/` holds
`tech-spec.md`, which the `tech-spec` package reads through `TECH_SPEC_TEMPLATE`, and
`ESTIMATION.md`, which no package or prompt reads.

## System prompt

| File | Role |
| --- | --- |
| `config/claude/system-prompt.md` | The `claude` wrapper passes it with `--append-system-prompt-file` to every session, after the user arguments. Subcommands such as `claude mcp` do not get it. Claude Code appends it to the end of its main system block. |
| `config/claude/upstream-system-prompt.md` | The output of `claude-system-prompt` for the `nextPkgsClaude` binary. No package reads it. |

`claude-system-prompt [<claude-binary>]` is a home-manager package. It prints the system
blocks and the tool descriptions that an interactive session of the binary sends, as
Markdown. The default binary is the unwrapped `nextPkgsClaude.claude-code`, so the output
does not contain `system-prompt.md`.

The capture runs the binary in an empty temporary home under `script`, which supplies a
pseudo-terminal. The binary sends its requests to a local stand-in for the Messages API.
The stand-in records the first request that carries tools and answers each request with
HTTP 400. The capture needs no network and no account. It fails after 60 seconds without a
request that carries tools. If `CLAUDE_SYSTEM_PROMPT_DEBUG` is set, the stand-in writes the
method, path and body length of each request to stderr.

The output leaves out the billing header block. It replaces the temporary home with
`$HOME`. `--exclude-dynamic-system-prompt-sections` moves the working directory, the
environment and the git status out of the system blocks. The output does not contain
settings, plugins, skills, MCP servers or `CLAUDE.md`, because the temporary home has none.

## Settings

| Setting | Value |
| --- | --- |
| `model` | `opus` |
| `skipDangerousModePermissionPrompt` | `true` |
| `attribution.commit`, `attribution.pr` | empty, which suppresses generated attribution |
| `permissions.allow` | the eight `mcp__codegraph__*` tools |

`env` enables OpenTelemetry export to `localhost:4317` over gRPC, including tool details,
user prompts and session ids.

`enabledPlugins` turns on `ralph-loop`, `rust-analyzer-lsp` and `typescript-lsp` from
`claude-plugins-official`, `aws-cdk` and `aws-cost-ops` from `aws-skills`, and
`document-skills` from `anthropic-agent-skills`. `extraKnownMarketplaces` adds
`pbakaus/impeccable`.

The TypeSafe agent skill (`typesafe-ai/skills`) is not one of these: it is fetched in the
`claude-code` overlay and passed to every session with a trailing `--plugin-dir`, the same way
codegraph is passed `--mcp-config`, because `programs.claude-code.plugins` has the same
positional-argument-swallowing wrapper bug already worked around for `mcpServers`. `TYPESAFE_API_KEY`
is resolved from 1Password (`op://Developer/Jev/credential`) alongside `GH_TOKEN`.

## Sandbox PATH

The `claude-code` overlay wrapper prepends two directories to `PATH`.

| Directory | Provides |
| --- | --- |
| `gh-agent` | `gh`, built from `gh-with-image`, with `--admin` removed from every invocation. Exits 1 without running `gh` on `pr merge`, `pr ready`, `pr review --approve` or `-a`, `pr create` without `--draft` or `-d`, and an `api` call whose arguments or `--input` file set an `APPROVE` event, target `pulls/<n>/merge`, or name `mergePullRequest`, `enablePullRequestAutoMerge` or `markPullRequestReadyForReview`. `GH_CONFIG_DIR` points at an empty store path, so auth comes from `GH_TOKEN`. |
| `pkgs.gh-axi` | `gh-axi`, which runs `gh` by bare name and therefore goes through `gh-agent`. |

`gh-axi setup hooks` is not run. The `SessionStart` hook it would install prints `0 open`
issues and pull requests outside a GitHub repository, rather than an explicit empty state.

## Hooks

Two `PreToolUse` hooks match `Bash`.

| Hook | Behaviour |
| --- | --- |
| Interpreter guard | Fails the call with a message when the command contains `python3`. |
| `rtk hook claude` | Rewrites commands to run under `rtk`, compressing output before it reaches the context. |

One `PreToolUse` hook matches the connector tools that send under the user's name and fails every call: `slack_send_message`, `slack_schedule_message`, `outlook_send_mail`, `outlook_send_draft`, `outlook_forward_mail`, `teams_send_chat_message`, `teams_send_channel_message` and `teams_reply_channel_message`. It is a hook rather than a `permissions.deny` entry because hooks run under `--dangerously-skip-permissions`.

The `rtk` hook command must read exactly `rtk hook claude`, and `rtk` must resolve by bare
name, or rtk's self-check warns daily.

The interpreter guard matches the literal anywhere in the command string, including inside
text that only describes it. Writing about the guard from a shell command trips it.

## MCP servers

Injected through the `--mcp-config` flag by the `claude-code` overlay wrapper and by every
flavour built with `mkClaudeFlavor`, not through `programs.claude-code.mcpServers`. That
option writes no config file. It wraps the binary with a variadic `--mcp-config` ahead of
`"$@"`, which swallows positional arguments, so `claude "prompt"` and `claude mcp list` both
fail under it.

`pkgs.codegraph` and `pkgs.rtk` are installed as ordinary packages so both remain callable
from a shell.
