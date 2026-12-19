# Pi 5: boot from NVMe instead of the SD card

pi04 and pi05 boot from SD today, with only `/var` on a 980 PRO. Both 980 PROs go
to troi (see the vault's `pi-fleet-replacement`, "NVMe allocation"), and each Pi
gets a 970 EVO Plus that holds the whole system:

| Host | New drive | Serial | When |
|---|---|---|---|
| pi04 | 970 EVO Plus (lwh-hotapril's old install, in a USB enclosure) | S6P7NX0W240767L | first |
| pi05 | 970 EVO Plus (picard's root) | S4EWNX0R504523F | after picard retires |

A host moves by switching it to `profiles/pi5-nvme.nix` and giving it a
`disk-configuration.nix` with `/boot/firmware` (FAT, 1 GiB) and `/` (ext4) on the
new drive, as `hosts/pi04` does. Partitions mount by partlabel (`disk-main-*`),
so the same layout works while the drive is in a USB enclosure.

## EEPROM

Both Pis shipped with `BOOT_ORDER=0xf41` (SD, then USB) and a 2024-02-16
bootloader, so the firmware never tries NVMe. Set `0xf416`. The digits are read
from the right: `6` NVMe, then `1` SD, then `4` USB, then `f` start again. An SD
card left in, or put back, is only tried if NVMe fails, so SD stays the rescue
path.

`rpi-eeprom-config --apply` stages the newest bootloader image from
`raspberrypi-eeprom` with the given config, so it updates the bootloader and
sets the boot order in one go. The flash happens on the next reboot.

```bash
# On the Pi.
nix-shell -p raspberrypi-eeprom --run '
  sudo rpi-eeprom-config > /tmp/boot.conf
  sed -i "s/^BOOT_ORDER=.*/BOOT_ORDER=0xf416/" /tmp/boot.conf
  sudo env BOOTFS=/boot/firmware rpi-eeprom-config --apply /tmp/boot.conf'
sudo reboot
# Afterwards: confirm, and remove the staged update files from /boot/firmware.
nix-shell -p raspberrypi-eeprom --run '
  sudo rpi-eeprom-config | grep BOOT_ORDER
  sudo env BOOTFS=/boot/firmware rpi-eeprom-update        # bootloader version
  sudo env BOOTFS=/boot/firmware rpi-eeprom-update -r'
```

This can be done before the drive swap: with no bootable NVMe the Pi falls back
to the SD card.

## Install and swap (per host)

Per-host state on the SD root that must move with the host:

- `/etc/ssh/ssh_host_*`: sops-nix decrypts `hosts/secrets.yaml` (k3s token)
  with the ed25519 host key. A new key means no token, and new SSH host keys.
- `/etc/rancher/node/password`: the k3s node password. A new one makes the
  server reject the node (`NodePasswordValidationFailed`).
- `/etc/machine-id`: keeps the journal continuous.
- `/var`: k3s, containerd, local-path PVCs (pi04: the CNPG replica), `/var/lib/nixos`.

Steps, on the Pi itself (native aarch64, no cross-install):

1. Build and push the host's closure first (worf / cache), from a ref that
   includes anything the host is running from an unmerged branch (pi04: nix-pi
   #12's stock kernel, unless it has merged or been dropped).
2. Plug the new drive in over USB. Find it by serial (`lsblk -o NAME,SERIAL,TRAN`).
   **Check the serial**: the 980 PRO in the M.2 slot holds the live `/var`.
3. Partition, format and install:
   ```bash
   sudo nix run github:nix-community/disko/latest#disko-install -- \
     --flake github:jDmacD/nix-pi/<ref>#pi04 --disk main /dev/sdX
   ```
   (`--disk main` overrides the by-id path, which only exists once the drive
   is on PCIe.)
   disko-install's "failed to decrypt secrets.yaml" is expected: the new root
   has no host key yet (step 6 copies it).
4. Mount the new root (`/dev/disk/by-partlabel/disk-main-root` → `/mnt`) and
   copy `/var` **while the node still runs**, so the outage only needs a short
   final pass. Skip the pods' volume mounts; the final pass takes what's left:
   ```bash
   sudo rsync -aHAX --numeric-ids -x --exclude=/lib/kubelet/pods/ /var/ /mnt/var/
   ```
   pi04 (2026-12-19): 138 GB, 1.24 M files in 11 min over USB 3; a second pass
   took 2 min (mostly the file scan). rsync exits 23 on `failed to set times on
   "/mnt/var/empty"`: NixOS makes `/var/empty` immutable, so that's harmless.
5. Drain the node (`kubectl drain pi04 --ignore-daemonsets --delete-emptydir-data`;
   for CNPG, switch a primary off the node first, see the catalogue's CNPG
   notes), then stop k3s: `sudo systemctl stop k3s`. **Rook moves a mon away
   after 10 min down** (pi04's `mon-e` became `mon-f` on tpi02 on 2026-12-19
   after a 22 min outage). Harmless, but have the drive swap ready before the
   drain if the mon should stay.
6. Final copy, and the host identity. The SSH keys go in `/mnt/etc/ssh/`, not
   `/mnt/etc/` (a single `cp` of keys and machine-id into `/mnt/etc/` put the
   keys in the wrong place on pi04). Verify with `cmp`:
   ```bash
   sudo rsync -aHAX --numeric-ids -x --delete /var/ /mnt/var/
   sudo mkdir -p /mnt/etc/ssh /mnt/etc/rancher
   sudo cp -a /etc/ssh/ssh_host_* /mnt/etc/ssh/
   sudo cp -a /etc/machine-id /mnt/etc/
   sudo cp -a /etc/rancher/node /mnt/etc/rancher/
   sudo cmp /etc/ssh/ssh_host_ed25519_key /mnt/etc/ssh/ssh_host_ed25519_key &&
     sudo cmp /etc/rancher/node/password /mnt/etc/rancher/node/password &&
     cmp /etc/machine-id /mnt/etc/machine-id && echo identity-ok
   sudo umount /mnt
   ```
7. Power off. Put the new drive in the M.2 slot (980 PRO out), take the SD card
   out (keep it, labelled). Power on.
8. Check: `findmnt /` (nvme0n1p2), `findmnt /boot/firmware` after `ls` on it,
   `systemctl status k3s`, node Ready, `kubectl uncordon pi04`.

**Rollback:** 980 PRO back in the M.2 slot, SD card back in. With NVMe still
first in `BOOT_ORDER`, the 980 PRO has no firmware partition, so the Pi falls
through to SD and boots as before. Deploy the host from `main` of the time it
was swapped (on `profiles/pi5.nix`).
