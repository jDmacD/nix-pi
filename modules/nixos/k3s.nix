{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
# Fleet wiring for crann's k3s module (inputs.crann.modules.nixos.k3s), which
# owns the firewall holes, Ceph prerequisites, kubelet eviction thresholds and
# the k3s package (pinned through nixpkgs-multiverse by crann.k3s.version).
# `pi05` is the control-plane server; every other host joins it as an agent.
# It moved from tpi01 on 2026-11-03: tpi01's QLC SSD (shared with a Ceph OSD)
# averaged ~34 ms per write and stalled kine compaction; pi05's NVMe ~4 ms.
# The role — and the server-only flags — are selected from the hostname, so
# this module can be imported unconditionally for all hosts (see
# ../nixos/default.nix).
let
  serverHost = "pi05";
  isServer = config.networking.hostName == serverHost;
in
{
  imports = [ inputs.crann.modules.nixos.k3s ];

  # Cluster join token, shared by the server (as its bootstrap token) and every
  # agent. Managed with sops so the value is identical across the fleet — a bare
  # server would otherwise generate a random token the agents can't match.
  sops.secrets."k3s/token".owner = "root";

  crann.k3s = {
    enable = true;
    role = if isServer then "server" else "agent";
    serverAddr = "https://${serverHost}.lan:6443";
    tokenFile = config.sops.secrets."k3s/token".path;
    # Spegel: nodes share image layers over the LAN instead of each pulling
    # through the mesh. Every node needs the mirror entries; the server also gets
    # --embedded-registry. Must match blueprint's picard and lwh-hotapril.
    embeddedRegistry.enable = true;
    extraFlags =
      if isServer then
        [
          "--disable=traefik"
          "--write-kubeconfig-mode=644"
          "--flannel-backend=none"
          "--disable-network-policy"
          "--disable-kube-proxy"
          "--disable=servicelb"
          "--tls-san ${serverHost}.lan"
          # The control plane runs inside the k3s process, outside any pod, so
          # the scheduler can't see it. Measured 2026-10-26: k3s-server ~2.4Gi
          # anon memory and ~560m CPU on tpi01, a CM4 (node used 68% of memory while
          # pod requests were 41%). Reserve it so allocatable reflects what's
          # left. Pods' cgroup is capped at allocatable (enforce: pods).
          "--kubelet-arg=kube-reserved=cpu=600m,memory=2816Mi"
          "--kubelet-arg=system-reserved=cpu=100m,memory=256Mi"
        ]
      else
        [ ];
  };

  # Nightly snapshot of the server's SQLite/kine datastore. `VACUUM INTO` takes
  # a consistent copy while k3s keeps writing (14 s on tpi01's QLC SSD). The
  # server directory without `db/` (token, tls, cred) goes alongside, which is
  # what a restore onto a new server needs to keep every node's certificates.
  # Two copies: /var/backups/k3s on the NVMe, and /srv/k3s-backups on the SD
  # card, so one dead device doesn't take both. Seven of each are kept.
  # Restore: stop k3s, replace db/state.db (delete -wal/-shm), start k3s.
  systemd.services.k3s-datastore-backup = lib.mkIf isServer {
    description = "Snapshot the k3s SQLite datastore";
    after = [ "k3s.service" ];
    path = [
      pkgs.sqlite
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnutar
      pkgs.gzip
    ];
    serviceConfig = {
      Type = "oneshot";
      Nice = 10;
      IOSchedulingClass = "idle";
      UMask = "0077";
    };
    script = ''
      set -euo pipefail
      server=/var/lib/rancher/k3s/server
      primary=/var/backups/k3s
      secondary=/srv/k3s-backups
      ts=$(date -u +%Y%m%dT%H%M%SZ)
      mkdir -p "$primary" "$secondary"

      tmp="$primary/.state-$ts.db"
      trap 'rm -f "$tmp"' EXIT
      sqlite3 "$server/db/state.db" "VACUUM INTO '$tmp'"
      check=$(sqlite3 "$tmp" 'PRAGMA integrity_check')
      if [ "$check" != ok ]; then
        echo "integrity_check failed: $check" >&2
        exit 1
      fi
      gzip -c "$tmp" > "$primary/state-$ts.db.gz"
      tar -czf "$primary/server-nodb-$ts.tar.gz" -C "$server" --exclude=./db .
      cp "$primary/state-$ts.db.gz" "$primary/server-nodb-$ts.tar.gz" "$secondary/"

      for dir in "$primary" "$secondary"; do
        for prefix in state server-nodb; do
          ls -1t "$dir/$prefix"-*.gz | tail -n +8 | xargs -r rm -f --
        done
      done
      ls -l "$primary"
    '';
  };

  systemd.timers.k3s-datastore-backup = lib.mkIf isServer {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 03:30:00";
      RandomizedDelaySec = "15m";
      Persistent = true;
    };
  };
}
