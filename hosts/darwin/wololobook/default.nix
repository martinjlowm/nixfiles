# Host configuration for wololobook (MacBook)
{
  inputs,
  pkgs,
  nextPkgs,
  hostname,
  username,
  ...
}: {
  imports = [
    ../../../modules/darwin
  ];

  # Host-specific overrides
  nixpkgs.hostPlatform = "aarch64-darwin";

  # Enable sketchybar on this host
  services.sketchybar.enable = true;

  # Podman machine
  services.podman.enable = true;

  # SigNoz observability platform
  services.signoz = {
    enable = true;
    port = 9000;
  };

  # base64 of "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHfxyvkVve+6oB3/X+O+BeDyhaYt8xx/49+3PSNOlh0m nix-builder-host"
  services.mj-nix-builder.hostPublicKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSUhmeHl2a1Z2ZSs2b0IzL1grTytCZUR5aGFZdDh4eC80OSszUFNOT2xoMG0gbml4LWJ1aWxkZXItaG9zdA==";

  # Configure home-manager for this user
  home-manager.users.${username} = import ../../../users/martinjlowm;

  # 1Password configuration
  programs._1password = {
    enable = true;
    package = nextPkgs._1password-cli;
  };
  # 1Password.app updates itself in /Applications. The nix-darwin module would
  # copy its packaged version back over the update on every activation.
  programs._1password-gui.enable = false;

}
