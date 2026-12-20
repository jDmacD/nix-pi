# nix-pi

NixOS flake for a fleet of Raspberry Pi hosts (a homelab / k3s cluster), built
with [flake-parts](https://flake.parts) and
[nixos-raspberrypi](https://github.com/nvmd/nixos-raspberrypi).

## Layout

```
flake.nix                     # inputs + flake-parts mkFlake entrypoint
deploy.nix                    # deploy-rs nodes + flake checks
hosts/
  default.nix                 # mkHost helper, host list, sdImage packages
  piNN/configuration.nix      # per-host module (imports a profile)
  piNN/disk-configuration.nix # disko layout (Pi 5 / NVMe hosts only)
  uconsole/configuration.nix  # ClockworkPi uConsole (non-cluster; nixos-uconsole)
modules/nixos/
  default.nix                 # shared module aggregator; stateVersion default
  rpi-common.nix              # boot/kernel/packages common to all Pis
  host-shared.nix             # nix settings, timezone, fwupd, zram
  locale.nix                  # locale / keymap
  ssh.nix                     # openssh
  users.nix                   # user accounts + authorized keys
  sops.nix                    # sops-nix module + default secrets file
  k3s.nix                     # fleet wiring for crann's k3s module (role by hostname)
  profiles/pi4.nix            # module set for Raspberry Pi 4 hosts
  profiles/pi5.nix            # module set for Raspberry Pi 5 hosts (+ disko)
  profiles/pi5-nvme.nix       # Pi 5 hosts that boot from NVMe (no sd-image)
  profiles/cm4.nix            # module set for CM4 hosts (tpiNN) (+ disko)
hosts/
  secrets.yaml                # sops-encrypted fleet secrets (k3s token, ...)
.sops.yaml                    # sops recipient keys + creation rules
```

`default.nix` imports `rpi-common`, `host-shared`, `locale`, `ssh`, `sops`, and
`k3s`, so every cluster host picks them up automatically. Non-cluster hosts
(the uConsole) don't import this aggregator at all — that's how they skip k3s.

## How hosts are declared

flake-parts has **no built-in NixOS host abstraction**, so `hosts/default.nix`
populates the standard `flake.nixosConfigurations` output directly. Each host is
built with `inputs.nixos-raspberrypi.lib.nixosSystem` (not `nixpkgs.lib.nixosSystem`)
— that wrapper injects the `nixos-raspberrypi` module argument and the required
RPi overlays. Building a Pi host with plain `nixpkgs.lib.nixosSystem` fails with
`error: attribute 'nixos-raspberrypi' missing`.

A `mkHost` helper removes the per-host boilerplate: it threads `inputs` through
`specialArgs`, imports `../modules/nixos`, and derives `networking.hostName` from
the attribute name. The host list is **explicit** (no `readDir` auto-discovery,
by preference).

### Adding a host

1. Create `hosts/piNN/configuration.nix` importing the right profile
   (`profiles/pi4.nix` or `profiles/pi5.nix`), plus `./disk-configuration.nix`
   for NVMe/Pi 5 hosts.
2. Add one line to `hosts/default.nix`: `piNN = mkHost "piNN";`.
3. The host automatically gets a `.#piNN-sdImage` package (unless it boots from
   NVMe via `profiles/pi5-nvme.nix`).

## Profiles

- **pi4** — `raspberry-pi-4.base`, `sd-image`, `usb-gadget-ethernet`.
- **pi5** — `raspberry-pi-5.base`, `sd-image`, `usb-gadget-ethernet`, plus
  `disko`. Pi 5 hosts declare an NVMe layout in their own
  `disk-configuration.nix`. Leave out `raspberry-pi-5.page-size-16k`: it
  overlays jemalloc globally and forces ~95 source builds on worf per update
  (see the comment in `profiles/pi5.nix`).
- **pi5-nvme** — `pi5` without `sd-image`, for Pi 5 hosts that boot from NVMe
  (pi04 from 2026-12). The host's `disk-configuration.nix` declares `/` and
  `/boot/firmware`; it gets no `*-sdImage` package. Needs `BOOT_ORDER=0xf416`
  in the EEPROM. Swap procedure: `docs/pi5-nvme-boot.md`.
- **cm4** — `raspberry-pi-4.base`, `sd-image`, `usb-gadget-ethernet`, plus
  `disko`. Used by the `tpiNN` (Turing Pi CM4) hosts, which declare their own
  `disk-configuration.nix`.

`sd-image` owns the SD-card filesystem layout — do **not** also declare
`fileSystems` for `/` and `/boot/firmware`, they conflict.

## Non-cluster hosts (uConsole)

Not every host is a k3s Pi. The **uConsole** (ClockworkPi handheld, CM4) is the
worked example — see `hosts/uconsole/README.md`. Key differences from a fleet
Pi:

- Its hardware support comes from the `nixos-uconsole` input (uConsole kernel,
  `config.txt`, CM module), which layers on the **stock** `nixos-raspberrypi` —
  no fork, no input conflict. It follows nix-pi's `nixpkgs` (unstable, 26.11pre)
  through a dedicated `nixos-raspberrypi-uconsole` input on `main`, so the
  fleet's `nixos-raspberrypi` (26.05) pin is untouched. Its kernel is pinned to
  6.12.87 (`pkgs.linuxAndFirmware.v6_12_87`), where all uConsole patches apply.
  It also runs a niri/noctalia desktop with home-manager (`desktop.nix`,
  `home.nix`).
- It **does not** use `mkHost`. It is built in `hosts/default.nix` with
  `nixos-uconsole.lib.mkUConsoleSystem { variant = "cm4"; ... }`, which pulls in
  the uConsole hardware modules and wraps `nixos-raspberrypi.lib.nixosSystem`.
  nix-pi's `inputs` are threaded through `specialArgs` so the shared modules the
  host imports still resolve (e.g. `inputs.sops-nix`).
- It is **not** a cluster node, so it never imports `modules/nixos` (the
  k3s/rpi-common aggregator). Instead its `configuration.nix` cherry-picks just
  the shared modules it wants (`users`, `locale`, `sops`) and takes the rest of
  the system baseline from `mkUConsoleSystem`'s own `base` module. That upstream
  `base` enables password/root SSH, so the host re-asserts nix-pi's key-only,
  no-root SSH policy with `lib.mkForce`.
- It is a normal deploy-rs node (`uconsole.lan`, over Wi-Fi; no USB gadget
  networking, since its USB-C port is power-only) and gets a
  `.#uconsole-sdImage` package for initial provisioning.

## k3s cluster

`modules/nixos/k3s.nix` is imported by **every** host (via `default.nix`). It is
a thin wrapper around crann's `k3s` module (`inputs.crann.modules.nixos.k3s`,
options under `crann.k3s.*`), and picks the k3s role from the hostname:

- `pi05` → `server` (control plane; moved from `tpi01` on 2026-11-03). Gets the server-only flags via
  `crann.k3s.extraFlags`: no traefik, no servicelb, `--flannel-backend=none`,
  `--disable-network-policy`, `--disable-kube-proxy` (networking is handed to
  Cilium), a `--tls-san` for `pi05.lan`, and kube-/system-reserved for the
  control plane's own CPU and memory. It also runs `k3s-datastore-backup`
  nightly (03:30 + up to 15 min): `VACUUM INTO` of `state.db` plus the server
  directory without `db/`, kept 7 deep in `/var/backups/k3s` (NVMe) and
  `/srv/k3s-backups` (SD card). Litestream replicates `state.db` continuously
  to Hetzner (`s3://jtec/litestream/k3s`); k3s opens it through kine's
  `litestream://` driver, which leaves WAL checkpoints to Litestream. Its S3
  key is in `hosts/pi05/secrets.yaml` (pi05 and jmacdonald only). Restore
  steps are in the module's comments.
- **every other host** → `agent`, joining `https://pi05.lan:6443`. blueprint's picard and lwh-hotapril
  set the same address in their own `crann.k3s.serverAddr`.

To move/duplicate the control plane, change the `serverHost` binding (or make
`isServer` a list membership test) — that is the single source of truth. A
second server also needs the etcd ports (2379/2380) opened and `--cluster-init`
on the first node.

Both roles read the **same** join token from sops (`k3s/token`), so the cluster
token is deterministic across the fleet — a bare server would otherwise generate
a random token the agents can't match.

crann's module provides the rest: `--node-name` (so nodes register under their
real hostname, not the nixos-rpi bootstrapper's), kubelet's
`memory.available<100Mi` hard eviction threshold (`crann.k3s.evictionHard`;
k3s's own flag drops it), the firewall settings, and the Ceph support
(`/lib/modules` bind-mount, `programs.nbd`, `lvm2`).

**The k3s version comes from crann**, not from this flake's `nixpkgs`: crann
pins it through [nixpkgs-multiverse](https://github.com/fzakaria/nixpkgs-multiverse)
via `crann.k3s.version`. To move the fleet to another k3s release, set
`crann.k3s.version` here (the version must be in multiverse's index; update
crann's `multiverse` input if it is too new), or bump crann's default and run
`nix flake update crann`. A `nix flake update nixpkgs` no longer changes k3s.

## Secrets (sops-nix)

Fleet secrets live in `hosts/secrets.yaml`, encrypted with `sops` to the age
keys declared in `.sops.yaml`. `modules/nixos/sops.nix` wires in `sops-nix` and
sets that file as the default. Secrets are consumed via
`config.sops.secrets."<name>".path` (e.g. the k3s token).

After adding/removing a host key in `.sops.yaml`, re-key the file so its
recipients match:

```
export SOPS_AGE_KEY_FILE=~/.config/sops/age/keys.txt
nix-shell -p sops --run "sops updatekeys hosts/secrets.yaml"
```

## Deploying (deploy-rs)

`deploy.nix` is a flake-parts module that maps every `flake.nixosConfigurations`
host into a `flake.deploy.nodes.<host>` entry, so the whole fleet is deployable
with [deploy-rs](https://github.com/serokell/deploy-rs). It also exposes
`flake.checks.<system>` (the schema/activation checks from
`deploy-rs.lib.<system>.deployChecks`), so `nix flake check` validates the deploy
config.

Node conventions (set once at the top of `deploy.nix`, inherited by all nodes):

- `hostname` is `<host>.lan` (the local domain).
- `sshUser = "jmacdonald"` — root SSH login is disabled (`ssh.nix`), so deploy
  logs in as the normal user and escalates via passwordless sudo
  (`security.sudo.wheelNeedsPassword = false` in `users.nix`); `user = "root"`
  runs the activation.
- `fastConnection = true` — LAN hosts, so the closure is copied directly.
- Activation packages are `aarch64-linux`, so deploying (and the checks) needs
  an aarch64 machine, a remote builder, or binfmt emulation — same as the SD
  images.

```
deploy .#pi04          # deploy one host
deploy .               # deploy the whole fleet
deploy .#pi04 --dry-activate
```

The `deploy-rs` CLI is in the devShell (`shell.nix`).

## Building images

Each host's SD image is exposed as a package:

```
nix build .#piNN-sdImage
```

Images are **aarch64** builds and only appear under the `aarch64-linux` package
set. On an x86_64 machine build them via a remote aarch64 builder or with
`boot.binfmt.emulatedSystems = [ "aarch64-linux" ];` enabled.

## Common commands

```
nix flake check          # evaluate all configs (add --all-systems for aarch64)
nix build                # build every host's system closure (packages.default)
nix build .#piNN-sdImage # build a host's SD image
nix fmt                  # format (nixfmt-tree)
```

`packages.default` (aarch64 only) is a `linkFarm` of every host's
`system.build.toplevel`, so a bare `nix build` confirms the whole fleet builds
without producing full SD images.

## Conventions

- `system.stateVersion` is a `mkDefault "25.05"` in `modules/nixos/default.nix`;
  override per host only when a machine genuinely differs.
- Keep board/module-set differences in `modules/nixos/profiles/`, machine-unique
  settings in `hosts/piNN/configuration.nix`, and truly shared config in
  `modules/nixos/rpi-common.nix`.
- Inputs: `nixpkgs` (unstable), `flake-parts`, `nixos-raspberrypi`, `disko`,
  `sops-nix`, `deploy-rs`, `crann` (k3s module), and the uConsole-only
  `nixos-uconsole`.
