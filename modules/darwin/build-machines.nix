# Renders nix.buildMachines into /etc/nix/machines.
#
# Determinate Nix owns nix.conf, so nix.enable is false and nix-darwin writes
# nothing from nix.buildMachines. The Determinate nix.conf reads this file
# through the default `builders = @/etc/nix/machines`.
{
  config,
  lib,
  ...
}: let
  machineLine = import ./machine-line.nix {inherit lib;};
in {
  environment.etc."nix/machines" = {
    text = lib.concatMapStrings (m: machineLine m + "\n") config.nix.buildMachines;
    # nix-darwin overwrites an unmanaged /etc file only when its hash is listed.
    knownSha256Hashes = ["62c4ca31a3b1a4122c1d67e7feb5daf5ff644aad3cfbb7e0151677a5806d9e24"];
  };
}
