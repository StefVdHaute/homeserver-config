# Shared operator-alert plumbing: ntfy helper, smartd wiring, templated
# failure notifiers, driven by options under `alerts.*`.
#
# Exposes `ntfyNotify` as a module arg for host configs' own hooks
# (restic backupCleanupCommand, etc.).

{ config, lib, pkgs, ... }:

let
  cfg = config.alerts;

  hasUrl     = cfg.ntfy.url     != null;
  hasUrlFile = cfg.ntfy.urlFile != null;

  # One empty file per sent message, named by the hash of the message.
  stampDir = "/run/ntfy-notify";
  dedupMinutes = 360;

  # `ntfyNotify <topic> <priority> <title> <message>`
  # The base URL is the `url` literal or read from `urlFile` at run time;
  # `tr -d '\n'` strips the file's trailing newline, which curl rejects.
  # A message identical to one sent in the last `dedupMinutes` is logged, not
  # sent: a restart loop or a periodic check then alerts once per window.
  ntfyNotifyPkg = pkgs.writeShellApplication {
    name = "ntfy-notify";
    runtimeInputs = [ pkgs.curl pkgs.coreutils pkgs.findutils ];
    text = ''
      topic="$1"; priority="$2"; title="$3"; message="$4"
      stamp="${stampDir}/$(printf '%s\0%s\0%s' "$topic" "$title" "$message" | sha256sum | cut -d' ' -f1)"
      if [ -n "$(find "$stamp" -mmin -${toString dedupMinutes} 2>/dev/null)" ]; then
        echo "ntfy-notify: duplicate within ${toString dedupMinutes} min, not sent: $topic: $title: $message" >&2
        exit 0
      fi
      ${if hasUrl
        then ''base="${cfg.ntfy.url}"''
        else ''base="$(tr -d '\n' < ${toString cfg.ntfy.urlFile})"''
      }
      curl -fsS \
        --connect-timeout 5 --max-time 10 \
        -H "Priority: $priority" \
        -H "Title: $title" \
        -d "$message" \
        "$base/$topic" >/dev/null
      touch "$stamp" || echo "ntfy-notify: cannot write $stamp" >&2
    '';
  };
  ntfyNotify = "${ntfyNotifyPkg}/bin/ntfy-notify";
in

{
  options.alerts = {
    ntfy = {
      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "http://127.0.0.1:8085";
        description = ''
          Base URL of the ntfy server as a Nix-time literal. Use this when
          the URL is stable and not site-dependent (e.g. a localhost port
          mapping). Mutually exclusive with `urlFile`.
        '';
      };
      urlFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        example = "/etc/ntfy/url";
        description = ''
          Path to a one-line file (operator-managed, outside Nix) holding
          the ntfy base URL. Use this when the URL is site-dependent (e.g.
          a tailnet hostname that shouldn't live in git). Mutually exclusive
          with `url`.
        '';
      };
    };

    smartd = {
      enable = lib.mkEnableOption "SMART monitoring with ntfy alerts";
      useDSat = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Pass `-d sat` to smartd. Required for most USB-SATA bridges so
          SMART commands are forwarded to the underlying SATA disk.
        '';
      };
      devices = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "/dev/disk/by-id/usb-Vendor_Model_Serial-0:0" ];
        description = ''
          Explicit devices to monitor (stable by-id paths recommended).
          When non-empty, DEVICESCAN is disabled. Required together with
          useDSat: `DEVICESCAN -d sat` scans zero devices, because sat is
          a pass-through protocol rather than a scannable device class.
        '';
      };
    };

    tailscaleHealthcheck = {
      enable = lib.mkEnableOption ''
        Active Tailscale connectivity healthcheck (complements the
        OnFailure hook on tailscaled.service, which only catches daemon
        crashes — this timer catches "daemon up but tailnet unreachable /
        not authed / rekey stuck").
      '';
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = (hasUrl || hasUrlFile) && !(hasUrl && hasUrlFile);
          message = "alerts.ntfy requires exactly one of `url` or `urlFile` to be set.";
        }
      ];

      # Expose the helper to host configs for inline use.
      _module.args.ntfyNotify = ntfyNotify;

      # World-writable: the helper also runs as non-root users.
      systemd.tmpfiles.rules = [ "d ${stampDir} 1777 root root 1d" ];

      # Templated failure notifiers; each host wires `OnFailure` → the one
      # it needs.
      systemd.services."ntfy-backup-failure@" = {
        description = "Notify ntfy of failed backup unit %i";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${ntfyNotify} home-backup 3 'Backup FAILED' 'unit %i failed — run journalctl -u %i for details'";
        };
      };

      systemd.services."ntfy-infra-failure@" = {
        description = "Notify ntfy of failed infra unit %i";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${ntfyNotify} home-infra 4 'Host alert' 'unit %i failed on ${config.networking.hostName} — run journalctl -u %i for details'";
        };
      };
    }

    (lib.mkIf cfg.smartd.enable (
      let
        smartdNtfy = pkgs.writeShellApplication {
          name = "smartd-ntfy";
          text = ''
            exec ${ntfyNotify} home-smart 4 \
              "SMART alert: ${config.networking.hostName} — $SMARTD_DEVICE" \
              "$SMARTD_MESSAGE"
          '';
        };
      in {
        services.smartd = {
          enable = true;
          autodetect = cfg.smartd.devices == [ ];
          devices = map (d: { device = d; }) cfg.smartd.devices;
          defaults.monitored = "-a${lib.optionalString cfg.smartd.useDSat " -d sat"} -o on -s (S/../.././02|L/../../6/03) -M exec ${smartdNtfy}/bin/smartd-ntfy";
        };
      }
    ))

    (lib.mkIf cfg.tailscaleHealthcheck.enable (
      let
        tailscaleHealthcheck = pkgs.writeShellApplication {
          name = "tailscale-healthcheck";
          runtimeInputs = [ pkgs.tailscale pkgs.jq ];
          # A short loss of the control server connection sets Self.Online
          # to false; only a state that lasts past the recheck is reported.
          # The unit exits 0 after it notifies, so OnFailure fires only when
          # the script itself fails.
          text = ''
            check() {
              status=$(tailscale status --json)
              backend=$(echo "$status" | jq -r .BackendState)
              online=$(echo "$status" | jq -r .Self.Online)
              [ "$backend" = "Running" ] && [ "$online" = "true" ]
            }
            check && exit 0
            sleep 180
            check && exit 0
            ${ntfyNotify} home-infra 4 \
              "Tailscale unhealthy on ${config.networking.hostName}" \
              "BackendState=$backend Self.Online=$online (for 3+ min)"
          '';
        };
      in {
      systemd.services.tailscale-healthcheck = {
        description = "Verify Tailscale connectivity (BackendState + Self.Online)";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${tailscaleHealthcheck}/bin/tailscale-healthcheck";
        };
        # Catches the script failing before it reaches ntfyNotify.
        unitConfig.OnFailure = [ "ntfy-infra-failure@tailscale-healthcheck.service" ];
      };
      systemd.timers.tailscale-healthcheck = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "5m";           # let tailscale settle after boot
          OnUnitActiveSec = "15m";
          Persistent = false;
        };
      };
    }))
  ];
}
