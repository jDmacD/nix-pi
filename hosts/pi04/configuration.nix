{ ... }:
{
  imports = [
    ../../modules/nixos/profiles/pi5-nvme.nix
    ./disk-configuration.nix
  ];

  # Host-specific configuration for pi04 goes here.
}
