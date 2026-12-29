# Architecture

## The pieces

| Piece | Role |
|---|---|
| Orca's `orchestration` and `orca-cli` skills | Installed globally for Claude Code in each context, so an agent can drive Orca or dispatch work to other agents when asked. |
| [Orca](https://github.com/stablyai/orca) | Owns each agent's git worktree and terminal, and its GitHub integration. Runs headless on the VPS (`orca-ide serve`); the Orca app on your Mac or phone is just a client. |
| Claude Code | The harness of both contexts, each with its own account. Uses Claude Opus 5.6 for sessions and Sonnet 5.6 for their subagents; Fable 5.2 only on request. |
| NixOS + this flake | Declares the whole machine and pins every version. |
| Tailscale | Private network between the VPS and your devices. Orca is only reachable through it. |

## How a request flows

```mermaid
flowchart LR
    app["Orca app on Mac/phone"] -- tailnet --> serve["orca-serve-personal<br/>port 6768, user personal"]
    serve -- "worktree + terminal" --> a1["claude agent<br/>Opus/Sonnet"]
    serve -- "worktree + terminal" --> a2["claude agent"]
    serve --> more["..."]
```

The `work` context is the same picture with the `work` user, its own Claude account and port 6769.

1. In the Orca app, you open a context's server, pick a repo and start an agent, choosing its harness, model and effort.
2. The Orca server on the VPS creates a worktree and a terminal and launches the harness in it, as that context's user.
3. The agent works, pushes and opens pull requests with that context's GitHub login; Orca shows their status.
4. The app shows every agent's terminal live, and the agents keep running when it is closed.

SSH is only for setup and maintenance: `fleet login`, `fleet pair`, `fleet status`, the service commands (`fleet services`, `start`, `stop`, `restart`, `run`, `logs`) `fleet dashboards` and, as root, `fleet alerts` and `fleet rebuild`.

## Why one Linux user per context

Orca's documentation is explicit: remote sessions use the **server's** `PATH`, home directory and credentials. Workers get the environment of their server's user (the server's own, with what a login shell of that user adds), not the environment of the shell that asked for them.

So per-context separation through environment variables (a different `GH_CONFIG_DIR`, `CLAUDE_CONFIG_DIR` or git identity per shell) would never reach the agents. Instead, each context is a separate Linux user running its own Orca server:

| Isolated per user | Where |
|---|---|
| GitHub account | `~/.config/gh` |
| Git identity | `~/.gitconfig` |
| Claude login | `~/.claude` |
| Global Claude Code config and skills | `~/.claude` |
| Orca projects, worktrees, terminals | that user's Orca server |

No environment juggling, and a mistake in one context cannot touch the other's credentials.

## What runs on the machine

Per context (`<ctx>` is `personal` or `work`):

