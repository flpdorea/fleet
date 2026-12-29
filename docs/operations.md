# Operations

## Daily use

Day to day, you work from the Orca app: start agents in a repo's worktrees, watch and type into their terminals, and follow their GitHub pull requests. Agents keep running on the VPS when the app is closed.

On the VPS, `fleet` lists the commands:

```bash
ssh fleet-personal      # or fleet-work (see installation: SSH key and config)
fleet status            # whether setup ran and whether Orca is ready
fleet services          # the context's services, and when the polled ones run next
```

### Managing the services

Each context runs four services, which `fleet` names `orca` (the Orca server), `setup` (`fleet-setup-<ctx>`), `keyring` (`fleet-keyring-<ctx>`, the gnome-keyring that holds Orca's sign-in) and `agent-comments` (which polls GitHub on a timer). A fifth, `fleet-plan-usage-<ctx>`, reads the plan's usage for the dashboards every minute; `fleet` does not manage it, and root reads its log with `journalctl -u fleet-plan-usage-<ctx>`. A context user manages its own context's services, without sudo; root manages every context's, or one with `--context <ctx>`:

```bash
fleet restart orca            # asks first: it kills the agents running in Orca
fleet restart setup           # rerun the setup
fleet stop agent-comments     # pause the polling until the next boot or rebuild
                              # (for good: fleet.disabledServices, see configuration)
fleet start agent-comments    # resume it
fleet run agent-comments      # poll once, now
fleet logs agent-comments -f  # its log, following what it writes next
```

A polkit rule in `nix/module.nix` allows each context user to start, stop and restart its own context's units and nothing else. Each service logs to `/var/log/fleet/<service>-<ctx>.log`, readable by its context user, which `fleet logs` shows. All but Orca's are rotated weekly; Orca's keeps the pairing link that `fleet pair` reads.

The `orca-cli` and `orchestration` skills are installed for Claude Code, so an agent can still drive Orca or other agents when you ask it to. `orca skills list` shows the Orca skills available.

### Dashboards

Grafana runs on the VPS and is reachable from your devices on the tailnet only:

```bash
fleet dashboards        # its address; as root, the admin password too
                        # (--reset-password: if it no longer works)
fleet alerts            # as root: set, test and apply the Discord webhooks
```

| Folder | Dashboard | Shows |
|---|---|---|
| fleet | Goals | Each goal of [the goals page](goals.md) that can be measured here, green when met, red when missed and gray without data, and the main ones over time. GitHub's figures need a [crew](bots.md#the-crews-folder) for the repository |
| fleet | Machine | CPU, memory, disk (with how many days until `/` is full), network, pressure, OOM kills, whether the tailnet and the clock are up |
| fleet | Services | Each context's Orca and keyring, failed units and restarts, CPU, memory, IO and memory pressure per context, the monitoring stack's own use, and the services' logs, errors and warnings first |
| fleet | Status pages | What the status pages of Claude, GitHub and any other page in `fleet.monitoring.statusPages` say: overall, per component over time, open incidents and maintenance |
| claude | Claude Code | The plan's limits (used, the pace each window is on, when they reset), then the time range's API-equivalent value, tokens, cache reads, sessions, active time and what shipped |
| claude | Usage | Tokens by model, source (main agent or subagent), effort, subagent, skill and MCP server; prompt cache reads and writes; the heaviest sessions |
| claude | Efficiency | What a result costs (value per commit and PR, tokens per line changed, requests per prompt), how full the context gets, compactions, and what fills it: tool output and hook context |
| claude | Tools and permissions | Tool calls, failures and timings, the shell commands run most, permission decisions, time blocked on you, calls you approve often enough to allowlist, rejected calls and the slowest calls |
| claude | Skills, hooks and MCP | Skills used and activated, plugins loaded, hooks with their time and blocks, MCP servers and their tools' tokens |
| claude | API | Requests, error rate, retries given up, time to first token, request duration, output speed and errors by status |
| claude | Work rhythm | Active time (yours and the agents'), autonomy, sessions at once, prompts and their length, slash commands, sessions per repository |
| claude | Conversations | Every session, then one session's prompts, answers and tool calls in order, its raw API bodies and its traces |
| orca | Bots | What each Orca bot used: API-equivalent value, tokens by type, sessions, active time, and its agent tasks with their outcomes and durations; the bots' share of the value next to worktrees and folders; the bots' heaviest sessions |

Each Claude Code dashboard filters by context, and most by repository and model. A session id anywhere links to its conversation. Claude's status page shows on the Claude Code and API dashboards, and its incidents as red regions on their graphs. The values in dollars are what the tokens would cost on the API: on a subscription they measure use, not a bill.

The Bots dashboard filters by context and bot, and needs the [Orca plugin](#orca-plugin-orca-otel-exporter), which says where each session ran. A session counts for a bot when it ran in the bot's home (`~/.orca/bots/<name>`). The workers a bot starts run in their own worktrees: they count for the bot only once the plugin's polling tags them with it (`orca_bot`), which fleet turns on with monitoring (see the plugin's workarounds below), and as worktrees until then and for the sessions from before it. Sessions from before the plugin ran have no workspace and count for no bot.

Alerts go to Discord, one channel per kind (critical, warnings, cost, quality), plus a daily summary; `fleet alerts` sets the webhooks, as root ([Alerts](configuration.md#alerts)).

Grafana's Explore view, once signed in as `admin`, queries everything directly: Prometheus for metrics, Loki for logs (`{service_name="fleet-orca-personal"}`, `{service_name="sshd.service"}`) and Tempo for traces.

Agents, and you in a shell, read the same data with [gcx](https://github.com/grafana/gcx), Grafana's CLI, already pointed at this Grafana as its `fleet` context:

```sh
gcx alert rules list
gcx metrics query 'up'
gcx logs query -d loki '{service_name="sshd.service"}' --since 1h
```

It has no credentials there, so it reads as a Viewer and cannot change anything. For another Grafana, such as a project's own, create a service account token there with the Viewer role, then:

```sh
mkdir -p ~/.config/gcx
gcx login <name> --server <url> --config ~/.config/gcx/config.yaml   # asks for the token
gcx config set current-context fleet --config ~/.config/gcx/config.yaml
gcx --context <name> alert rules list
```

`--config` is needed because gcx otherwise tries to write the system-wide file, which is read-only. The third command keeps `fleet` the default, which a login changes. gcx's usage reports to Grafana Labs are turned off.

### Orca plugin (orca-otel-exporter)

[orca-otel-exporter](https://github.com/flpdorea/orca-otel-exporter) is fleet's Orca plugin: it sends each context's workspace and agent lifecycle to the collector on the VPS (agent states, tasks, waits, workspaces), some of which the Bots dashboard shows. It sends metadata only: names, states and durations, never prompts or output. Orca knows it as OTel Exporter (`local.otel-exporter`), because it reserves plugin ids that start with `orca-` for its official catalog.

```bash
fleet plugins           # as a context user: installed, and at the version fleet pins?
fleet plugins approve   # show what it may do, and install it once you agree
```

`fleet status` shows the same line. Orca asks again for each new version: after a `fleet rebuild` that brings a new orca-otel-exporter, run `fleet plugins approve` again in each context. Until then, the context keeps the version it had.

How fleet works around what Orca does not offer yet:

| Workaround | Why | Upstream | Move to |
|---|---|---|---|
| You run `fleet plugins approve` in each context, for each version | Orca enables a plugin that runs code only after its user approves that exact version, and has no way to approve one ahead of time from configuration | None found | `fleet-setup` installing the plugin, if Orca adds a way to approve one declaratively |
| The plugin installs from its Nix store folder (publisher `local`) | It pins the plugin by hash and needs no plugin catalog | None (works as Orca intends) | The catalog install, `flpdorea.otel-exporter`, if the plugin gets listed in one |
| With monitoring on, `fleet-setup` writes `~/.config/orca/otel-exporter.json` (`{"pollCli": true}`), which turns on the plugin's polling of the Orca CLI, so agents carry their bot (`orca_bot`). Orca's Settings still shows polling as off; a value set there wins over the file, and the plugin's log (`orca plugin logs local.otel-exporter`) says the real state. Orca or the plugin must restart to read the file. | Plugin settings have no CLI, so fleet cannot set them; the plugin reads that file for settings never changed in the app | None found | `fleet-setup` setting `pollCli`, if Orca adds a CLI for plugin settings |
| The plugin runs on its defaults, so its data says `user_name` (the context's user), not `fleet_context` | Plugin settings have no CLI, so fleet cannot set its resource attributes | None found | `fleet-setup` setting `resourceAttributes` to `fleet.context=<ctx>`, if Orca adds a CLI for plugin settings |
| Agent tasks come from agent status changes only: Orca bots, their items and orchestration are not exported | The plugin API has no events for them, and its agent hooks skip native chats | [#59505](https://github.com/stablyai/orca/issues/59505), [#58850](https://github.com/stablyai/orca/issues/58850), [#43379](https://github.com/stablyai/orca/issues/43379) | Exporting them from the plugin once those events exist |
| Tool calls are not exported | Claude Code's own telemetry reports them; another agent without telemetry would need the plugin's `agent.tool.after` hook, which skips native chats | [#43379](https://github.com/stablyai/orca/issues/43379) | Adding the hook in the plugin when a context uses such an agent |

### Starting an agent from an issue

Comment on an issue, in a repo added to the context's Orca, with a comment that starts with `/agent`, for example:

```text
/agent fix it --effort high
Keep the old flag working for one more release.
```

Within a minute, `fleet-agent-comments-<ctx>` starts the context's agent in a new worktree named after the issue, reacts to the comment with eyes and replies with the worktree and branch; the worktree shows up in the Orca app. The first line may set `--effort` (`low` to `max`) and `--model`; the rest is instructions. With none, the agent plans the work, asks you to approve the plan with `AskUserQuestion` and waits for your answer. Only comments written by the context's GitHub account (the one `fleet login` signed in) count, and each comment starts one agent: editing it, or an older comment, starts nothing. A comment posted while Orca or GitHub was unreachable for more than an hour is dropped. If the agent cannot start, the reply says so; the details are in `fleet logs agent-comments`.

### Bot crews

`fleet crew` keeps the crews of Orca bots that work on your projects: `fleet crew new` asks what you need and creates a crew, and other commands list the roles and show, check or change a crew. See [Bots](bots.md#the-crews-folder).

## Updating

### This repo's config (contexts, skills, module)

1. Edit, commit, push a branch and open a pull request. Its title must be a Conventional Commit (it becomes the squash commit on `main`) and its body must fill in the template.
2. Squash-merge it once it is up to date with `main` and its checks pass; the ruleset blocks the merge until then. If `main` moved, rebase the branch (`git rebase origin/main`, or **Update branch → Update with rebase**) and let the checks rerun.
3. On the VPS, as root:
   ```bash
   fleet rebuild
   ```

`fleet rebuild` updates the machine's `fleet` input and switches to it: to the latest release, or to the latest commit when the machine follows a branch (see [Releases](#releases)). `fleet-setup-<ctx>` reruns when the repo or Orca changed, so Claude Code gets fresh Orca skills. When it ends, it prints the release or branch and commit now live and the commit it replaced, or that the update failed.

### Versions (NixOS, Orca, Claude Code, agent-browser, gcx, orca-otel-exporter)

Orca, Claude Code, agent-browser, gcx and the orca-otel-exporter plugin are not flake inputs: `pkgs/<package>/source.json` holds each one's version and the hashes of what it downloads. Once a day the `packages` workflow looks for new releases and, for each package with one, updates its `source.json`, builds it (which runs its version check) and opens a pull request, `chore(nix): update <package> to <version>`, closing any older update pull request of the same package. Merge it and run `fleet rebuild`. To check now, run it manually (**Actions → packages → Run workflow**), or update one locally:

```bash
.github/scripts/update-package.sh orca   # prints the new version, or nothing
nix build .#orca
```

When upstream pulls a release whose pull request is still open, the next run closes that pull request. Claude Code follows Anthropic's `latest` pointer, which can move back: if a pulled version was already merged, the next pull request moves it down. A release whose download is not up yet is picked up by a later run. To skip a version, close its pull request without merging: it is not proposed again. Only branches of this repository named `chore/update-<package>-<version>` count, never a fork's.

No binary cache holds these packages: a machine builds them from the upstream downloads, so a release upstream deletes cannot be installed again. CI builds all four on every pull request and before each weekly `flake.lock` update, so a nixpkgs change that breaks one fails there rather than on the VPS.

NixOS and the skills are flake inputs. CI runs `nix flake update` every Monday and commits the new `flake.lock` if the configuration still evaluates. To update now, run the workflow manually (**Actions → nix → Run workflow**), or locally:

```bash
nix flake update          # everything
nix flake update nixpkgs  # just one input
```

Then open a pull request, merge it and run `fleet rebuild`.

### Releases

A machine follows one of two tracks, set by `inputs.fleet.url` in its `/etc/nixos/flake.nix`:

| Track | `inputs.fleet.url` | `fleet rebuild` moves to |
|---|---|---|
| Releases (what `install.sh` from a release sets up) | `github:flpdorea/fleet/v0.3.1` | the latest release |
| A branch, usually `main` | `github:flpdorea/fleet/main` | the latest commit on it |

The maintainer's VPS follows `main`, so every change runs there before it is released. To switch tracks, or pin or roll back to a release:

```bash
fleet rebuild --ref main      # follow main
fleet rebuild --ref v0.3.1    # that release; later rebuilds follow releases again
```

On releases, `fleet rebuild` asks before moving to a release that may need manual steps: a new minor version below 1.0, a new major version after. Read its notes first.

To publish a release, run **Actions → release → Run workflow** on `main`. It computes the version from the Conventional Commit titles since the last release (`feat` bumps the minor version, anything else the patch; see `cliff.toml`), tags it, and publishes the notes with a copy of `install.sh` that installs that release. The weekly `flake.lock` update counts as a patch. Tags and releases are immutable, and only the workflow can create them. Anyone can check that an `install.sh` came from this workflow:

```bash
gh attestation verify install.sh -R flpdorea/fleet
```

### Restarting Orca after an update

Rebuilds **never restart** the Orca servers, because a restart kills the workers in flight. After a rebuild that changed Orca, restart the servers at a quiet moment, every context's as root or each one as its user:

```bash
fleet restart orca
```

Paired clients should reconnect by themselves. If one stays disconnected, pair it again with the link from `fleet pair` (`fleet pair --mobile` for a phone).

### Restarting Docker after an update

Rebuilds don't restart the contexts' Docker daemons either, because that stops their running containers. After a rebuild that brings a new Docker or changes its settings, the old daemon keeps running until you restart it or the machine reboots. At a quiet moment, as each context user:

```bash
docker ps                          # what the restart stops
systemctl --user restart docker
docker buildx inspect | grep 'Max Used Space'   # 18.63GiB, the 20 GB build cache limit
```

It also ends any build in progress. Containers with a restart policy (`always`, `unless-stopped`) start again by themselves; start the others with `docker start <name>`. Images, volumes and stopped containers stay.

### Rolling back

Every rebuild is a NixOS generation:

```bash
nixos-rebuild switch --rollback     # previous generation
nixos-rebuild list-generations
```

You can also pick an older generation from the boot menu.

## Things not to do

- **Do not open the Orca ports in the firewall.** Pair over Tailscale.

## Troubleshooting

| Symptom | Check | Fix |
|---|---|---|
| `fleet: this user is not a fleet context` | `systemctl status fleet-setup-<ctx>` | The setup service has not run or failed. `fleet logs setup --context <ctx>` as root shows what the setup printed; `journalctl -u fleet-setup-<ctx>` shows why systemd did not run it. |
| `fleet status` says Orca `no response` | `fleet services`, `fleet logs orca` | Usually Tailscale is down: `tailscale status`, then `tailscale up` as root. |
| `fleet pair` prints no link | the log above | The server is still starting or failing. Restart it: `fleet restart orca`. |
| Orca app shows the server as disconnected | Tailscale on your device | Both devices must be on the same tailnet. Update Orca on both sides if it reports an incompatible protocol. |
| Worker dispatch fails | `fleet status` | Orca must report `ready`. Wait for the server or restart it. |
| `fleet status` says setup `pending` | `fleet logs setup` | Installing the Orca skills needs the network (`npx skills`). `fleet restart setup` retries. |
| A worker fails on a downloaded binary | | `nix-ld` is enabled for this; if a tool needs an extra library, add it to `programs.nix-ld.libraries` in `nix/module.nix`. |
| `orca auth status` still says Orca can't save a sign-in, or `fleet logs orca` has no `[secrets] selected --password-store=gnome-libsecret`, right after the rebuild that added the keyring | `fleet services` | Rebuilds do not restart Orca, so the server that was running has no session bus and keeps storing its sign-in unencrypted. Restart it: `fleet restart orca`. Sign in again afterwards if you signed in before the restart. |
| `keyring` is `failed`, or Orca does not start and `fleet logs orca` says `the default keyring is still locked or missing` | `fleet logs keyring` | The key in `/var/lib/fleet/keyring/<ctx>` no longer opens `~/.local/share/keyrings/login.keyring`, for example after `/home` was restored without `/var/lib/fleet`. As the user, remove `~/.local/share/keyrings/login.keyring` (this drops the secrets in it, including Orca's sign-in), then `fleet restart keyring` and `fleet restart orca`, and sign in again with `orca auth login`. |
| `/agent` comments are ignored and `fleet logs agent-comments` says gh is not signed in | `gh auth status` | Sign in again with `fleet login`. gh keeps its token in `~/.config/gh/hosts.yml` when given `--insecure-storage`, and otherwise in the keyring; the services read both while the keyring runs. Pass `--insecure-storage` to `gh auth login` and `gh auth refresh` run by hand to keep the token out of the keyring. |
| Grafana does not start | `journalctl -u grafana -u fleet-grafana-secrets` | Grafana needs `fleet-grafana-secrets` to have created `/var/lib/fleet/grafana/`; its journal says which step failed. |
| A dashboard shows No data | Grafana's Explore (as `admin`): `up` in Prometheus | A target at `0` is down: `systemctl status` its exporter. With every target up, check the time range, and the Services dashboard's collector panels for data refused. |
| The collector refuses or drops data | Services dashboard, Collector losses; `journalctl -u opentelemetry-collector` | It refuses data above 1 GiB of memory (`memory_limiter`), and Loki rejects bursts above its ingestion limits; both are in `nix/monitoring.nix`. |
| The Claude Code dashboards show nothing for a context | `jq .env ~/.claude/settings.json` as the user | The `OTEL_*` variables must be there; `fleet restart setup` writes them. Sessions started before that do not send anything: start a new one. |
| The plan panels show No data, or the "Plan usage not updating" alert fires | `journalctl -u fleet-plan-usage-<ctx>` as root; `orca account list --json` as the user | Orca must be signed in to the Claude account (`orca auth status`) and its server running. A failed read reports the plan as down rather than stopping, and the journal says why: `orca account list failed` when Orca did not answer, `Orca could not read the claude usage` with Orca's error when it answered without a reading. It logs an error when it starts, when it changes and once an hour while it lasts, then `Orca reports the plan usage again`. Tokens, emails, paths and account names are replaced, as in `[email]`; the user's own `orca account list --json` shows the full text, which is not for sharing. |
| GitHub figures are missing for a repository with a crew | `journalctl -u fleet-github-stats-<ctx>` as root; `gh auth status` as the user | The context must be signed in to GitHub with access to the repository. Alert counts also need admin access to it. |
| The Status pages dashboard shows a page as unreachable | `journalctl -u prometheus-json-exporter`; `curl -sI <page>/api/v2/summary.json` | The VPS must reach the page over HTTPS. A page not run on Atlassian Statuspage has no such API. |
| No alert reaches Discord | `fleet alerts test`; `journalctl -u fleet-grafana-alerting` | The test says whether Discord takes each webhook. The journal lists the channels Grafana set up (`alert channels: ...`): one missing has no file in `/var/lib/fleet/discord`. Grafana's Alerting page shows whether the rule fired. |
| No daily summary | `journalctl -u fleet-daily-summary` | It only runs once the `summary` channel is set (`fleet alerts`); `fleet alerts summary` posts one now. |
| `docker`: cannot connect to the daemon | `systemctl --user status docker` as the user | The rootless daemon runs in the user's systemd manager. `systemctl --user restart docker` restarts it. An `orca-serve-<ctx>` started before Docker was added has no `DOCKER_HOST`: restart it (`fleet restart orca`). |

### The first boot did not finish

```bash
ssh fleet
journalctl -u fleet-bootstrap
```

- **Build error in the flake:** fix it in the repo (CI should have caught it) and push, then on the VPS run `nix --extra-experimental-features 'nix-command flakes' flake update fleet --flake /etc/nixos`. The service is retrying every 30 seconds and picks up the fix on its next attempt.
- **Network or cache timeout:** nothing to do. It retries every 30 seconds until it succeeds once.
- **Cannot SSH in at all:** use Contabo's VNC console. root's SSH keys come from `/etc/nixos/configuration.nix`.

## Removing a context

1. Remove it from `fleet.contexts` in `/etc/nixos/fleet.nix` and run `fleet rebuild`. Its services stop.
2. `/home/<ctx>` is not deleted, so its logins, Claude Code config and Orca worktrees stay. Remove the directory by hand when you are sure you no longer need it.
