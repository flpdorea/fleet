# fleet

Hand off coding tasks to agents on your own server. Check in from your phone while they work around the clock.

You start agents per account from the Orca app on your Mac or phone, and Orca runs each one in its own worktree and terminal on the VPS. Personal and work run as separate Linux users, so their logins and repos never mix. You follow every agent's terminal live and pick up its GitHub work from the app.

Under the hood: [Orca](https://github.com/stablyai/orca) runs headless to host the agents, its own `orca-cli` and `orchestration` skills are installed globally for Claude Code, and a **NixOS** VPS declared in this flake ties it together.

> [!NOTE]
> This is my personal setup, tuned to how I work: my accounts, my models, my VPS. Use it and try it out, I recommend it. But I encourage you even more to build your own, and to treat this repo as inspiration rather than a product. If you fork it, point `FLEET_REPO` in `install.sh` at your fork.

| Context | Linux user | Agents | Models | Orca port |
|---|---|---|---|---|
| `personal` | `personal` | Claude Code | Claude Opus 5.6 / Sonnet 5.6 (Fable 5.2 on request) | 6768 |
| `work` | `work` | Claude Code | Claude Opus 5.6 / Sonnet 5.6 (Fable 5.2 on request) | 6769 |

The whole machine is declared in this flake: users, firewall, Tailscale, both Orca servers, and every version (pinned in `flake.lock` and `pkgs/`). Orca, Claude Code, agent-browser and gcx (Grafana's CLI) are packaged in `pkgs/` from their upstream releases, each pinned by version and hash, and so is fleet's Orca plugin, [orca-otel-exporter](https://github.com/flpdorea/orca-otel-exporter).

## Quick start

1. Once per repo, in a fork: run `scripts/github-settings.sh`, set up Tailscale and publish a first release ([One-time repo setup](docs/installation.md#one-time-repo-setup)). Once per tailnet: generate a Tailscale access token and run `scripts/tailscale-bootstrap.sh` (see [Tailscale access](docs/installation.md#tailscale-access)).
2. Create a dedicated `~/.ssh/fleet` key, add the `fleet`, `fleet-personal` and `fleet-work` hosts to `~/.ssh/config` ([SSH key and config](docs/installation.md#ssh-key-and-config)), and let root accept the key (NixOS disables password logins):
   ```bash
   ssh-copy-id -i ~/.ssh/fleet.pub fleet
   ```
3. From this repo on your computer:
   ```bash
   ssh -t fleet "curl -fsSL https://github.com/flpdorea/fleet/releases/latest/download/install.sh | TS_AUTHKEY=$(scripts/tailscale-authkey.sh) bash"
   ```
   This **wipes the VPS** (it asks you to type `nixos` first), installs NixOS and reboots. On first boot, the machine applies this flake by itself. It installs the latest release and keeps to releases; to follow `main` instead, see [Releases](docs/operations.md#releases).
4. For each context:
   ```bash
   ssh fleet-personal
   fleet login    # git identity, GitHub, and the Claude login
   fleet pair     # link for the Orca app
   ```
   Add the server in the Orca app with that link and start agents from there. `fleet` alone lists the commands.

The full walkthrough, including what to watch during the first boot, is in [docs/installation.md](docs/installation.md).

## Everyday commands

| Command | Run as | What it does |
|---|---|---|
| `fleet` | anyone | list the commands |
| `fleet status` | context user | setup and Orca server state |
| `fleet pair` | context user | link that connects the Orca app to this server; `--mobile` for Orca Mobile |
| `fleet login` | context user | git identity, GitHub and the agent's login |
| `fleet services` | context user or root | state of the context's services and when the polled ones run next |
| `fleet start\|stop\|restart <service>` | context user or root | manage `orca`, `setup` or `agent-comments`; root acts on every context unless given `--context <ctx>` |
| `fleet run <service>` | context user or root | run `agent-comments` once, now |
| `fleet logs <service>` | context user or root | the end of the service's log; `-f` follows it |
| `fleet dashboards` | anyone | the Grafana address on the tailnet; as root, the admin password too (`--reset-password` when it no longer works) |
| `fleet alerts` | root | set, test and apply each alert channel's Discord webhook; `test` resends a test message, `summary` posts the daily summary now (`--dry-run` prints it) |
| `fleet rebuild` | root | update to the latest release (or the branch it follows) and apply it |

## Repository layout

```
fleet/
├── flake.nix                 inputs: nixpkgs 26.05, Anthropic's and Matt Pocock's skills
├── flake.lock                the pinned flake inputs (maintained by CI)
├── cliff.toml                release notes and versions, from Conventional Commits
├── install.sh                Ubuntu/Debian → NixOS, via nixos-infect
├── pkgs/                     the agents fleet packages from their releases (orca, claude-code, agent-browser, gcx) and its Orca plugin (orca-otel-exporter), one source.json each, bumped by CI
├── nix/
│   ├── module.nix            the machine: users, Orca, Tailscale, firewall, services
│   ├── monitoring.nix        OpenTelemetry Collector, Prometheus, Loki, Tempo, Grafana, Claude Code telemetry
│   ├── plan-usage.sh         sends each context's subscription usage (from Orca) to the collector
│   ├── github-stats.sh       sends how the crews' repositories do on GitHub to the collector
│   ├── monitoring/dashboards/ Grafana dashboards, written in Nix
│   ├── monitoring/alerts.nix Grafana's alert rules and their Discord channels
│   ├── daily-summary.sh      posts the last day's summary to Discord
│   ├── vitest-queue/         limits how many vitest runs of a context go at once, loaded into Node
│   ├── session-cleanup.sh    removes the folders old agent sessions left in /tmp
│   ├── fleet.sh              the fleet command (packaged by Nix)
│   ├── crew.sh               fleet crew: the crews of Orca bots on this machine
│   ├── crew-guard.sh         Claude Code hook: who may sign off and merge in a bot crew
│   └── setup-user.sh         installs Orca's skills, Claude settings, the caveman plugin and mise runtimes, removes firstmate leftovers
├── homes/
│   ├── contexts.nix          personal = claude :6768 · work = claude :6769
│   ├── claude-settings.json  merged into each user's ~/.claude/settings.json
│   ├── CLAUDE.md             installed as each user's ~/.claude/CLAUDE.md
│   ├── mise.toml             default language runtimes, installed as /etc/mise/config.toml
│   ├── skills/               installed in ~/.claude/skills, with skill-creator and some of Matt Pocock's
│   └── bots/                 generic Orca bot roles for project crews, installed at ~/.config/fleet/bots
├── tailscale/policy.hujson   tailnet access policy, applied by CI
├── tests/                    tests of the bot library, its scripts, the crew hook, fleet crew, the GitHub collector, the contexts' variables, the session cleanup, the Docker build cache limit and the vitest queue, run by CI
├── scripts/
│   ├── github-settings.sh      one-time: squash-only merges, the main ruleset, environments
│   ├── tailscale-bootstrap.sh  one-time: policy, OAuth clients, secrets
│   └── tailscale-authkey.sh    mints the single-use install key
├── .github/
│   ├── workflows/            nix: lock, lint, evaluate · packages: pull requests for new agent releases · tailscale: test, apply the policy · pr, issues: check titles and templates · release: tag and publish
│   └── ISSUE_TEMPLATE/       bug and feature forms, next to pull_request_template.md
├── SECURITY.md · CONTRIBUTING.md · CODE_OF_CONDUCT.md · LICENSE
└── docs/
```

## Documentation

| Guide | Covers |
|---|---|
| [Architecture](docs/architecture.md) | How the pieces fit, why one Linux user per context, the security model |
| [Installation](docs/installation.md) | Prerequisites, the install command, first boot, logins, pairing |
| [Configuration](docs/configuration.md) | Contexts, Orca skills, language runtimes, monitoring (options, disk use, backups, alerts and adding a rule), adding a context |
| [Workflow](docs/workflow.md) | From an idea to a merged pull request: the skills, who starts each one, and what bots can do alone |
| [Operations](docs/operations.md) | Daily use, dashboards, updates, restarts, troubleshooting |
| [Goals](docs/goals.md) | What fleet should achieve, with a check and today's value for each |
| [Bots](docs/bots.md) | Orca bots, the role library for project crews, and the workarounds to revisit as Orca changes |

## Known limits

- Orca's skills come from the Orca repo through `npx skills`, and the caveman Claude Code plugin is updated from its GitHub repo on every rebuild; those are the only parts not pinned by `flake.lock`.
- Each Orca server uses a fair amount of memory. Contabo's guide recommends 12 GB for one; with two servers and several workers, size up.

## Contributing and license

Issues and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md), and report vulnerabilities privately as described in [SECURITY.md](SECURITY.md). Released under the [MIT License](LICENSE).