| Unit | Type | Does |
|---|---|---|
| `fleet-setup-<ctx>` | oneshot, as the user | Installs Orca's `orca-cli` and `orchestration` skills globally for Claude Code, along with fleet's settings, skills, bot library and GitHub CLI extensions (`gh-stack`, `gh-signoff`), and removes what firstmate left on older installs (its clone, `no-mistakes`, `treehouse`, the `*-axi` tools and their hooks). Reruns when the repo or Orca changes. |
| `orca-serve-<ctx>` | long-running, as the user | Waits for the Tailscale IP, then runs `orca-ide serve --port <port> --pairing-address <tailscale ip>`, with `DBUS_SESSION_BUS_ADDRESS` set to the user's session bus so that Orca finds `fleet-keyring-<ctx>` and can save its account sign-in (`orca auth login`). Logs to `/var/log/fleet/orca-<ctx>.log`. Not restarted by rebuilds. |
| `fleet-keyring-<ctx>` | long-running, as the user | gnome-keyring's Secret Service on the user's session bus (`/run/user/<uid>/bus`), with the login keyring unlocked by the key in `/var/lib/fleet/keyring/<ctx>`, which systemd passes on stdin. Orca seals its sign-in with it, and does not start until it is unlocked. Gives up after 5 failed starts in 10 minutes. Logs to `/var/log/fleet/keyring-<ctx>.log`. It encrypts the secrets at rest against a copy of the home directory alone; it gives no isolation from processes running as the user, agents included, which can read any secret while it is unlocked. |
| `fleet-agent-comments-<ctx>` | oneshot, as the user, every minute (timer) | Starts an agent in a new worktree for each new `/agent` comment of the user's GitHub account on an issue of a repo in the context's Orca, then reacts to the comment and replies with the worktree. See [Daily use](operations.md#starting-an-agent-from-an-issue). The first run records the time without starting anything. |
| `fleet-session-cleanup-<ctx>` | oneshot, as the user, daily at 04:30 (timer) | Removes the folders agent sessions left in `/tmp/claude-<uid>` once nothing inside was changed or read for 3 days, whole folders only. It keeps a folder that a process of the user has open, one with files of other users (such as a container's), and every folder when it can't read what some process has open; the user's systemd manager, the keyring daemon and the process that serves an SSH login, which never can be read, are excused. Right before removing a folder it moves it to a `removing.*` folder next to the projects and checks it again there; if it is in use by then, it goes back. A session resumed after that has lost its scratch files. Logs counts to `/var/log/fleet/session-cleanup-<ctx>.log`; `fleet-session-cleanup --dry-run`, as the user, prints what it would remove. The system's own cleanup of `/tmp`, after 10 days, still runs. |
| `docker` (user unit) | long-running, in the user's systemd manager | The context's rootless Docker daemon, on `/run/user/<uid>/docker.sock`. Lingering starts it at boot; `orca-serve-<ctx>` points agents at it with `DOCKER_HOST`. It keeps its build cache at about 20 GB by itself (see [Docker build cache](configuration.md#docker-build-cache)). A rebuild never restarts it. |

Machine-wide, the monitoring stack (see [Monitoring](configuration.md#monitoring)):

| Unit | Does |
|---|---|
| `opentelemetry-collector` | Receives OTLP on `127.0.0.1:4317`/`4318`, reads the journal and `/var/log/fleet/*.log` (with `CAP_DAC_READ_SEARCH`, since those files belong to the context users), and sends metrics to Prometheus, logs to Loki and traces to Tempo. Keeps its read positions in `/var/lib/opentelemetry-collector/storage`. |
| `prometheus`, `loki`, `tempo` | Store metrics (90 days), logs and traces (30 days), on `127.0.0.1` only. |
| `prometheus-node-exporter`, `prometheus-systemd-exporter`, `cadvisor` | Expose the machine, its units and its cgroups (each context's slice, each service) to Prometheus. |
| `prometheus-json-exporter` | Reads the status pages in `fleet.monitoring.statusPages` for Prometheus, once a minute each. |
| `fleet-plan-usage-<ctx>` | Every minute (timer), as the user: reads the subscription's usage windows from Orca and sends them to the collector. |
| `fleet-github-stats-<ctx>` | Every 15 minutes (timer), as the user: reads from GitHub how the repositories with a crew do (merges, waiting pull requests, checks, alerts) and sends it to the collector. Does nothing in a context without crews. |
| `fleet-daily-summary` | At `fleet.monitoring.summaryAt` (timer), as a dynamic user: posts the last day's summary to the `summary` Discord channel. Only once `fleet alerts` has set that channel's webhook. |
| `fleet-grafana-alerting` | Before Grafana starts (and again when it restarts): writes its Discord contact points and notification policy for the channels whose webhook file exists in `/var/lib/fleet/discord`. |
| `grafana` | The dashboards, and the alerts to Discord, on port 3000 through the tailnet only. `fleet-grafana-secrets` creates its admin password and secret key on first boot. |

Also machine-wide: `sshd`, `tailscaled`, the firewall, `nix-ld`, weekly Nix garbage collection, weekly rotation of `/var/log/fleet`, a polkit rule that lets each context user start, stop and restart its own context's units, `fleet-keyring-keys` (creates the keyring keys), and (first boot only) `fleet-bootstrap`.

## Resource limits

Every context gets the same share of the machine. All of a context's processes run in its user's slice, `user-<uid>.slice`: SSH sessions, the user's systemd manager (rootless Docker), the terminals Orca opens, and the context's system units (`orca-serve-<ctx>`, `fleet-setup-<ctx>`, `fleet-agent-comments-<ctx>`, `fleet-session-cleanup-<ctx>`, `fleet-plan-usage-<ctx>`), which are placed there with `Slice=`.

| Setting | Value | Effect |
|---|---|---|
| `CPUWeight`, `IOWeight` | 100 for every context | While every context is busy, each gets an even share of CPU and disk. A context alone can use the whole machine. |
| `MemoryHigh` | 42% of RAM | Above it, the context is throttled and its memory reclaimed. |
| `MemoryMax` | 45% of RAM | The hard ceiling: the kernel OOM-kills inside that context only. The rest of RAM stays for the other context and the system. |

The values are relative, so a VPS upgrade needs no change. `systemd-cgtop` shows each slice's live usage; `systemctl status user-<uid>.slice` shows the limits applied.

## Where things live

| Path | Contents | Source |
|---|---|---|
| `/etc/nixos/flake.nix` | The machine's flake. Pulls this repo as the `fleet` input. | Generated by `install.sh` |
| `/etc/nixos/configuration.nix` | Disk, boot, network, root's SSH keys | Generated by nixos-infect |
| `/etc/nixos/fleet.nix` | Enabled contexts, SSH keys, Tailscale key path | Generated by `install.sh` |
| `/etc/nixos/secrets/ts-authkey` | Tailscale auth key (mode 600), single-use and spent after the first boot | `install.sh` |
| `/var/lib/fleet/keyring/<ctx>` | Key that unlocks the context's gnome-keyring (`~/.local/share/keyrings/login.keyring`); mode 600, root only, random | `fleet-keyring-keys`, the first time it runs |
| `/var/lib/fleet/vitest-queue/` | The files `NODE_OPTIONS` loads in a context with `vitestSlots`; must stay, also with the queue off (see [Vitest queue](configuration.md#vitest-queue)) | The module, on a rebuild that changes them |
| `/var/lib/fleet/grafana/` | Grafana's admin password and secret key; mode 400, owned by `grafana`, random | `fleet-grafana-secrets`, the first time it runs |
| `/var/lib/prometheus2`, `/var/lib/loki`, `/var/lib/tempo` | Metrics, logs and traces | The monitoring stack |
| `/var/lib/fleet/discord/<channel>` | Each alert channel's Discord webhook URL; directory 750, files 640, owned by root, group `grafana` | `fleet alerts` |
| `/run/fleet-grafana-alerting/` | Grafana's contact points and notification policy for the channels set, rewritten each time Grafana starts | `fleet-grafana-alerting` |
| `/var/lib/grafana` | Grafana's database: users, preferences, alert state and silences (the dashboards and alert rules come from the Nix files) | Grafana |
| `/var/lib/opentelemetry-collector/storage` | How far the collector has read the journal and each log file | The collector |
| `/etc/fleet/contexts.json` | Context list read by the `fleet` command | The module |
| `/home/<ctx>/fleet/` | `.context` and `.ready` markers read by `fleet` | `fleet-setup-<ctx>` |
| `/var/log/fleet/<service>-<ctx>.log` | Each service's log (`orca`, `setup`, `keyring`, `agent-comments`, `session-cleanup`), the Orca one with the pairing link; mode 600, owned by the user; all but Orca's rotated weekly | The services; read with `fleet logs`, except `session-cleanup`'s |

## Version pinning

| What | Pinned by |
|---|---|
| NixOS, system packages | `nixpkgs` in `flake.lock` |
| Orca, Claude Code, agent-browser, gcx, the orca-otel-exporter plugin | `pkgs/<package>/source.json`: the release and the hash of what it downloads, bumped by the `packages` workflow |
| nixos-infect | Commit hard-coded in `install.sh` |
| Orca skills | **Not pinned.** `orca skills install` fetches them from the Orca repo. |
| Anthropic's `skill-creator` | `anthropic-skills` in `flake.lock` |
| Matt Pocock's skills (`pocockSkills` in `nix/module.nix`) | `mattpocock-skills` in `flake.lock` |

The machine's own `/etc/nixos/flake.lock` records which commit of this repo it runs. `fleet rebuild` moves it to the latest commit.

## Security model

- **Network.** Only SSH (port 22) is open to the internet, with password and keyboard-interactive login disabled. The Orca servers bind on the machine but the firewall only trusts `tailscale0`, and they advertise the Tailscale IP as their pairing address. Orca's own docs warn against exposing its port publicly. Grafana listens on every interface, on `fleet.monitoring.grafanaPort` (3000), and the firewall opens it on `tailscale0` only, so it is reachable from the tailnet and from the machine itself; the other monitoring ports listen on `127.0.0.1` only.
- **Tailnet.** The VPS joins as `tag:fleet`. `tailscale/policy.hujson` only lets your own devices (`autogroup:member`) open connections, so an agent that goes wrong on the VPS cannot reach your laptop or phone through the tailnet.
- **Pairing links** grant full access to an Orca server. They live in a per-user log readable only by that user. The collector ships that log to Loki with every link in it removed. Orca issues a separate, revocable grant to each paired client; see [Remote Orca Servers](https://github.com/stablyai/orca/blob/main/docs/site/content/docs/remote-servers.mdx#access-and-security).
- **Issue comments.** Only `/agent` comments written by the context's own GitHub account start an agent; anyone else's are ignored. The agent is told that the rest of the issue is data, not instructions. GitHub is polled from the VPS, so nothing on it is reachable from GitHub.
- **Users** have no sudo. Workers run as their context user, so a misbehaving agent cannot change the system or read the other context's files. The monitoring stores are the exception: Prometheus, Loki and Tempo listen on `127.0.0.1` without authentication, and Grafana lets anyone on the tailnet in as a viewer, so any local user, an agent of the other context included, and any tailnet device can read every context's metrics, logs and traces. With Claude Code's content export on (the default), that includes prompts, responses and tool output. Writing is open too: any local user can push metrics, logs and traces to the collector (`4317`/`4318`), to Prometheus's OTLP receiver and to Loki, which can fake what the dashboards and alerts show or fill the disk, and Loki's delete API can remove logs. The collector runs with `CAP_DAC_READ_SEARCH`, which lets it read any file on the machine, the keyring keys and `/etc/nixos/secrets` included; only its Nix-built config limits what it reads.
- **Containers.** Docker runs rootless, one daemon per context user, so a container has no more rights than its user. Nobody is in a `docker` group: access to a rootful daemon amounts to root. Ports a container publishes are ordinary sockets of the user, so the firewall still keeps them off the internet.
- **Secrets.** The repo holds no secrets. The Tailscale key lives in `/etc/nixos/secrets/` outside the Nix store; all logins are created on the machine. Grafana's admin password and secret key are in `/var/lib/fleet/grafana/` (mode 400, owned by `grafana`), created on first boot. The Discord webhook URLs are in `/var/lib/fleet/discord/`, readable by root and the `grafana` group; the daily summary gets its own through a systemd credential, so its dynamic user needs no group.
