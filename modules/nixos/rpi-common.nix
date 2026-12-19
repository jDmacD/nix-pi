{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
{

  imports = [

  ];

  boot = {
    loader.generic-extlinux-compatible.configurationLimit = 2;
    kernelModules = [ "rbd" ];
    kernelParams = [
      "cgroup_enable=cpuset"
      "cgroup_memory=1"
      "cgroup_enable=memory"
    ];
  };

  environment.systemPackages = with pkgs; [
    raspberrypi-eeprom
    git
  ];
}
