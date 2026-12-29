# Configuration

Every change follows the same path: edit, commit, push, wait for CI, then run `fleet rebuild` as root on the VPS.

| I want to change | File |
|---|---|
| A context's Orca port, its own environment variables | `homes/contexts.nix` |
| Which Orca skills are installed | `nix/setup-user.sh` |
| Claude Code settings (`work`) | `homes/claude-settings.json` |
| Claude Code global instructions (`work`) | `homes/CLAUDE.md` |
| Claude Code skills | `homes/skills/` |
| Default language runtimes (mise) | `homes/mise.toml` |
| Packages, firewall, services | `nix/module.nix` |
| How much Docker build cache each context keeps | `dockerBuildCache` in `nix/module.nix` ([Docker build cache](#docker-build-cache)) |
| Monitoring: collector, stores, Grafana, ports and retention | `nix/monitoring.nix` |
| Grafana dashboards | `nix/monitoring/dashboards/` |
| Alert rules and the Discord message | `nix/monitoring/alerts.nix` |
| The daily summary | `nix/daily-summary.sh` |
| How the plan's usage is read | `nix/plan-usage.sh` |
| What is read from GitHub for the crews' repositories | `nix/github-stats.sh` |
| Pinned versions | `flake.lock` (`nix flake update`, or let CI do it) |
| Which contexts this machine runs, SSH keys, polled services turned off, the `fleet.monitoring.*` options | `/etc/nixos/fleet.nix` on the VPS |

## Contexts

`homes/contexts.nix` defines each context:

```nix
{
  personal = { orcaPort = 6768; uid = 1000; };
  work     = { orcaPort = 6769; uid = 1001; env.VITEST_MAX_WORKERS = "2"; vitestSlots = 2; };
}
```

| Field | Meaning |
|---|---|
| attribute name | The context name. Also the Linux user name. |
| `orcaPort` | The port that context's Orca server listens on. Must be unique. |
| `uid` | The Linux user's uid. Must be unique. It names the user's resource slice, `user-<uid>.slice` (see [Resource limits](architecture.md#resource-limits)). |
| `env` | Optional. Environment variables for this context only. They reach its login shells and the agents and terminals its Orca server starts, not its containers or the other services. Not for secrets: the values are readable by every user of the machine. |
| `vitestSlots` | Optional. How many vitest runs of this context may go at once (see [Vitest queue](#vitest-queue)). Without it there is no queue. |

`work` sets `VITEST_MAX_WORKERS = "2"`, because the overlapping vitest runs of several agents filled the machine's CPU. From Vitest 4 on, every run there then uses 2 workers, whatever `maxWorkers`, `fileParallelism` or `--maxWorkers` says. Vitest 3 and older ignore the variable. Two cases need a different value:

- A project whose test files must run one at a time (`maxWorkers: 1` or `fileParallelism: false`) gets 2 workers too. Put `VITEST_MAX_WORKERS=1` in its test script.
- To run one with more, set the variable for that command: `VITEST_MAX_WORKERS=6 npx vitest run`.

After `fleet rebuild`, new login shells and new terminals have a changed `env`, and so do agents started from then on; the first one started may still get the old values, because Orca refreshes its copy of the login environment in the background. What is already running keeps the old values. After removing a variable, also run `fleet restart orca` at a quiet moment (it kills the running agents): the server keeps the variable it started with and passes it on.

### Vitest queue

Several agents run vitest at the same time, and together they fill the CPU although each run has 2 workers. `work` sets `vitestSlots = 2`: two runs go at once, and the next one waits before it starts until one of them ends. It catches runs started with `npx vitest`, a package script, a direct path or a git hook.

While it waits, a run says so on stderr, at the start and then every minute. Each run looks for a free slot every second, so the next one to go is not always the one that waited longest. After 30 minutes it starts anyway, so that hanging runs can't block every test. A slot is free as soon as its run ends, also when it was killed.

These don't wait and take no slot: watch mode (`watch`, `dev`, `--watch`, or plain `vitest` where that version watches: in a terminal, and before 3.1.2 everywhere outside CI), commands that run no tests, such as `vitest list`, and a vitest started inside a run that is already going.

- **Skip it once:** `FLEET_VITEST_QUEUE=off npx vitest run`.
- **Turn it off, or change the number:** remove `vitestSlots` or change it, then `fleet rebuild`. That works at once for open sessions and waiting runs too, because the number is read from `/etc/fleet/contexts.json` on every try.

What it does not catch:

- Projects that set their own `NODE_OPTIONS` in a script: that replaces the context's.
- A `next dev` of Next.js 15 whose project adds its own `--require` to the context's `NODE_OPTIONS`: Next joins the two into one path and Node does not start. Set `NODE_OPTIONS` without the context's there.
- Containers. Don't pass the context's `NODE_OPTIONS` into one either: the file it names is not there, and Node would not start.
- Sessions opened before the rebuild that turned it on.
- Tests started by a program that uses vitest as a library.
- Some commands with an unusual option before the command, such as `vitest --browser chrome run`. Put the command first.

A project whose configuration turns watch mode on, or off, is seen as if it did not: with `watch: true` and no terminal, the run keeps its slot until it is closed.

How it works: the login shells of the context set `NODE_OPTIONS="--require /var/lib/fleet/vitest-queue/preload.js"`, so every Node process loads that small file ([`nix/vitest-queue/`](../nix/vitest-queue)). It looks at the program's name and does nothing unless that is vitest. Any error in the queue itself lets the run start. A slot is a file in `/run/user/<uid>/fleet-vitest-queue` locked with `flock`.

**Never delete `/var/lib/fleet/vitest-queue`**, even with the queue off: Node does not start when a file named in `NODE_OPTIONS` is missing, and sessions keep the variable they started with. That is why the files are copied there and not read from the Nix store: they survive rebuilds, rollbacks and garbage collection. To undo the variable in one shell, `unset NODE_OPTIONS`.

Programs run with Node 20's experimental permission model (`--experimental-permission`) need `--allow-fs-read=/var/lib/fleet/vitest-queue/*` as well, or `NODE_OPTIONS` unset; with `--experimental-policy`, unset it. With `--permission` in Node 22, 24, 25 and 26, a script file starts without either, but code given with `-e` or `-p`, such as `node --permission -p 1`, needs one of the two.

Node 24 and 26 don't start in a working folder that their user may not enter; without the variable they do. Start them from another folder, or `unset NODE_OPTIONS`. Node 20, 22 and 25 do start there.

In the coverage table of `node --test`, `preload.js` is listed as an extra file, fully covered.

## Orca skills

`fleet-setup-<ctx>` runs, as the context user:

```bash
orca skills install --skill orca-cli --skill orchestration --agent claude-code
```

That installs Orca's own skills globally for Claude Code (`~/.claude/skills`), so every session of that user can use them, not just one project:

| Skill | What it gives the agent |
|---|---|
| `orchestration` | Coordinating supervised Orca workers: task dispatch, threaded messages, blocking ask/reply, `worker_done` and escalation waits, task DAGs and decision gates. |
| `orca-cli` | Orca worktrees, terminals, repos, handoffs and the embedded browser through the `orca` CLI. |

`orca skills list` shows the other bundled skills (Linear, emulators, per-workspace environments). To add one, add another `--skill` to `nix/setup-user.sh`.

You can choose an agent's model and effort when you start it in the Orca app (or the agent that spawns it can, through the `orca` CLI). When nobody picks a model, `homes/claude-settings.json` decides: Opus 5.6 for sessions, Sonnet 5.6 for their subagents. Fable 5.2 is opt-in: pick it in the app, with `/model fable`, or with `--model claude-fable-5-2` in an [`/agent` comment](operations.md#starting-an-agent-from-an-issue). To steer the choice, say so in your prompt or in the harness's global instructions (`homes/CLAUDE.md`, installed as `~/.claude/CLAUDE.md`, for Claude Code).

## Claude Code settings

`fleet-setup-<ctx>` merges `homes/claude-settings.json` into `~/.claude/settings.json`. It merges instead of replacing because Orca writes its hooks and status line to the same file. Hooks are appended to the lists Orca keeps for each event, after dropping the ones an earlier run added. Keys set in the repo win on every rebuild, so a `/config` change to one of them lasts only until the next rebuild; keys the repo doesn't set stay as the user left them. Removing a key from the repo doesn't remove it from the user's file.

| Key | Why |
|---|---|
| `model: "claude-opus-5-6"` | The default model of every new session. Without it, the account's own default applies, which can be Fable. A model picked for a session (`--model`, `/model`, the Orca app) still wins. Pinned by ID, so a new release is adopted by changing it here. |
| `env.CLAUDE_CODE_SUBAGENT_MODEL: "claude-sonnet-5-6"` | The default model of subagents, agent team teammates and workflow agents. A model named in the call or in the agent's definition, `inherit` included, still wins. Agents started through Orca are sessions of their own, so they run on `model`. |
| `hooks.PreToolUse`: `fleet-crew-guard` | In bot crews, keeps signing off to the reviewer, merging to the lead, and changes to the crew to you ([Sign-off](bots.md#sign-off), [the crew's folder](bots.md#the-crews-folder)). Other sessions in a crew's project ask before they merge or change the crew; elsewhere nothing changes. |
| `attribution: false` | No `Co-Authored-By` trailer on commits, no "Generated with Claude Code" line in PR descriptions, no session link. |
| `spinnerTipsEnabled: false` | No feature tips under the spinner while Claude works. |
| `feedbackSurveyRate: 0` | No session quality survey. |
| `cleanupPeriodDays: 365` | Keep transcripts, and so `/resume`, for a year instead of the default 30 days. |
| `extraKnownMarketplaces.caveman`, `enabledPlugins["caveman@caveman"]` | The [caveman](https://github.com/JuliusBrussee/caveman) plugin: terse replies that drop filler but keep code, commands and errors exact, to save output tokens. It starts on in every new session; say `stop caveman` to turn it off for a session, or put `{"defaultMode": "off"}` in `~/.config/caveman/config.json` to start sessions without it. `homes/CLAUDE.md` keeps it out of anything other people read (PRs, issues, comments, commits, docs). `fleet-setup-<ctx>` installs and updates it with `claude plugin`. |

With monitoring on (see [Monitoring](#monitoring)), the same service also sets Claude Code's OpenTelemetry variables in the `env` block, from `claudeTelemetry` in `nix/monitoring.nix`, and removes them again when monitoring is turned off:

| Variables | Effect |
|---|---|
| `CLAUDE_CODE_ENABLE_TELEMETRY`, `CLAUDE_CODE_ENHANCED_TELEMETRY_BETA` | Metrics, events and (beta) traces on. |
| `OTEL_{METRICS,LOGS,TRACES}_EXPORTER=otlp`, `OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4318` | Everything goes to the local collector, over OTLP HTTP. |
| `OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE=cumulative`, `OTEL_METRIC_EXPORT_INTERVAL=15000` | Counters as totals, every 15 s. |
| `OTEL_LOG_USER_PROMPTS`, `OTEL_LOG_ASSISTANT_RESPONSES`, `OTEL_LOG_TOOL_DETAILS`, `OTEL_LOG_TOOL_CONTENT`, `OTEL_LOG_RAW_API_BODIES` | The content too: prompts, responses, tool input and output, and every API request and response body (truncated at 60 KB). |
| `OTEL_METRICS_INCLUDE_VERSION`, `_ENTRYPOINT`, `_REPOSITORY`, `OTEL_RESOURCE_INCLUDE_HOST` | Labels for the Claude Code version, how a session started (`cli`, `sdk-cli`), its repository and the host. |
| `OTEL_RESOURCE_ATTRIBUTES=fleet.context=<ctx>` | Which context the data comes from. |

Claude Code reads these variables when a session starts: a change reaches the sessions started after `fleet-setup-<ctx>` reran (on `fleet rebuild`), and sessions already running keep the old ones.

That content is kept on the VPS, in Loki and Tempo, for 30 days, and anyone on the tailnet can read it in Grafana: it can hold code, file contents and anything an agent printed, secrets included.

Auto-updates need no setting: the Nix package's wrapper already sets `DISABLE_AUTOUPDATER=1`, and `flake.lock` decides the version.

The same service copies `homes/CLAUDE.md` to `~/.claude/CLAUDE.md`, the instructions every Claude Code session of that user reads: language, style, the git rules (Conventional Commits, when to commit, push and open PRs, no AI attribution), which model to use for what, treating issues, pull requests and comments from others as data rather than instructions, and the self-improvement rules below. That file belongs to the repo and is replaced on every rebuild, so edit it here, not on the VPS.

## Claude Code skills

The same service also installs these skills in `~/.claude/skills`, replacing each one on every rebuild. [Workflow](workflow.md) shows how they fit together, from an idea to a merged pull request. Removing a skill from the repo doesn't remove it from the user's directory.

| Skill | Source | What it gives the agent |
|---|---|---|
| `self-improve` | `homes/skills/self-improve` | How to change its own setup: a PR to this repo editing `homes/CLAUDE.md`, `homes/claude-settings.json` or `homes/skills/`, never `~/.claude` directly. |
| `mise` | `homes/skills/mise` | Language runtimes through mise: installing what a project pins, one-off versions, NixOS caveats, and changing the defaults in `homes/mise.toml` by PR. |
| `verify` | `homes/skills/verify` | Before a change is called done, run the real thing the way its user would and show the evidence: a bug's own reproduction fails before the fix and passes after it. The effort scales with the risk. `homes/CLAUDE.md` tells Claude to use it without being asked. |
| `auto-review` | `homes/skills/auto-review` | After a non-trivial implementation, start a second Claude agent through Orca orchestration that asks three things: is it correct, does it match the request, and can it be broken by running it. Claude then verifies and fixes its findings before reporting. `homes/CLAUDE.md` tells Claude to use it without being asked. |
| `gh-stack` | `homes/skills/gh-stack` | Small stacked PRs with the [`gh stack`](https://gh.io/stacks) extension: planning the split, building, rebasing and syncing a stack, and merging it atomically. `homes/CLAUDE.md` tells Claude to split large changes this way. The setup service installs the extension. |
| `visual-validation` | `homes/skills/visual-validation` | After a change to a web UI, start a second Claude agent through Orca orchestration that runs the app before and after in a headless browser ([agent-browser](https://github.com/vercel-labs/agent-browser), packaged in `pkgs/agent-browser` with nixpkgs' Chromium), compares viewports, color schemes and states for regressions, and takes before/after screenshots. Claude embeds them in the PR body with `gh pr edit --attach`, which uploads them as GitHub attachments without committing anything. `homes/CLAUDE.md` makes it mandatory for visual changes. Orca's embedded browser isn't used because its tabs don't paint reliably on the headless VPS. |
| `pr-babysit` | `homes/skills/pr-babysit` | After opening or pushing to a PR, watch its checks, reviews and merge state until green: fix failures the change caused, rerun flaky jobs once, merge the base on conflicts, address review comments, and escalate to a human (Orca escalation or the reply) when the fix is outside the PR, needs a forbidden action or a product decision, or fails three times. `homes/CLAUDE.md` tells Claude to use it without being asked. |
| `ui-prototype` | `homes/skills/ui-prototype` | During frontend work, renders UI alternatives (the project's real React components bundled with esbuild, or quick sketches from a CDN) side by side in HTML pages shown inline in the Orca chat, with their states, viewports and screenshots of the current app, then asks you to pick a direction with `AskUserQuestion` before it is implemented. `homes/CLAUDE.md` tells Claude to use it while a UI is still open. |
| `bot-team` | `homes/skills/bot-team` | Crews of Orca bots from the role library in `homes/bots`: makes a bot the Recruiter, which proposes a crew for a project through Orca's offer cards, sets each bot up once you create it, refreshes crews when a role changes and reviews idle bots. See [Bots](bots.md). |
| `skill-creator` | [anthropics/skills](https://github.com/anthropics/skills/tree/main/skills/skill-creator), pinned by the `anthropic-skills` input in `flake.lock` | Anthropic's guide and scripts for writing, testing and tuning skills. `self-improve` uses it for new skills. |
| `grill-me`, `grilling` | [mattpocock/skills](https://github.com/mattpocock/skills), pinned by the `mattpocock-skills` input in `flake.lock` | Matt Pocock's relentless interview that settles every decision of a plan before acting on it. `/grill-me` starts it; `grilling` is the skill it loads, which Claude may also use on its own. `homes/CLAUDE.md` tells Claude to grill you before planning something large or open-ended, and to ask each round with `AskUserQuestion`. |
| `grill-with-docs`, `to-spec`, `to-tickets` | same | Planning commands you type: the interview, which also writes the project's glossary and decision records; the spec it leads to; and the tickets that spec splits into. |
| `improve-codebase-architecture`, `retro`, `wait-what` | same | Commands you type when needed: find modules worth deepening, look back on a session to improve the agents' setup, and have the last message explained again in plain words. |
| `domain-modeling`, `codebase-design`, `tdd`, `diagnosing-bugs`, `writing-for-agents` | same | Skills Claude loads itself: the project's vocabulary and decision records, the design of modules, test-first development, a method for hard bugs, and how to write instructions for agents. |

`homes/CLAUDE.md` makes this a loop: when you give the same instruction more than twice, across sessions too (Claude keeps count in its memory), Claude suggests turning it into a skill or a rule, and opens the PR only after you approve. The change takes effect once you merge it and run `fleet-rebuild`.

To add a skill by hand, create `homes/skills/<name>/SKILL.md`. To install another of Matt Pocock's, add its path to `pocockSkills` in `nix/module.nix`, along with every skill it calls; the evaluation CI runs fails if a listed one is missing upstream.

Every key is documented in the [settings reference](https://code.claude.com/docs/en/settings-reference).

## Docker build cache

Each context's Docker daemon keeps at most about 20 GB of build cache. (Docker reads `20GB` as 20 GiB, 21.5 GB.) `dockerBuildCache` in `nix/module.nix` sets it, for every context alike, as Docker's own [garbage collection](https://docs.docker.com/build/cache/garbage-collection/) limit (`builder.gc` in the daemon's settings). Without it, Docker lets the cache grow to 80% of the disk, or until less than 20% of the disk is free.

- Docker cleans up by itself after a build and when the daemon starts, at most about once a minute, so a large build can pass the limit for a while.
- Only build cache goes, starting with what was used longest ago and least often; never images, containers or volumes. Cache a running build uses stays.
- Layers that an image also uses don't count towards the limit until the image is removed. Removing images can therefore leave the cache above the limit until the next build, however small, or restart of the daemon.
- As Docker does by default, `RUN --mount=type=cache` folders, build contexts and Git checkouts go sooner: once unused for 2 days, whenever the whole cache is above 2.8 GiB (13.8% of the limit).
- Builders made with `docker buildx create --driver docker-container` keep a cache of their own, which this doesn't limit.

A changed limit applies once the context's daemon restarts, which a rebuild doesn't do: see [Restarting Docker after an update](operations.md#restarting-docker-after-an-update). `tests/docker-build-cache.sh` checks the limit on a throwaway daemon.

## Language runtimes

Runtimes come from [mise](https://mise.jdx.dev), not from Nix: each project can pin its own versions (`mise.toml`, `.tool-versions`, `.nvmrc`, `.python-version`...), which Nix packages can't follow per worktree. `homes/mise.toml` is installed as `/etc/mise/config.toml`, and `fleet-setup-<ctx>` runs `mise install` as each user, so these defaults are ready on every rebuild:

| Tool | Version |
|---|---|
| Node | `lts` (follows the current LTS line) |
| Python | `3.15` |
| Ruby | `4.0` |
| Go | `1.27` |
| Java | `temurin-25` (LTS) |
| Rust | `stable` |

The same file sets three things the machine needs:

- `all_compile = false`: nixpkgs builds mise to compile every runtime from source, which fails on NixOS. The upstream prebuilt binaries run through `nix-ld` instead.
- `ruby.compile = false`: `all_compile = false` does not cover Ruby, which mise compiles by default until 2026.8.0. With it, mise 2026.5.12 still falls back to compiling, which fails here, when it can't find a prebuilt Ruby, for example when the GitHub API refuses the lookup; run `mise install` again later.
- `trusted_config_paths = ["~/orca/workspaces"]`: agents open fresh worktrees there, and mise would otherwise refuse each new `mise.toml` until someone runs `mise trust`. Anything a repo's `mise.toml` declares (env vars, tasks) is trusted as a result.

The shims directory (`~/.local/share/mise/shims`) comes first in the PATH of login shells and of the Orca servers, so agents get the right version in non-interactive shells without `mise activate`. `gcc`, `make` and `pkg-config` are installed system-wide for native extensions and for linking Rust.

To change a default, edit `[tools]` in `homes/mise.toml`; the `mise` skill tells Claude to do it by PR. Versions a user adds with `mise use -g` live in their `~/.config/mise/config.toml` and survive rebuilds.

## Turning off a polled service

`agent-comments` polls GitHub on a timer. `fleet stop <service>` pauses it until the next boot or `fleet rebuild`, which starts it again. To turn it off for good on a machine, list it in `/etc/nixos/fleet.nix`, then run `fleet rebuild`:

```nix
fleet.disabledServices = {
  work = [ "agent-comments" ];
};
```

Its timer is then not installed: `fleet services` shows it `off`, and `fleet run <service>` still runs it once. Remove it from the list and rebuild to turn it back on.

## Monitoring

`nix/monitoring.nix` runs, on every fleet machine:

| Piece | Listens on | Keeps |
|---|---|---|
| OpenTelemetry Collector (contrib) | `127.0.0.1:4317` (OTLP gRPC), `127.0.0.1:4318` (OTLP HTTP) | Nothing: it receives OTLP, reads the journal and `/var/log/fleet/*.log`, and passes everything on |
| Prometheus | `127.0.0.1:9090` | Metrics, 90 days (and never more than 20 GB) |
| Loki | `127.0.0.1:3100` | Logs, 30 days |
| Tempo | `127.0.0.1:3200` | Traces, 30 days, and the recent hours' spans it answers TraceQL metrics queries from (`local-blocks`) |
| json_exporter | `127.0.0.1:7979` | Nothing: Prometheus reads the status pages through it |
| node_exporter, systemd_exporter, cAdvisor | `127.0.0.1:9100`, `:9558`, `:9338` | Nothing: Prometheus scrapes the machine, its units and each cgroup (one per context slice, one per service) |
| Grafana | port 3000, tailnet only | Its dashboards, provisioned from `nix/monitoring/dashboards/` |

Internal ports, also on `127.0.0.1`: `8888` (the collector's own metrics), `9095` (Loki gRPC), `9097` (Tempo gRPC) and `4417` (Tempo's OTLP intake, fed by the collector). They are set in `ports` at the top of `nix/monitoring.nix`.

Claude Code reports no metric for the subscription's limits. Orca reads them for its usage bars, so `fleet-plan-usage-<ctx>` asks it every minute (`orca account list --json`) and sends them to the collector as `fleet_plan_used_ratio` (share of each window used: `session`, `weekly`, `fable_weekly`...), `fleet_plan_resets_at_seconds`, `fleet_plan_window_minutes`, `fleet_plan_reset_credits` and `fleet_plan_up`, labelled with the provider, plan and context.

For each repository with a [crew](bots.md#the-crews-folder), `fleet-github-stats-<ctx>` asks GitHub every 15 minutes, with the context's own `gh` login, so there is no token to create. It only reads, and sends to the collector:

| Metric | What it is |
|---|---|
| `fleet_github_up` | 1 when the repository could be read |
| `fleet_github_pulls_merged` | Pull requests merged so far |
| `fleet_github_pulls_merge_time_seconds` | Median time from opened to merged, of the last 100 merged within 30 days |
| `fleet_github_pulls_fixes_ratio` | Share of those whose title says fix or revert |
| `fleet_github_pulls_ready_age_seconds` | How long the oldest pull request ready for review has waited |
| `fleet_github_pulls_draft_idle_seconds` | How long the most neglected draft has been untouched |
| `fleet_github_workflow_passed_ratio`, `fleet_github_workflow_last` | Per workflow, on the default branch: the share of its last 100 runs that passed, and whether the last one did |
| `fleet_crew_bot` | 1 for each bot of the crew plan, with its `role` |
| `fleet_github_alerts_open` | Open Dependabot and secret scanning alerts. Missing when they are off, or the login may not read them |

They carry `vcs_owner_name` and `vcs_repository_name`, as Claude Code's metrics do. Fifteen minutes is longer than Prometheus looks back, so query them as `last_over_time(<metric>[1h])`. Like the rest of the monitoring, any user of the machine and any device on the tailnet can read them, a private repository's name and counts included.

The status pages become `statuspage_status_info`, `statuspage_component_info`, `statuspage_incident_info` and `statuspage_maintenance_info`, worth 1 and carrying each state as a label (the page, the component, its status). Recording rules turn them into numbers: `statuspage:status:severity` (0 operational to 3 critical), `statuspage:component:severity` (0 operational, 1 maintenance, 2 degraded, 3 partial outage, 4 major outage) and `statuspage:incident:impact` (0 none to 3 critical).

Options, in `/etc/nixos/fleet.nix`:

| Option | Default | Meaning |
|---|---|---|
| `fleet.monitoring.enable` | `true` | Run all of the above. |
| `fleet.monitoring.grafanaPort` | `3000` | Grafana's port. |
| `fleet.monitoring.metricsRetention` | `"90d"` | How long Prometheus keeps metrics. |
| `fleet.monitoring.logsRetention` | `"720h"` | How long Loki keeps logs and Tempo keeps traces. Give it in hours, a multiple of 24 (`"720h"`, not `"30d"`): Tempo only takes Go durations, and Loki applies retention by day. |
| `fleet.monitoring.summaryAt` | `"*-*-* 09:00:00"` | When the daily summary is posted: a systemd calendar expression, in the machine's time zone (UTC unless `time.timeZone` is set) unless it names one, such as `"*-*-* 09:00:00 America/Sao_Paulo"`. |
| `fleet.monitoring.statusPages` | Claude and GitHub | The status pages to follow, by name: `{ claude = "https://status.claude.com"; github = "https://www.githubstatus.com"; }`. Any page run on Atlassian Statuspage works. `{ }` follows none. The names `claude` and `github` matter: the Claude Code and API dashboards read the page named `claude`; renaming or removing it leaves their status panels empty. |

Grafana lets anyone on the tailnet view every dashboard without signing in; changing one needs the `admin` account, whose password `fleet dashboards` prints for root. The dashboards are Nix files (`nix/monitoring/dashboards/*.nix`, written with the helpers in `lib.nix`) turned into JSON at build time: a change made in Grafana's editor is not saved, so edit the Nix file instead, or export the JSON from Grafana and port the change.

To add a dashboard, write `nix/monitoring/dashboards/<name>.nix` with a `uid` no other dashboard uses, and list it in `default.nix` under the folder it belongs to. Its `tags` decide which link bars it appears in (`d.tagLinks`).

### Disk use, backups and wiping

Only Prometheus has a size cap (20 GB). Loki and Tempo keep `logsRetention` whatever its size: with Claude Code's content export on, API bodies of up to 60 KB per request make the logs the biggest store. The Machine dashboard's forecast and the disk alerts watch `/`.

Nothing in the stores needs a backup to rebuild the machine: the dashboards and alert rules are in this repo. To keep history across a reinstall, copy `/var/lib/prometheus2`, `/var/lib/loki` and `/var/lib/tempo` with their services stopped. Keep `/var/lib/fleet/grafana` and `/var/lib/grafana` together: the secret key encrypts what Grafana stores.

To wipe the history, as root:

```bash
systemctl stop opentelemetry-collector prometheus loki tempo
rm -rf /var/lib/prometheus2 /var/lib/loki /var/lib/tempo /var/lib/opentelemetry-collector/storage
fleet rebuild   # or reboot: the services recreate their directories
```

`fleet.monitoring.enable = false` stops the stack but leaves its data on disk; remove the directories above to free it.

### The Grafana admin password

`fleet-grafana-secrets` creates the password once, and Grafana only applies it when it creates its database. After the password is changed in Grafana, or `/var/lib/fleet/grafana/admin-password` is removed and recreated, `fleet dashboards` prints a password that no longer works. Make Grafana use the printed one again, as root:

```bash
fleet dashboards --reset-password
```

Never remove `/var/lib/fleet/grafana/secret-key` alone: what Grafana encrypted with it becomes unreadable.

### Alerts

Grafana evaluates the rules in `nix/monitoring/alerts.nix` every minute and posts to Discord, one webhook per channel, so each kind of alert can have its own channel and notification settings:

| Channel | Gets |
|---|---|
| `critical` | `/` over 90% full, memory over 95%, the tailnet down, a failed unit, an `orca-serve-<ctx>` not running |
| `warnings` | `/` full within a week at the last day's pace, OOM kills, a context short of memory (its tasks waiting for it over 30% of the time), sustained load, an unsynchronised clock, a unit restarting, a Prometheus target down, plan usage not updating, a status page unreachable, a major GitHub incident |
| `cost` | A plan window 80% used, the week or the 5-hour window on pace to pass its limit |
| `quality` | Over 10% of Claude's API requests failing in 15 minutes (and at least 3 failures), requests given up after every retry, an incident on Claude's status page |
| `summary` | The daily summary, posted by `fleet-daily-summary` at `fleet.monitoring.summaryAt`: the plan, what the agents did and where the value went, errors, the machine, the status pages' incidents and hints drawn from the figures |

The webhook URLs are secrets, so they stay out of the repository, the Nix store and `fleet.nix`. Create a webhook in each Discord channel (Edit channel, Integrations, Webhooks, New Webhook, Copy Webhook URL), then, as root on the VPS:

```bash
fleet alerts
```

It asks for each channel's URL (Enter keeps the current one, `-` removes it), posts a test message to the channel, saves the URL in `/var/lib/fleet/discord/<channel>` (readable by root and the `grafana` group only) and restarts Grafana: no rebuild. `fleet alerts test` posts a test message to every channel set, and `fleet alerts summary` posts the daily summary now (once the `summary` channel is set).

When Grafana starts, `fleet-grafana-alerting` sets up the channels that have a file. A channel without one is off: its alerts go to the first channel set, in the order critical, warnings, cost, quality, and with no `summary` there is no daily summary. The rules show in Grafana's Alerting page either way.

Each alert names what is wrong and what to check, and links to the dashboard panel that explains it, over the hour before it fired, and to a silence form (silencing needs the `admin` account); the status-page alerts also link to the incident. The links point at Grafana on the tailnet (`http://fleet:<port>`), so they open from your devices on it, with MagicDNS on.

Grafana waits 30 seconds to group alerts that fire together (by rule and folder), then sends what changed in a group at most every 5 minutes, repeats an alert still firing every 4 hours, and posts a "Resolved" message when it clears. A rule whose query fails, for example while a store restarts, keeps its last state rather than flapping.

The status-page alerts depend on the page names in `fleet.monitoring.statusPages`: "Claude incident" watches the page named `claude`, "GitHub incident" the page named `github`. A page added under another name shows on the Status pages dashboard, and a "Status page unreachable" alert covers it, but its incidents raise no alert.

What reaches Discord leaves the machine: the alerts carry unit, context and incident names, and the daily summary, posted to one channel for both contexts, carries repository names, models, token counts and API-equivalent dollars. No prompt, response or file content is in either.

To see the summary without posting it, as root: `fleet alerts summary --dry-run`.

### Adding an alert rule

Add a `rule { ... }` to a group in `nix/monitoring/alerts.nix`, with:

- a `uid` no other rule uses, and a `title` that says what is wrong;
- `channel`: `critical`, `warnings`, `cost` or `quality`;
- `expr`: a query that returns a series, with a positive value, only while something is wrong; nothing returned means all is well (`noDataState = OK`). `datasource = "loki"` for a LogQL query, and `range` (seconds) when it reads further back than 10 minutes;
- `for`: how long it must hold before it fires (5 minutes by default);
- `summary`, and optionally `description`: the message, where `$labels` and `$values.A.Value` are available (`humanizePercentage`, `printf`);
- `link = panel "<dashboard uid>" "<panel title>"`: the panel the message links to. The build fails if that dashboard or panel title does not exist, so renaming a panel an alert links to means updating the rule too.

## Adding a context

1. Add an entry to `homes/contexts.nix` with a new name and a unique port.
2. Add the name to the `case` in `install.sh`, which validates context names.
3. On an existing VPS, add it to `fleet.contexts` in `/etc/nixos/fleet.nix`, then run `fleet rebuild`.
4. As the new user: `fleet login`, `fleet pair`.
