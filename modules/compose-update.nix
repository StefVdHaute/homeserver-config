# Applies image tag changes from the repository to the running Compose stacks
# of this host, driven by options under `composeUpdate.*`.
#
# WUD on main sends each minor or patch update to
# .github/workflows/wud-update.yml, which commits the new tag. Once a day this
# job pulls the clone and runs `pull` and `up -d` for each Compose file of the
# host where an `image:` line changed since the last applied commit.
# A new Compose file and a change to other lines stay manual.
#
# The last applied commit is in /var/lib/compose-update/applied. A failed run
# leaves it unchanged, so the next run tries again.

{ config, lib, pkgs, ntfyNotify, ... }:

let
  cfg = config.composeUpdate;

  composeUpdate = pkgs.writeShellApplication {
    name = "compose-update";
    runtimeInputs = [ pkgs.git config.virtualisation.docker.package ];
    text = ''
      cd /home/operator/server_config
      git pull --ff-only
      new=$(git rev-parse HEAD)
      applied="$STATE_DIRECTORY/applied"
      old=$(cat "$applied" 2>/dev/null || echo "$new")

      cd hosts/${cfg.host}
      changed=$(git diff --relative --name-only --diff-filter=M \
        -G'^[[:space:]]*image:' "$old" "$new" -- 'compose/*.yml')
      for file in $changed; do
        docker compose ${lib.optionalString cfg.envFile "--env-file .env "}-f "$file" pull --ignore-buildable
        docker compose ${lib.optionalString cfg.envFile "--env-file .env "}-f "$file" up -d
      done
      echo "$new" > "$applied"

      if [ -n "$changed" ]; then
        ${ntfyNotify} home-updates 2 'Containers updated' "''${changed//$'\n'/, }" ||
          echo "The ntfy message failed" >&2
      fi
    '';
  };
in

{
  options.composeUpdate = {
    host = lib.mkOption {
      type = lib.types.str;
      example = "main";
      description = "Directory under hosts/ that holds this host's compose/.";
    };
    envFile = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Pass hosts/<host>/.env to Compose.";
    };
    time = lib.mkOption {
      type = lib.types.str;
      example = "05:30";
      description = "OnCalendar time of the daily run.";
    };
    after = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Units of the nightly chain that must finish first.";
    };
  };

  config = {
    systemd.services.compose-update = {
      description = "Apply image tag changes from the repository to Compose";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" "docker.service" ] ++ cfg.after;
      serviceConfig = {
        Type = "oneshot";
        User = "operator";
        StateDirectory = "compose-update";
        ExecStart = "${composeUpdate}/bin/compose-update";
      };
      unitConfig.OnFailure = [ "ntfy-infra-failure@compose-update.service" ];
    };
    systemd.timers.compose-update = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.time;
        Persistent = true;
      };
    };
  };
}
