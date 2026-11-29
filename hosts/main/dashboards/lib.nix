# Panel helpers for the Grafana dashboards in this directory, which
# ../monitoring.nix renders to JSON.

{ lib }:

rec {
  ds = { type = "prometheus"; uid = "prometheus"; };

  refIds = [ "A" "B" "C" "D" "E" "F" "G" "H" ];

  # t = { expr; legend ? ""; instant ? false; table ? false; }
  mkTargets = lib.imap0 (i: t: {
    datasource = ds;
    inherit (t) expr;
    legendFormat = t.legend or "";
    refId = builtins.elemAt refIds i;
    instant = t.instant or false;
    range = !(t.instant or false);
    format = if t.table or false then "table" else "time_series";
  });

  steps = list: {
    mode = "absolute";
    steps = map (s: { color = s.color; value = s.value or null; }) list;
  };

  okSteps = steps [ { color = "green"; } ];

  stat = { title, targets, gridPos, unit ? "none", mappings ? [ ], thresholds ? okSteps, decimals ? null, description ? "" }: {
    type = "stat";
    inherit title gridPos description;
    datasource = ds;
    targets = mkTargets targets;
    fieldConfig = {
      defaults = {
        inherit unit mappings thresholds;
        color.mode = "thresholds";
      } // lib.optionalAttrs (decimals != null) { inherit decimals; };
      overrides = [ ];
    };
    options = {
      reduceOptions = { calcs = [ "lastNotNull" ]; fields = ""; values = false; };
      colorMode = "background";
      graphMode = "none";
      textMode = "auto";
      justifyMode = "center";
      orientation = "auto";
      showPercentChange = false;
    };
  };

  timeseries = { title, targets, gridPos, unit ? "none", min ? null, description ? "" }: {
    type = "timeseries";
    inherit title gridPos description;
    datasource = ds;
    targets = mkTargets targets;
    fieldConfig = {
      defaults = {
        inherit unit;
        color.mode = "palette-classic";
        custom = {
          drawStyle = "line";
          lineWidth = 1;
          fillOpacity = 10;
          showPoints = "never";
          spanNulls = true;
        };
      } // lib.optionalAttrs (min != null) { inherit min; };
      overrides = [ ];
    };
    options = {
      legend = { displayMode = "table"; placement = "right"; calcs = [ "lastNotNull" "max" ]; showLegend = true; };
      tooltip = { mode = "multi"; sort = "desc"; };
    };
  };

  row = title: y: {
    type = "row";
    inherit title;
    collapsed = false;
    gridPos = { h = 1; w = 24; x = 0; inherit y; };
    panels = [ ];
  };

  gp = x: y: w: h: { inherit x y w h; };

  dashboard = { uid, title, tags, panels }: {
    inherit uid title tags;
    timezone = "browser";
    refresh = "1m";
    time = { from = "now-24h"; to = "now"; };
    schemaVersion = 39;
    version = 1;
    editable = false;
    graphTooltip = 1;
    templating.list = [ ];
    annotations.list = [ ];
    panels = lib.imap1 (i: p: p // { id = i; }) panels;
  };
}
