# The model API as the agents see it: volume, latency, errors and retries.
{ lib, d, c, s, ... }:

let
  req = c.events "api_request" + '' | model=~"$model"'';
  err = c.events "api_error" + '' | model=~"$model"'';
  # Every attempt: a failed one logs api_error, not api_request.
  # (A regex would also match api_request_body.)
  attempts = ''${c.stream} | (event_name="api_request" or event_name="api_error") | model=~"$model"'';
in
d.dashboard {
  uid = "claude-api";
  time = "now-12h";
  title = "Claude Code · API";
  description = "Requests, time to first token, duration, errors and retries, per model.";
  tags = [ "claude" ];
  links = c.links;
  variables = c.varsContext ++ [ (lib.last c.vars) ];
  annotations = s.annotations { pages = "claude"; name = "Claude incidents"; };
  panels = [
    (d.row "Now")
    (d.stat {
      title = "Requests";
      targets = [ (d.lokiInstant "sum(count_over_time(${req} [$__range]))") ];
      decimals = 0;
      graph = false;
    })
    (d.stat {
      title = "Error rate";
      description = "Failed attempts over all attempts. Claude Code retries most of them.";
      targets = [ (d.lokiInstant "(sum(count_over_time(${err} [$__range])) or vector(0)) / sum(count_over_time(${attempts} [$__range]))") ];
      unit = "percentunit";
      thresholds = d.greenToRed 0.02 0.1;
      graph = false;
    })
    (d.stat {
      title = "Gave up";
      description = "Requests that failed after every retry: the agent saw the error.";
      targets = [ (d.lokiInstant "sum(count_over_time(${c.events "api_retries_exhausted"} [$__range])) or vector(0)") ];
      decimals = 0;
      thresholds = d.greenToRed 1 5;
      graph = false;
    })
    (d.stat {
      title = "Time to first token";
      description = "Median over the time range.";
      targets = [ (d.lokiInstant "quantile_over_time(0.5, ${req} | unwrap ttft_ms [$__range]) by (service_name)") ];
      unit = "ms";
      graph = false;
    })
    (d.stat {
      title = "Request duration";
      description = "Median over the time range.";
      targets = [ (d.lokiInstant "quantile_over_time(0.5, ${req} | unwrap duration_ms [$__range]) by (service_name)") ];
      unit = "ms";
      graph = false;
    })
    (d.stat {
      title = "Fast mode";
      description = "Share of requests in fast mode.";
      targets = [ (d.lokiInstant ''(sum(count_over_time(${req} | speed="fast" [$__range])) or vector(0)) / sum(count_over_time(${req} [$__range]))'') ];
      unit = "percentunit";
      graph = false;
    })

    (d.row "Latency")
    ((d.timeseries {
      title = "Time to first token";
      targets = [
        (d.loki "quantile_over_time(0.5, ${req} | unwrap ttft_ms [$__auto]) by (model)" // { legendFormat = "median {{model}}"; })
        (d.loki "quantile_over_time(0.95, ${req} | unwrap ttft_ms [$__auto]) by (model)" // { legendFormat = "p95 {{model}}"; })
      ];
      unit = "ms";
      fill = 0;
      w = 12;
    }) // c.every "1m")
    ((d.timeseries {
      title = "Request duration";
      targets = [
        (d.loki "quantile_over_time(0.5, ${req} | unwrap duration_ms [$__auto]) by (model)" // { legendFormat = "median {{model}}"; })
        (d.loki "quantile_over_time(0.95, ${req} | unwrap duration_ms [$__auto]) by (model)" // { legendFormat = "p95 {{model}}"; })
      ];
      unit = "ms";
      fill = 0;
      w = 12;
    }) // c.every "1m")
    ((d.timeseries {
      title = "Output speed";
      description = "Output tokens per second of generation (after the first token).";
      targets = [ (d.loki ''sum by (model) (sum_over_time(${req} | unwrap output_tokens [$__auto])) / sum by (model) (sum_over_time(${req} | label_format gen_ms=`{{ sub .duration_ms .ttft_ms }}` | unwrap gen_ms [$__auto])) * 1000'' // { legendFormat = "{{model}}"; }) ];
      unit = "short";
      fill = 0;
      w = 12;
    }) // c.every "1m")
    ((d.timeseries {
      title = "Requests by model";
      targets = [ (d.loki "sum by (model) (count_over_time(${req} [$__auto]))" // { legendFormat = "{{model}}"; }) ];
      draw = "bars";
      stack = true;
      fill = 80;
      decimals = 0;
      w = 12;
    }) // c.every "1m")

    (d.row "Errors")
    ((d.timeseries {
      title = "Errors by status";
      description = "429: rate limited; 529: overloaded; 5xx: server error; no code: network.";
      targets = [ (d.loki ''sum by (status_code) (count_over_time(${err} [$__auto]))'' // { legendFormat = "{{status_code}}"; }) ];
      draw = "bars";
      stack = true;
      fill = 80;
      decimals = 0;
      noValue = "None";
      w = 12;
    }) // c.every "1m")
    (d.logs {
      title = "Errors";
      targets = [ (d.loki ''${err} | line_format `{{.model}} {{.status_code}} attempt {{.attempt}}: {{.error}}`'') ];
      w = 12;
      h = 8;
    })
    (d.row "Status page")
    (s.components { pages = "claude"; h = 8; })
    (s.incidents { pages = "claude"; w = 24; h = 5; })
  ];
}
