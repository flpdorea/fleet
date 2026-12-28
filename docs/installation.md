# Installation

## Before you start

| You need | Why |
|---|---|
| A fresh Ubuntu or Debian VPS (x86_64 or aarch64) | `install.sh` converts it to NixOS with [nixos-infect](https://github.com/elitak/nixos-infect), which lists Contabo as supported. |
| Enough memory | Contabo's Orca guide recommends 12 GB for one Orca server. Two servers plus workers need more. |
| Your SSH public key on root | NixOS disables password logins. Without a key you would be locked out, so `install.sh` refuses to run. Every key on root is copied to root and to the context users on NixOS, so copy only your own. |
| A Tailscale account and an OAuth client | Orca is only reachable through your tailnet. The OAuth client lets CI apply the access policy and lets you mint the install key. |
| This repo on GitHub, public | The VPS fetches `install.sh` and the flake from it. It contains no secrets. |

### One-time repo setup

1. Push the repo to GitHub.
2. Run `scripts/github-settings.sh` (needs `gh` logged in as a repo admin). It allows only squash merges, uses the pull request title as the commit title and its body as the commit body, deletes merged branches, and adds a ruleset so `main` only changes through a pull request that is up to date with `main` (rebase it, or use **Update branch**), has every review thread resolved and whose CI passes: `nix`, `tailscale`, and the `pr` workflow that checks the title is a Conventional Commit, the template is filled in, the base is `main` (or the branch below in a stack) and, for forks, that an open issue is linked. `main` keeps a linear history. A second ruleset limits branch names to `<owner>/...`, a Conventional Commit type (`feat/...`, `fix/...`, `perf/...`), `dependabot/...` or `revert-...`. It turns on private vulnerability reporting, Dependabot alerts and fixes, and generic secret scanning; makes workflows from every external contributor wait for approval; allows only actions from GitHub or a short list, pinned by commit SHA; and turns off the wiki and projects. It also creates the `deploy`, `tailscale` and `packages` environments, which only workflow runs on `main` can use, so no pull request ever sees their secrets, and the write deploy key, stored in the `deploy` environment as `DEPLOY_KEY`, that the `nix` workflow uses to push `flake.lock`: deploy keys are the only actor allowed to bypass the ruleset.
3. Create the GitHub App that opens the package update pull requests (see [Package updates](#package-updates) below). Without it, fleet still installs, but the `packages` workflow fails whenever Orca, Claude Code, agent-browser, gcx or orca-otel-exporter has a new release.
4. Set up Tailscale (see [Tailscale access](#tailscale-access) below).
5. Wait for the `nix` workflow to pass. It creates `flake.lock` and evaluates the whole NixOS configuration. **Do not install until it is green**, so a Nix error shows up in CI rather than on the VPS.
6. Publish the first release: **Actions → release → Run workflow** on `main` (see [Releases](operations.md#releases)). The install command downloads `install.sh` from the latest release, so it fails until one exists.

### Package updates

The `packages` workflow opens a pull request for each new release of Orca, Claude Code, agent-browser, gcx and orca-otel-exporter. It opens them as a GitHub App of your own, because GitHub runs no workflows on pull requests opened with a workflow's `GITHUB_TOKEN`, so their required checks would never pass. To create the App:

1. On GitHub, open **Settings → Developer settings → GitHub Apps → New GitHub App**. Give it any free name (such as `<owner>-fleet-packages`), any homepage URL, and turn **Webhook** off.
2. Under **Repository permissions**, set **Contents** and **Pull requests** to **Read and write**. Leave everything else at **No access**, keep **Only on this account**, and create it.
3. On the App's page, note its **Client ID**, then **Generate a private key**, which downloads a `.pem` file.
4. **Install App**, on this repository only.
5. Store both in the `packages` environment, then delete the `.pem` file:
   ```bash
   gh variable set PACKAGES_APP_CLIENT_ID --env packages --body <client-id>
   gh secret set PACKAGES_APP_PRIVATE_KEY --env packages < <file>.pem
   ```
6. Run it once to check: **Actions → packages → Run workflow**. With every package current, each job ends after **Find a new release**.

### Tailscale access

The agents on the VPS run code from repos and prompts you do not fully control, so the VPS joins the tailnet as `tag:fleet`. `tailscale/policy.hujson` lets your own devices reach it but gives tagged devices no rule as a source, so the VPS cannot open a connection to your laptop or phone. The `tailscale` workflow tests that file on every pull request and applies it on merge, overwriting edits made in the admin console.

Once per tailnet, with a single browser step:

1. **Settings → Keys → Generate access token**, expiring in 1 day. Save it without echoing it:
   ```bash
   mkdir -p ~/.config/fleet && (umask 077; read -rsp 'Access token: ' t; echo; printf '%s' "$t" > ~/.config/fleet/ts-api-token)
   ```
2. From this repo:
   ```bash
   scripts/tailscale-bootstrap.sh
   ```
   It applies `tailscale/policy.hujson` (which defines `tag:fleet`), creates two OAuth clients and stores both in `~/.config/fleet/tailscale.env`, then revokes and deletes the access token. The read-write client, scoped to `policy_file` and `auth_keys` for that tag, goes to the `tailscale` environment as `TS_OAUTH_CLIENT_ID` / `TS_OAUTH_SECRET`: CI applies the policy with it on `main`. The read-only client, scoped to `policy_file:read`, goes to the repo secrets `TS_POLICY_TEST_CLIENT_ID` / `TS_POLICY_TEST_SECRET`: pull requests test the policy with it. Pull requests from forks get no secrets and skip the test. Run it after `scripts/github-settings.sh`; rerunning it only creates the clients missing from that file.

`scripts/tailscale-authkey.sh` uses that file to mint a single-use, pre-approved key tagged `tag:fleet` that expires in an hour. Tagged devices are also exempt from key expiry, so the VPS does not drop off the tailnet after 180 days.

### SSH key and config

Give the fleet its own key, with a passphrase. It opens root on a machine where agents run third-party code, and `install.sh` copies every key on root to root and to the context users on NixOS, so a shared key, or a CI or deploy key that happens to be in your agent, would end up with root there too.

```bash
ssh-keygen -t ed25519 -f ~/.ssh/fleet -C fleet
```

Then add three hosts to `~/.ssh/config`:

```sshconfig
# Root goes over the public IP: the only route until install.sh finishes.
Host fleet
  HostName VPS_IP
  User root
  IdentityFile ~/.ssh/fleet
  IdentitiesOnly yes
  AddKeysToAgent yes

# The context users go over the tailnet (MagicDNS), so they keep working
# if port 22 is ever closed to the internet.
Host fleet-personal fleet-work
  HostName fleet.YOUR-TAILNET.ts.net
  IdentityFile ~/.ssh/fleet
  IdentitiesOnly yes
  AddKeysToAgent yes

Host fleet-personal
  User personal

Host fleet-work
  User work
```

| Setting | Why |
|---|---|
| `IdentitiesOnly yes` | Offers only `~/.ssh/fleet`, never the other keys in your agent. |
| `AddKeysToAgent yes` | You type the passphrase once per session, not on every connection. |
| `HostName fleet.YOUR-TAILNET.ts.net` | The machine joins the tailnet as `fleet` (`--hostname=fleet` in `nix/module.nix`). Your tailnet name is under **DNS** in the admin console. These two hosts only resolve after install. |

### Per-VPS preparation

From your computer, copy the fleet key to root. This is the one time you type the provider's root password:

```bash
ssh-copy-id -i ~/.ssh/fleet.pub fleet
```

Install right after: until nixos-infect reboots, the provider's root password still works over SSH and the VNC console.

## Install

From your computer, in this repo, so the Tailscale key is minted locally and never written down:

```bash
ssh -t fleet "curl -fsSL https://github.com/flpdorea/fleet/releases/latest/download/install.sh | TS_AUTHKEY=$(scripts/tailscale-authkey.sh) bash"
```

| Variant | Command |
|---|---|
| One context only | add `FLEET_CONTEXTS=personal` before `bash` |
| No confirmation prompt | add `FLEET_YES=1` before `bash` |
| Different hostname | add `FLEET_HOSTNAME=name` before `bash` |
| Follow `main` instead of releases | fetch `https://raw.githubusercontent.com/flpdorea/fleet/main/install.sh` instead |
| A specific release | fetch `https://github.com/flpdorea/fleet/releases/download/v0.1.0/install.sh` |
| Without a Tailscale key | omit `TS_AUTHKEY`; run `tailscale up --advertise-tags=tag:fleet` as root after the reboot |

### What the script does

1. **Checks:** root, Ubuntu/Debian, a supported architecture, at least one SSH key in `/root/.ssh/authorized_keys`, and a valid repo.
2. **Asks you to type `nixos`** to confirm wiping the machine.
3. **Sets the hostname** to `fleet`. Contabo's default (`vmi000000.contaboserver.net`) is not a valid NixOS hostname.
4. **Writes `/etc/nixos`:** the machine's `flake.nix`, `fleet.nix` (contexts and SSH keys), the Tailscale key, and `fleet-bootstrap.nix`. nixos-infect preserves this directory.
5. **Runs nixos-infect** at a pinned commit. It installs NixOS, moves the old system aside and **reboots**.

## First boot

The machine comes back as a minimal NixOS. The `fleet-bootstrap` service then builds the full configuration from this repo, makes it the boot default and reboots into it. SSH host keys are preserved, so you will not get a host key warning.

```bash
ssh fleet
journalctl -fu fleet-bootstrap
```

Wait for `fleet: ready, rebooting into the full system`; the connection drops right after. Most of the time goes to downloading packages from the NixOS cache and the agents' release downloads. After the reboot, the context users exist, the machine joins the tailnet and both `fleet-setup-<ctx>` services run. If a step fails, the service retries every 30 seconds on its own.

Check that everything is up:

```bash
systemctl status fleet-setup-personal orca-serve-personal
tailscale ip -4
```

If the bootstrap failed, see [operations](operations.md#the-first-boot-did-not-finish).

## Sign in, per context

```bash
ssh fleet-personal
fleet login
```

`fleet login` walks you through:

| Step | How it works over SSH |
|---|---|
| Git identity | Prompts for the commit author name and email of this context. |
| GitHub | `gh auth login --web` prints a one-time code and a URL; open it on any device. Then `gh auth setup-git` makes git use it. |
| Claude | Opens Claude Code. Sign in with this context's account, then `/exit`. |

Steps that are already done are skipped, so `fleet login` is safe to rerun. Repeat with `ssh fleet-work`.

## Pair the Orca app

```bash
fleet pair
```

It prints that context's pairing link. In the Orca desktop app, with Tailscale connected: **Orca → Settings → Remote Orca Servers → Add Server**, name it (`fleet personal`) and paste the link. Repeat for `work`. Treat these links like passwords.

Orca Mobile does not take that link. For the phone, run:

```bash
fleet pair --mobile
```

It asks the running Orca server for a mobile pairing offer on its Tailscale address and prints a QR code and a link. With Tailscale connected on the phone, scan the code in Orca Mobile (**Pair**) or paste the link. Nothing restarts and paired clients stay connected.

## Dashboards

```bash
fleet dashboards
```

It prints Grafana's address on the tailnet (and, as root, the admin password). Open it from a device on the tailnet: the dashboards need no sign-in.

The Bots dashboard needs fleet's Orca plugin, orca-otel-exporter, in each context. Orca runs a plugin's code only once you approve it, so install it yourself, as each context user:

```bash
fleet plugins approve
```

It prints what the plugin may do, as Orca words it, and installs it once you answer yes. See [Orca plugin](operations.md#orca-plugin-orca-otel-exporter).

Optionally, to get alerts and a daily summary on Discord, create a webhook in each channel you want and run, as root, `fleet alerts` (see [Alerts](configuration.md#alerts)).

## Notifications on the phone

The Orca app notifies the phone itself, for example when an agent waits for you or finishes. Pair Orca Mobile with `fleet pair --mobile` (above) and allow its notifications on the phone.

## First run

In the Orca app, open the paired server, add a repo and start an agent in one of its worktrees, for example:

```
> fix the flaky login test and open a pull request
```

The agent keeps running on the VPS when you close the app. Run `fleet` on the VPS to list the other commands.
