{ config, lib, pkgs, ntfyNotify, siteConfig, operatorPubkeyPath, ... }:

let
  # `siteConfig` is /etc/nixos/site.nix, shape:
  #   { acmeDomain = "home.dedyn.io"; acmeEmail = "you@example.com";
  #     tailnet = "example-tailnet.ts.net"; }
  site = siteConfig;
in

{
  imports = [
    ./hardware-configuration.nix
    ./storage.nix
    ./monitoring.nix
    ./tsidp.nix
    ./authelia.nix
    ./portainer-oauth.nix
    ./guest-dns.nix
    ../../modules/common.nix
    ../../modules/alerts.nix
    ../../modules/compose-update.nix
  ];

  # ============================================================
  # Secrets (agenix); recipients in secrets/secrets.nix.
  # ============================================================
  age.secrets = {
    restic-env.file = ../../secrets/restic.env.age;

    acme-credentials = {
      file = ../../secrets/acme-credentials.env.age;
      owner = "acme";
      group = "acme";
      mode = "0400";
    };

    # Root's SSH identity for restic SFTP to the Pi's `restic` user.
    main-root-sshkey = {
      file = ../../secrets/main-root-sshkey.age;
      path = "/root/.ssh/id_ed25519";
      mode = "0600";
    };

    tailscale-authkey.file = ../../secrets/tailscale-authkey.age;

    # operator's sudo password: one line, a SHA-512 crypt hash
    # (`mkpasswd -m sha-512`). agenix decrypts it before the users are
    # created, so it is applied on every activation.
    operator-password.file = ../../secrets/operator-password.age;
  };

  # Local ntfy container (compose port map).
  alerts.ntfy.url = "http://127.0.0.1:8085";
  alerts.smartd.enable = true;
  alerts.tailscaleHealthcheck.enable = true;

  # ============================================================
  # TLS: wildcard Let's Encrypt cert via deSEC DNS-01, written to
  # /var/lib/acme/${site.acmeDomain}/ and bind-mounted read-only into Caddy.
  # secrets/acme-credentials.env.age holds `DESEC_TOKEN=...`.
  # ============================================================
  # /etc/nixos/site.nix must be a real file on this host; auto-upgrade
  # evaluates the flake against it. Never manage it via environment.etc:
  # the `site` input then points at its own output and the flake stops evaluating.

  security.acme = {
    acceptTerms = true;
    defaults.email = site.acmeEmail;
  };
  security.acme.certs.${site.acmeDomain} = {
    domain = site.acmeDomain;
    extraDomainNames = [ "*.${site.acmeDomain}" ];
    dnsProvider = "desec";
    environmentFile = config.age.secrets.acme-credentials.path;
    group = "caddy-certs";
    reloadServices = [ "caddy-reload-certs.service" ];
  };

  # Shared by acme and the Caddy container; GID matches compose `group_add: ["2100"]`.
  users.groups.caddy-certs.gid = 2100;

  # Caddy reads certs only at startup, so restart it after each renewal:
  # `caddy` and `caddy-guest` (compose/guest.yml).
  systemd.services.caddy-reload-certs = {
    description = "Restart Caddy after ACME cert renewal";
    path = [ pkgs.docker ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "caddy-reload-certs" ''
        docker ps -q --filter name=^caddy | xargs docker restart
      '';
    };
  };

  # ============================================================
  # Boot
  # ============================================================
  # Bootloader, RAID, scrub and swap live in ./storage.nix.

  # Cross-compile aarch64 (Pi backup host) from this x86_64 machine
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  # ============================================================
  # Maintenance
  # ============================================================
  systemd.tmpfiles.rules = [
    "d /mnt/data/seafile 0750 operator users - -"
    "d /mnt/data/backups 0750 operator users - -"
    "d /mnt/data/music 0750 operator users - -"
    "d /mnt/data/music/library 0750 operator users - -"
    "d /mnt/data/music/downloads 0750 operator users - -"
    "d /mnt/data/music/incomplete 0750 operator users - -"
  ];

  # ============================================================
  # Networking
  # ============================================================
  networking.hostName = "homeserver";

  # ============================================================
  # Users
  # ============================================================
  users.users.operator = {
    isNormalUser = true;
    extraGroups = [ "wheel" "docker" ];
    # keys/operator.pub
    openssh.authorizedKeys.keyFiles = [ operatorPubkeyPath ];
    # sudo password (secrets/operator-password.age). SSH login stays
    # key-only; this is only for sudo and the iDRAC console. Without it
    # operator has no password and sudo can never succeed.
    # users.mutableUsers stays true (default): this only applies when the
    # account is created. On an existing host use `passwd`; see
    # hosts/main/README.md if `passwd -S operator` shows L.
    hashedPasswordFile = config.age.secrets.operator-password.path;
  };

  # ============================================================
  # Docker
  # ============================================================
  virtualisation.docker = {
    enable = true;
    # Docker data on the btrfs RAID 1 data array, not the OS array
    daemon.settings = {
      data-root = "/mnt/data/docker";
      # 10MB × 3 = 30MB max log per container.
      log-driver = "json-file";
      log-opts = {
        max-size = "10m";
        max-file = "3";
      };
    };
  };

  # Image tag changes from the repository, after the backup and the NixOS
  # upgrade (../../modules/compose-update.nix).
  composeUpdate = {
    host = "main";
    envFile = true;
    time = "05:30";
    after = [ "restic-backups-main.service" "nixos-upgrade.service" ];
  };

  # ============================================================
  # Tailscale
  # ============================================================
  # Exit node: approve it once in the admin console. Accepts backupserver's
  # route to the Sonos, for Home Assistant.
  services.tailscale = {
    useRoutingFeatures = "both";
    authKeyFile = config.age.secrets.tailscale-authkey.path;
    extraSetFlags = [ "--advertise-exit-node" "--accept-routes" ];
  };

  # ============================================================
  # Basic Packages
  # ============================================================
  # Baseline CLI tools come from modules/common.nix
  environment.systemPackages = with pkgs; [
    mdadm
    docker-compose
    restic
    pwgen       # needed to generate Seafile JWT_PRIVATE_KEY
  ];

  # ============================================================
  # Firewall
  # ============================================================
  # Tailscale's port and interface come from modules/common.nix.
  networking.firewall = {
    allowedTCPPorts = [
      22      # SSH
      53      # DNS (AdGuard Home)
      80      # HTTP  (Caddy)
      443     # HTTPS (Caddy)
    ];
    allowedUDPPorts = [ 53 ];   # DNS (AdGuard Home)
  };

  # ============================================================
  # DNS + ad-blocking (AdGuard Home)
  # Web UI on 127.0.0.1:3000 behind Caddy at `adguard.${DOMAIN}`;
  # DNS on 0.0.0.0:53. With mutableSettings the web UI owns state after
  # the first run.
  # ============================================================
  # ============================================================
  # Music library share for the Sonos (read-only SMB, guest)
  # ============================================================
  # The Sonos is on backupserver's LAN; backupserver forwards its LAN port 445
  # here over the tailnet (sonos-smb-forward in hosts/backup/configuration.nix).
  # The firewall keeps 445 closed on every other interface.
  services.samba = {
    enable = true;
    openFirewall = false;
    settings = {
      global = {
        "server min protocol" = "SMB2";
        "map to guest" = "Bad User";
        "hosts allow" = "100.64.0.0/10 127.0.0.1";
        "load printers" = "no";
      };
      music = {
        path = "/mnt/data/music/library";
        "read only" = "yes";
        "guest ok" = "yes";
        "force user" = "operator";
      };
    };
  };

  # Sonos events to Home Assistant: backupserver forwards the speaker's
  # callbacks here; tailscaled forwards tailnet port 1400 to the container
  # port published on 127.0.0.1 (compose/homeassistant.yml).
  systemd.services.sonos-events-tailnet = {
    description = "Forward tailnet port 1400 to Home Assistant";
    after = [ "tailscaled.service" ];
    wants = [ "tailscaled.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.tailscale}/bin/tailscale serve --bg --tcp 1400 tcp://127.0.0.1:1400";
    };
    unitConfig.OnFailure = [ "ntfy-infra-failure@sonos-events-tailnet.service" ];
  };

  services.adguardhome = {
    enable = true;
    openFirewall = false;     # firewall above already opens 53
    mutableSettings = true;
    host = "127.0.0.1";
    port = 3000;
    settings = {
      dns = {
        bind_hosts = [ "0.0.0.0" ];
        port = 53;
        # Quad9 primary, Cloudflare fallback, both over DoT.
        upstream_dns = [
          "tls://dns.quad9.net"
          "tls://1.1.1.1"
        ];
        # Plaintext resolvers used to bootstrap the DoT hostnames above.
        bootstrap_dns = [ "9.9.9.9" "1.1.1.1" ];
        enable_dnssec = true;
      };
      filtering = {
        protection_enabled = true;
        filtering_enabled = true;
      };
      # Blocklists are picked in the setup wizard.
      filters = [ ];
      # No own login: Caddy lets only Authelia's `admins` through, and the
      # web UI listens on 127.0.0.1 only.
      users = [ ];
    };
  };

  # ============================================================
  # Backups (restic → backupserver over SFTP/Tailscale)
  # Silent success ping + audible failure ping go to ntfy /home-backup.
  # ============================================================
  # RESTIC_REPOSITORY + RESTIC_PASSWORD come from secrets/restic.env.age.
  services.restic.backups.main = {
    environmentFile = config.age.secrets.restic-env.path;
    initialize = true;
    timerConfig = {
      OnCalendar = "03:00";
      Persistent = true;
      RandomizedDelaySec = "30m";
    };
    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 4"
      "--keep-monthly 6"
    ];
    paths = [
      "/mnt/data/docker/volumes"
      "/mnt/data/seafile"
      # DynamicUser services keep their state in /var/lib/private/<name>;
      # /var/lib/<name> is only a symlink, and restic stores a symlink as a
      # symlink, so back up the real path. After a restore systemd re-owns the
      # files to the service's dynamic UID on its next start.
      "/var/lib/private/AdGuardHome"
      # Authelia's users and sessions (hosts/main/authelia.nix).
      "/var/lib/authelia-main"
      # tsidp's node identity, OIDC signing key and registered clients
      # (hosts/main/tsidp.nix). Without it a rebuild needs a new auth key and
      # every app's OIDC client re-registered.
      "/var/lib/private/tsidp"
    ];
    exclude = [
      "/mnt/data/docker/volumes/**/*.tmp"
      "/mnt/data/docker/volumes/**/*.log"
      "/var/lib/private/tsidp/tailscaled.log*.txt"
    ];
    extraBackupArgs = [ "--compression" "max" ];
    # backupCleanupCommand runs as ExecStopPost, i.e. after failures too;
    # only ping "Backup OK" when the unit actually succeeded (failures get
    # their own alert via OnFailure).
    backupCleanupCommand = ''
      if [ "$SERVICE_RESULT" = success ]; then
        ${ntfyNotify} home-backup 1 'Backup OK' 'Snapshot completed'
      fi
    '';
  };

  # Pin the Pi's SSH host key so restic's SFTP connection (a non-interactive
  # root job) doesn't stop at the unknown-host prompt. The pattern covers the
  # MagicDNS name in RESTIC_REPOSITORY without putting the tailnet in git.
  # Re-pin after reflashing the Pi's OS SSD.
  programs.ssh.knownHosts.backupserver = {
    hostNames = [ "backupserver" "backupserver.*.ts.net" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID7h56XYOyD0T5ZcgOeu4KkJcie9+4zgL9HEaMDYeh0Z";
  };

  # Failure notifier from modules/alerts.nix.
  systemd.services.restic-backups-main.unitConfig.OnFailure =
    [ "ntfy-backup-failure@restic-backups-main.service" ];

  # Monthly deep check: reads and verifies a 10% sample of pack data over
  # SFTP, covering the whole repo statistically over ~10 months.
  systemd.services.restic-check-deep = {
    description = "Deep restic repository check (--read-data-subset=10%)";
    path = [ pkgs.restic pkgs.openssh ];
    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.age.secrets.restic-env.path;
      ExecStart = "${pkgs.restic}/bin/restic check --retry-lock 1h --read-data-subset=10%";
      ExecStartPost = "${ntfyNotify} home-backup 1 'Backup check OK' 'Monthly deep restic check passed (10% subset)'";
      Nice = 19;
      IOSchedulingClass = "idle";
    };
    unitConfig.OnFailure = [ "ntfy-backup-failure@restic-check-deep.service" ];
  };
  systemd.timers.restic-check-deep = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-01 12:00";
      Persistent = true;
    };
  };

  # ============================================================
  # Automatic Upgrades
  # ============================================================
  system.autoUpgrade = {
    enable = true;
    allowReboot = false;
    dates = "04:30";
    flake = "github:StefVdHaute/homeserver-config#main";
    flags = [ "-L" ];
  };

  # Upgrade only after the restic job succeeds.
  systemd.services.nixos-upgrade = {
    after = [ "restic-backups-main.service" ];
    requires = [ "restic-backups-main.service" ];
  };

  system.stateVersion = "26.05";
}
