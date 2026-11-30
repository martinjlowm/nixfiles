# Default Darwin module - imports all Darwin-specific modules
{...}: {
  imports = [
    ./system.nix
    ./packages.nix
    ./homebrew.nix
    ./yabai.nix
    ./jankyborders.nix
    ./build-machines.nix
    ./rosetta-builder.nix
    ./mj-nix-builder.nix
    ./podman.nix
    ./signoz.nix
  ];
}
