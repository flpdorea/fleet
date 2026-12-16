# Small helpers to write Grafana dashboards in Nix: panels name what they
# show, and `dashboard` gives them ids, query refIds and grid positions,
# filling 24 columns left to right and starting a new line when one is full.
{ lib }:

rec {
  ds = {
    prometheus = { type = "prometheus"; uid = "prometheus"; };
    loki = { type = "loki"; uid = "loki"; };
    tempo = { type = "tempo"; uid = "tempo"; };
  };

  # --- Queries ---------------------------------------------------------------

  # A Prometheus range query; `legend` is its series name ({{label}} works).
  prom = expr: legend: { datasource = ds.prometheus; inherit expr; legendFormat = legend; range = true; };
  # An instant query, for stats over the whole range and for tables.
  promInstant = expr: legend: { datasource = ds.prometheus; inherit expr; legendFormat = legend; instant = true; range = false; };
  promTable = expr: { datasource = ds.prometheus; inherit expr; instant = true; range = false; format = "table"; };
  loki = expr: { datasource = ds.loki; inherit expr; queryType = "range"; };
  lokiInstant = expr: { datasource = ds.loki; inherit expr; queryType = "instant"; };

  # --- Field settings ----------------------------------------------------------

  steps = list: {
    mode = "absolute";
    steps = map (s: { color = builtins.elemAt s 0; value = builtins.elemAt s 1; }) list;
  };
  # Green below `warn`, orange from it, red from `crit`.
  greenToRed = warn: crit: steps [ [ "green" null ] [ "orange" warn ] [ "red" crit ] ];
  # The other way round: red below `crit`, orange below `warn`.
  redToGreen = crit: warn: steps [ [ "red" null ] [ "orange" crit ] [ "green" warn ] ];
  oneColor = color: steps [ [ color null ] ];

  # A series override: `matcher` is a series name or a regex /…/.
  override = matcher: props: {
    matcher =
      if lib.hasPrefix "/" matcher
      then { id = "byRegexp"; options = matcher; }
      else { id = "byName"; options = matcher; };
    properties = lib.mapAttrsToList (id: value: { inherit id value; }) props;
  };

  # Maps values to text and colors: mappings { "1" = ["Up" "green"]; }.
  valueMappings = m: [{
    type = "value";
    options = lib.mapAttrs (_: v: { text = builtins.elemAt v 0; color = builtins.elemAt v 1; index = 0; }) m;
  }];

  fields = { unit ? "short", decimals ? null, min ? null, max ? null, thresholds ? oneColor "green"
           , colorMode ? "thresholds", mappings ? [ ], custom ? { }, overrides ? [ ], links ? [ ]
           , noValue ? null }: {
    defaults = {
      inherit unit thresholds mappings links custom;
      color.mode = colorMode;
    } // lib.optionalAttrs (decimals != null) { inherit decimals; }
      // lib.optionalAttrs (min != null) { inherit min; }
      // lib.optionalAttrs (max != null) { inherit max; }
      // lib.optionalAttrs (noValue != null) { inherit noValue; };
    inherit overrides;
  };

  # --- Panels ------------------------------------------------------------------
  # Every panel takes its title, its queries and its size (w out of 24, h in
  # rows of 30 px); the rest has sensible defaults.

  stat = { title, targets, w ? 4, h ? 4, unit ? "short", decimals ? null, thresholds ? oneColor "blue"
         , mappings ? [ ], description ? "", graph ? true, reduce ? "lastNotNull", textMode ? "value"
         , colorMode ? "value", min ? null, max ? null, links ? [ ], noValue ? "–" }: {
    type = "stat";
    inherit title description targets w h links;
    fieldConfig = fields { inherit unit decimals thresholds mappings min max noValue; };
    options = {
      reduceOptions = { calcs = [ reduce ]; fields = ""; values = false; };
      graphMode = if graph then "area" else "none";
      inherit colorMode textMode;
      justifyMode = "auto";
      orientation = "auto";
      wideLayout = true;
      showPercentChange = false;
    };
  };

  gauge = { title, targets, w ? 4, h ? 5, unit ? "percent", min ? 0, max ? 100, thresholds ? greenToRed 75 90
          , description ? "", decimals ? 1 }: {
    type = "gauge";
    inherit title description targets w h;
    fieldConfig = fields { inherit unit min max thresholds decimals; };
    options = {
      reduceOptions = { calcs = [ "lastNotNull" ]; fields = ""; values = false; };
      showThresholdMarkers = true;
      showThresholdLabels = false;
    };
  };

  timeseries = { title, targets, w ? 12, h ? 8, unit ? "short", decimals ? null, stack ? false, fill ? 10
               , min ? null, max ? null, description ? "", overrides ? [ ], thresholds ? oneColor "green"
               , thresholdStyle ? "off", legend ? "list", legendCalcs ? [ ], draw ? "line"
               , lineInterpolation ? "smooth", colorMode ? "palette-classic", sort ? "desc", links ? [ ]
               , noValue ? null }: {
    type = "timeseries";
    inherit title description targets w h links;
    fieldConfig = fields {
      inherit unit decimals min max thresholds overrides colorMode noValue;
      custom = {
        drawStyle = draw;
        inherit lineInterpolation;
        lineWidth = if draw == "bars" then 1 else 2;
        fillOpacity = fill;
        gradientMode = "opacity";
        showPoints = "never";
        spanNulls = false;
        stacking = { mode = if stack then "normal" else "none"; group = "A"; };
        axisSoftMin = 0;
        thresholdsStyle.mode = thresholdStyle;
        barAlignment = 0;
      };
    };
    options = {
      legend = {
        showLegend = legend != "hidden";
        displayMode = if legend == "hidden" then "list" else legend;
        placement = "bottom";
        calcs = legendCalcs;
      };
      tooltip = { mode = "multi"; inherit sort; };
    };
  };

  # rows: one bar per row of a table result (Loki's instant queries come
  # back as one table), instead of one per series.
  bargauge = { title, targets, w ? 8, h ? 8, unit ? "percent", min ? 0, max ? 100, thresholds ? greenToRed 75 90
             , description ? "", orientation ? "horizontal", displayMode ? "gradient", decimals ? null
             , rows ? false }: {
    type = "bargauge";
    inherit title description targets w h;
    fieldConfig = fields { inherit unit min max thresholds decimals; };
    options = {
      reduceOptions = { calcs = [ "lastNotNull" ]; fields = if rows then "/^Value/" else ""; values = rows; };
      inherit orientation displayMode;
      showUnfilled = true;
      valueMode = "color";
      namePlacement = "auto";
      sizing = "auto";
      minVizHeight = 16;
      maxVizHeight = 300;
    };
  };

  # Instant table queries merged on their labels; `columns` renames the
  # columns to keep ({ label = "Shown name"; }), in order, and hides the rest.
  table = { title, targets, w ? 12, h ? 8, columns ? null, unit ? "short", description ? ""
          , overrides ? [ ], sortBy ? [ ], thresholds ? oneColor "green", mappings ? [ ]
          , cellType ? "auto", decimals ? null, transformations ? null, links ? [ ], noValue ? "None" }: {
    type = "table";
    inherit title description targets w h;
    fieldConfig = fields {
      inherit unit overrides thresholds mappings decimals links noValue;
      # A low minimum width lets every column fit a narrow screen.
      custom = { align = "auto"; cellOptions.type = cellType; filterable = false; inspect = true; minWidth = 50; };
    };
    options = {
      showHeader = true;
      cellHeight = "sm";
      inherit sortBy;
      footer.show = false;
    };
    transformations =
      if transformations != null then transformations
      else [ { id = "merge"; options = { }; } ]
        ++ lib.optional (columns != null) {
          id = "organize";
          options = {
            excludeByName = { Time = true; __name__ = true; job = true; instance = true; };
            indexByName = lib.listToAttrs (lib.imap0 (i: c: lib.nameValuePair c.name i) columns);
            renameByName = lib.listToAttrs (map (c: lib.nameValuePair c.name c.as) columns);
            includeByName = lib.listToAttrs (map (c: lib.nameValuePair c.name true) columns);
          };
        };
  };
  col = name: as: { inherit name as; };

  stateTimeline = { title, targets, w ? 24, h ? 8, mappings ? [ ], thresholds ? oneColor "green"
                  , description ? "", unit ? "short" }: {
    type = "state-timeline";
    inherit title description targets w h;
    fieldConfig = fields {
      inherit mappings thresholds unit;
      custom = { fillOpacity = 80; lineWidth = 0; };
    };
    options = {
      showValue = "never";
      mergeValues = true;
      alignValue = "left";
      rowHeight = 0.85;
      legend = { showLegend = false; displayMode = "list"; placement = "bottom"; };
      tooltip = { mode = "single"; sort = "none"; };
    };
  };

  heatmap = { title, targets, w ? 12, h ? 8, unit ? "short", description ? "", scheme ? "Oranges" }: {
    type = "heatmap";
    inherit title description targets w h;
    fieldConfig = fields { inherit unit; };
    options = {
      calculate = false;
      cellGap = 2;
      color = { mode = "scheme"; inherit scheme; scale = "exponential"; exponent = 0.5; steps = 64; reverse = false; };
      yAxis = { axisPlacement = "left"; reverse = false; };
      rowsFrame.layout = "auto";
      legend.show = true;
      tooltip = { mode = "single"; yHistogram = false; showColorScale = true; };
      cellValues.unit = unit;
      exemplars.color = "rgba(255,0,255,0.7)";
    };
  };

  pie = { title, targets, w ? 8, h ? 8, unit ? "short", description ? "", donut ? true }: {
    type = "piechart";
    inherit title description targets w h;
    fieldConfig = fields { inherit unit; colorMode = "palette-classic"; };
    options = {
      reduceOptions = { calcs = [ "lastNotNull" ]; fields = ""; values = false; };
      pieType = if donut then "donut" else "pie";
      displayLabels = [ "percent" ];
      legend = { showLegend = true; displayMode = "table"; placement = "right"; values = [ "value" "percent" ]; };
      tooltip = { mode = "single"; sort = "none"; };
    };
  };

  barchart = { title, targets, w ? 12, h ? 8, unit ? "short", description ? "", stack ? false
             , orientation ? "auto", xField ? null, transformations ? [ ] }: {
    type = "barchart";
    inherit title description targets w h transformations;
    fieldConfig = fields {
      inherit unit;
      colorMode = "palette-classic";
      custom = { fillOpacity = 80; gradientMode = "hue"; lineWidth = 0; };
    };
    options = {
      inherit orientation;
      stacking = if stack then "normal" else "none";
      showValue = "auto";
      groupWidth = 0.75;
      barWidth = 0.9;
      xTickLabelRotation = 0;
      xTickLabelSpacing = 100;
      legend = { showLegend = true; displayMode = "list"; placement = "bottom"; };
      tooltip = { mode = "multi"; sort = "desc"; };
    } // lib.optionalAttrs (xField != null) { inherit xField; };
  };

  logs = { title, targets, w ? 24, h ? 12, description ? "", wrap ? true, newestFirst ? true }: {
    type = "logs";
    inherit title description targets w h;
    options = {
      showTime = true;
      showLabels = false;
      showCommonLabels = false;
      wrapLogMessage = wrap;
      prettifyLogMessage = false;
      enableLogDetails = true;
      enableInfiniteScrolling = true;
      dedupStrategy = "none";
      sortOrder = if newestFirst then "Descending" else "Ascending";
    };
  };

  text = { content, title ? "", w ? 24, h ? 3 }: {
    type = "text";
    inherit title w h;
    targets = [ ];
    options = { mode = "markdown"; inherit content; code.showLineNumbers = false; };
  };

  row = title: { type = "row"; inherit title; w = 24; h = 1; collapsed = false; panels = [ ]; targets = [ ]; };

  # --- Variables ---------------------------------------------------------------

  queryVar = { name, label, query, multi ? true, includeAll ? true, regex ? "", datasource ? ds.prometheus }: {
    type = "query";
    inherit name label datasource multi includeAll regex;
    query = { inherit query; refId = "var-${name}"; qryType = 1; };
    definition = query;
    refresh = 2;
    sort = 1;
    current = { };
    allValue = ".*";
    options = [ ];
  };

  customVar = { name, label, values, default ? builtins.head values }: {
    type = "custom";
    inherit name label;
    query = lib.concatStringsSep "," values;
    current = { text = default; value = default; };
    options = map (v: { text = v; value = v; selected = v == default; }) values;
    multi = false;
    includeAll = false;
  };

  textboxVar = { name, label, default ? "" }: {
    type = "textbox";
    inherit name label;
    query = default;
    current = { text = default; value = default; };
  };

  # --- Dashboard -------------------------------------------------------------

  refIds = lib.stringToCharacters "ABCDEFGHIJKLMNOPQRSTUVWXYZ";

  # Places the panels and numbers them and their queries.
  layout = panels:
    let
      step = st: p:
        let
          isRow = p.type == "row";
          # A row, or a panel that does not fit, starts a new line.
          newLine = st.x > 0 && (isRow || st.x + p.w > 24);
          x = if newLine then 0 else st.x;
          y = if newLine then st.y + st.rowH else st.y;
          rowH = if newLine then 0 else st.rowH;
          placed = (removeAttrs p [ "w" "h" ]) // {
            id = st.id;
            gridPos = { inherit x y; inherit (p) w h; };
            targets = lib.imap0 (i: t: t // { refId = builtins.elemAt refIds i; }) p.targets;
          };
        in
        {
          id = st.id + 1;
          out = st.out ++ [ placed ];
        } // (if isRow
          then { x = 0; y = y + p.h; rowH = 0; }
          else { x = x + p.w; inherit y; rowH = lib.max rowH p.h; });
    in
    (lib.foldl' step { x = 0; y = 0; rowH = 0; id = 1; out = [ ]; } panels).out;

  dashboard = { uid, title, description ? "", tags ? [ ], panels, variables ? [ ], links ? [ ]
              , time ? "now-24h", refresh ? "10s", annotations ? [ ] }: {
    inherit uid title description tags links refresh;
    schemaVersion = 41;
    version = 1;
    editable = false;
    graphTooltip = 1;
    timezone = "browser";
    fiscalYearStartMonth = 0;
    liveNow = false;
    time = { from = time; to = "now"; };
    timepicker = { };
    templating.list = variables;
    annotations.list = [{
      builtIn = 1;
      datasource = { type = "grafana"; uid = "-- Grafana --"; };
      enable = true;
      hide = true;
      iconColor = "rgba(0, 211, 255, 1)";
      name = "Annotations & Alerts";
      type = "dashboard";
    }] ++ annotations;
    panels = layout panels;
  };

  # A link bar to the other dashboards with the same tag.
  tagLinks = tag: [{
    type = "dashboards";
    tags = [ tag ];
    asDropdown = false;
    includeVars = false;
    keepTime = true;
    title = "";
  }];
}
