# Renders one `builders` entry of nix.conf(5) from a nix.buildMachines item.
{lib}: let
  dashIfNull = value:
    if value == null
    then "-"
    else value;
  dashIfEmpty = values:
    if values == []
    then "-"
    else lib.concatStringsSep "," values;
in
  # The fields are positional. "-" marks a field as unset.
  m:
    lib.concatStringsSep " " [
      "${m.protocol}://${lib.optionalString (m.sshUser != null) "${m.sshUser}@"}${m.hostName}"
      (lib.concatStringsSep "," m.systems)
      (dashIfNull m.sshKey)
      (toString m.maxJobs)
      (toString m.speedFactor)
      (dashIfEmpty m.supportedFeatures)
      (dashIfEmpty m.mandatoryFeatures)
      (dashIfNull m.publicHostKey)
    ]
