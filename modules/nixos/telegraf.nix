{
  config,
  inputs,
  ...
}:
# Host metrics from a native Telegraf (crann's telegraf-host) into the
# TimescaleDB `metrics` database, on every cluster Pi. It replaced the
# catalogue's Telegraf DaemonSet for host metrics and Hubble flows (2026-12);
# the cluster inputs (kubelet pod stats, CNPG/qBittorrent/Litestream pod
# exporters) moved to a Deployment there. The server also scrapes its own
# Litestream (k3s.nix).
#
# The password is the `telegraf` role's (catalogue: the `telegraf` secret in
# the timescaledb namespace), in hosts/telegraf.yaml, which every cluster Pi
# and jmacdonald can decrypt.
{
  imports = [ inputs.crann.modules.nixos.telegraf-host ];

  sops.secrets."telegraf/pgpassword".sopsFile = ../../hosts/telegraf.yaml;

  sops.templates."telegraf-pg.env" = {
    owner = "telegraf";
    content = ''
      PGPASSWORD=${config.sops.placeholder."telegraf/pgpassword"}
    '';
    restartUnits = [ "telegraf.service" ];
  };

  crann.telegraf-host = {
    enable = true;
    environmentFile = config.sops.templates."telegraf-pg.env".path;
    # The Pis' onboard NIC.
    interfaces = [ "end*" ];
    hubble.enable = true;
  };
}
