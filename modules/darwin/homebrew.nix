# Homebrew, for apps that need their vendor's code signature or have no macOS build in nixpkgs
{
  inputs,
  pkgs,
  username,
  ...
}: {
  imports = [inputs.nix-homebrew.darwinModules.nix-homebrew];

  # nix-homebrew installs brew itself under /opt/homebrew; nix-darwin's
  # homebrew module below only drives a brew that already exists.
  nix-homebrew = {
    enable = true;
    user = username;
  };

  # macOS 27 denies the nixpkgs builds of these browsers access to their own
  # profile directories, and shows no prompt to grant it. nixpkgs signs only
  # the executable, ad hoc, so macOS has no stable identity to grant access
  # to. The casks ship the vendors' Developer ID bundles, so a grant survives
  # updates.
  #
  # macOS loads Tailscale's network extension only from a Developer ID bundle.
  #
  # nixpkgs packages Hopper for Linux only.
  homebrew = {
    enable = true;
    casks = [
      "brave-browser"
      "firefox"
      "hopper-disassembler"
      "tailscale-app"
      "whatsapp"
    ];
  };

  # Hopper embeds no Python, and the path it tries first exists only with Xcode.
  # It runs its scripts, including the bridge REA drives it with, in this library.
  system.defaults.CustomUserPreferences."com.cryptic-apps.hopper-web-4".PythonPath = "${pkgs.python3}/lib/lib${pkgs.python3.libPrefix}.dylib";
}
