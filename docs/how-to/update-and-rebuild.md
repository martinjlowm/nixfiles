# Update dependencies and rebuild

## Rebuild after a local change

```bash
sudo rebuild
```

`rebuild` builds `darwinConfigurations.$(hostname -s)` from the repository the working
directory sits in, with full build logs. Activation runs as root, so it needs `sudo`. The
host is also reachable as `Martins-MacBook-Pro`, an alias for the same configuration.

Run it from outside the repository and it falls back to `~/projects/nixfiles`.

## Rebuild only your home directory, without sudo

```bash
rebuild home
```

This builds `homeConfigurations.$USER` and activates it as you. Use it when `sudo` is not
available and the change sits under `users/` or `modules/home/`.

It installs your home-manager packages into `~/.nix-profile`, the same profile `sudo rebuild`
installs them into, so the two can alternate in either order. Everything under
`modules/darwin/` stays at the last `sudo rebuild`: system packages, the
`launchd.user.agents` such as yabai and sketchybar, Homebrew and macOS defaults.

## Check a change before switching

```bash
rebuild build
```

This builds without activating. To see what a switch would change, compare the result
against the running system:

```bash
nix store diff-closures /run/current-system ./result
```

## Update every input

```bash
nix flake update
sudo rebuild
```

## Update one input

```bash
nix flake update nixpkgs
```

The three `nextNixpkgs*` inputs are pinned to explicit revisions rather than a branch, so
`nix flake update` will not move them. Bump the revision in `flake.nix` to move one.

## Move to a new Rust release

`rustToolchain` in `overlays/default.nix` names the Rust release for the shell's `cargo` and
`rust-analyzer`, and for the Rust packages this repository builds. Set it to another
`rustPackages_1_*` attribute to move it.

If `nixpkgs` does not have that attribute yet, update the `nixpkgs` input first.

## Review the system prompt of a Claude Code upgrade

After you move `nextPkgsClaude` to a new Claude Code version, rebuild your home directory.
Then capture the new system prompt over the committed one:

```bash
rebuild home
claude-system-prompt > config/claude/upstream-system-prompt.md
git diff config/claude/upstream-system-prompt.md
```

If the diff conflicts with `config/claude/system-prompt.md`, change that file in the same
commit as the version bump.

## Roll back

```bash
darwin-rebuild switch --rollback
```

Or boot an earlier generation from the list:

```bash
darwin-rebuild --list-generations
```

## Recover from a failed evaluation

If evaluation fails on a missing file that exists in your working tree, it is untracked. A
flake copies only tracked files.

```bash
git status --short
git add <the missing file>
```
