# Raspberry Pi 5 hosts that boot entirely from NVMe (no SD card).
#
# Same as profiles/pi5.nix minus nixos-raspberrypi's `sd-image` module. That
# module owns `/` and `/boot/firmware` (by label, on the SD card), so it can't
# be combined with a disko layout for them. The host's disk-configuration.nix
# must declare both, e.g. a FAT `/boot/firmware` and an ext4 `/`.
#
# What `sd-image` set that still matters is repeated here; the rest (image
# build, first-boot partition growing) only applies to SD images.
{
  inputs,
  modulesPath,
  ...
}:
{
  imports = [
    inputs.disko.nixosModules.disko
    # sd-image imported this; kept so the package set doesn't change.
    (modulesPath + "/profiles/base.nix")
  ]
  ++ (with inputs.nixos-raspberrypi.nixosModules; [
    raspberry-pi-5.base
    usb-gadget-ethernet
  ]);

  # sd-image picks the generational "kernel" bootloader for the Pi 5; the
  # board module's own default is the deprecated "kernelboot". Keep "kernel",
  # which is what the SD-booted Pi 5s run today.
  boot.loader.raspberry-pi.bootloader = "kernel";

  # No sdImage packages for these hosts (see hosts/default.nix).

  # NVMe SSD firmware updates via LVFS (fwupdmgr refresh/get-updates/update).
  # Note: this does NOT update Pi bootloader/EEPROM firmware — that is handled
  # by nixos-raspberrypi. Only relevant here for the NVMe drive.
  services.fwupd.enable = true;

  # The EEPROM must try NVMe: BOOT_ORDER=0xf416 (NVMe, then SD, then USB).
  # Not managed here; see docs/pi5-nvme-boot.md.
}
