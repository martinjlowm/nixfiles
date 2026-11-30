# Lima VM that builds aarch64-linux natively and x86_64-linux through Rosetta 2
{inputs, ...}: {
  imports = [inputs.nix-rosetta-builder.darwinModules.default];

  nix-rosetta-builder = {
    onDemand = true;
    cores = 8;
    memory = "16GiB";
    diskSize = "40GiB";
  };
}
