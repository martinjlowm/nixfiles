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
  dashIfNull = value:
    if value == null
    then "-"
    else value;
  dashIfEmpty = values:
    if values == []
    then "-"
    else lib.concatStringsSep "," values;

  # Positional fields of one nix.conf(5) `builders` entry. "-" marks a field as unset.
  machineLine = m:
    lib.concatStringsSep " " [
      "${m.protocol}://${lib.optionalString (m.sshUser != null) "${m.sshUser}@"}${m.hostName}"
      (lib.concatStringsSep "," m.systems)
      (dashIfNull m.sshKey)
      (toString m.maxJobs)
      (toString m.speedFactor)
      (dashIfEmpty m.supportedFeatures)
      (dashIfEmpty m.mandatoryFeatures)
      (dashIfNull m.publicHostKey)
    ];
in {
  environment.etc."nix/machines" = {
    text = lib.concatMapStrings (m: machineLine m + "\n") config.nix.buildMachines;
    # nix-darwin overwrites an unmanaged /etc file only when its hash is listed.
    knownSha256Hashes = ["62c4ca31a3b1a4122c1d67e7feb5daf5ff644aad3cfbb7e0151677a5806d9e24"];
  };
}
