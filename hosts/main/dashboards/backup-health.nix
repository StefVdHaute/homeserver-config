# Grafana dashboard "Backup server (Pi)": drive and CPU temperatures, the
# under-voltage alarm, SMART and the backup drive of backupserver, from its
# node_exporter and smartctl_exporter (hosts/backup/configuration.nix).
# Rendered to JSON by ../monitoring.nix.

{ lib }:

let
  inherit (import ./lib.nix { inherit lib; })
    steps stat timeseries row gp dashboard;

  pi = ''host="backupserver"'';

  # A stat that shows `ok` for 1 and `bad` for 0.
  okBad = ok: bad: [ {
    type = "value";
    options = {
      "1" = { text = ok; color = "green"; index = 0; };
      "0" = { text = bad; color = "red"; index = 1; };
    };
  } ];

  panels = [
    # ---------------------------------------------------------------- overview
    (row "Overview" 0)
    (stat {
      title = "Uptime";
      gridPos = gp 0 1 4 4;
      unit = "dtdurations";
      targets = [ { expr = "node_time_seconds{${pi}} - node_boot_time_seconds{${pi}}"; } ];
    })
    (stat {
      title = "Backup drive";
      description = "The btrfs filesystem at /mnt/backups. Without the drive only the automount is there.";
      gridPos = gp 4 1 4 4;
      targets = [ { expr = ''count(node_filesystem_size_bytes{${pi},mountpoint="/mnt/backups",fstype="btrfs"}) or vector(0)''; } ];
      mappings = okBad "Mounted" "MISSING";
    })
    (stat {
      title = "Supply voltage";
      description = "The Pi's under-voltage alarm. It stays set until a reboot.";
      gridPos = gp 8 1 4 4;
      targets = [ { expr = "1 - (max(node_hwmon_in_lcrit_alarm_volts{${pi}}) > bool 0)"; } ];
      mappings = okBad "OK" "UNDER-VOLTAGE";
    })
    (stat {
      title = "SMART";
      gridPos = gp 12 1 4 4;
      targets = [ { expr = "min(smartctl_device_smart_status{${pi}})"; } ];
      mappings = okBad "All passed" "FAILED";
    })
    (stat {
      title = "CPU temperature";
      gridPos = gp 16 1 4 4;
      unit = "celsius";
      decimals = 0;
      targets = [ { expr = "max(node_hwmon_temp_celsius{${pi}})"; } ];
      thresholds = steps [ { color = "green"; } { color = "yellow"; value = 70; } { color = "red"; value = 80; } ];
    })
    (stat {
      title = "btrfs device errors";
      gridPos = gp 20 1 4 4;
      targets = [ { expr = "sum(node_btrfs_device_errors_total{${pi}}) or vector(0)"; } ];
      thresholds = steps [ { color = "green"; } { color = "red"; value = 1; } ];
    })

    # ------------------------------------------------------------ temperatures
    (row "Temperatures" 5)
    (timeseries {
      title = "Drive temperatures";
      gridPos = gp 0 6 12 8;
      unit = "celsius";
      targets = [ { expr = ''smartctl_device_temperature{${pi},temperature_type="current"}''; legend = "{{device}}"; } ];
    })
    (timeseries {
      title = "CPU temperature";
      gridPos = gp 12 6 12 8;
      unit = "celsius";
      targets = [ { expr = "node_hwmon_temp_celsius{${pi}}"; legend = "{{chip}}"; } ];
    })

    # ------------------------------------------------------------------ system
    (row "System" 14)
    (timeseries {
      title = "Filesystem usage";
      gridPos = gp 0 15 12 7;
      unit = "percentunit";
      min = 0;
      targets = [ {
        expr = ''1 - node_filesystem_avail_bytes{${pi},mountpoint=~"/|/mnt/backups",fstype="btrfs"} / node_filesystem_size_bytes'';
        legend = "{{mountpoint}}";
      } ];
    })
    (timeseries {
      title = "Disk I/O";
      gridPos = gp 12 15 12 7;
      unit = "Bps";
      targets = [
        { expr = ''rate(node_disk_read_bytes_total{${pi},device=~"sd.*"}[$__rate_interval])''; legend = "read {{device}}"; }
        { expr = ''rate(node_disk_written_bytes_total{${pi},device=~"sd.*"}[$__rate_interval])''; legend = "write {{device}}"; }
      ];
    })
    (timeseries {
      title = "CPU";
      gridPos = gp 0 22 12 7;
      unit = "percentunit";
      min = 0;
      targets = [ { expr = ''1 - avg(rate(node_cpu_seconds_total{${pi},mode="idle"}[$__rate_interval]))''; legend = "busy"; } ];
    })
    (timeseries {
      title = "Memory";
      gridPos = gp 12 22 12 7;
      unit = "bytes";
      min = 0;
      targets = [
        { expr = "node_memory_MemTotal_bytes{${pi}} - node_memory_MemAvailable_bytes{${pi}}"; legend = "used"; }
        { expr = "node_memory_MemTotal_bytes{${pi}}"; legend = "total"; }
      ];
    })
  ];
in
dashboard {
  uid = "backup-health";
  title = "Backup server (Pi)";
  tags = [ "backupserver" ];
  inherit panels;
}
