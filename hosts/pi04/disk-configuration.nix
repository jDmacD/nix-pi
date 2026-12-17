# pi04 boots from NVMe: lwh-hotapril's old 970 EVO Plus (replaces the 980 PRO,
# which goes to troi). Partitions are mounted by partlabel (disk-main-*), so
# the layout also works while the drive is in a USB enclosure for the install.
{
  disko.devices = {
    disk.main = {
      type = "disk";
      device = "/dev/disk/by-id/nvme-Samsung_SSD_970_EVO_Plus_1TB_S6P7NX0W240767L";
      content = {
        type = "gpt";
        partitions = {
          # The Pi 5 firmware reads the first FAT partition on a GPT disk.
          # 1 GiB, as in the SD image: it holds every kept generation's kernel
          # and initrd.
          firmware = {
            priority = 1;
            type = "EF00";
            size = "1G";
            content = {
              type = "filesystem";
              format = "vfat";
              extraArgs = [
                "-n"
                "FIRMWARE"
              ];
              mountpoint = "/boot/firmware";
              # As sd-image sets them: mounted on demand by the bootloader.
              mountOptions = [
                "noatime"
                "noauto"
                "x-systemd.automount"
                "x-systemd.idle-timeout=1min"
              ];
            };
          };
          root = {
            size = "100%";
            content = {
              type = "filesystem";
              format = "ext4";
              extraArgs = [
                "-L"
                "NIXOS"
              ];
              mountpoint = "/";
              mountOptions = [ "noatime" ];
            };
          };
        };
      };
    };
  };
}
