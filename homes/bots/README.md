# Bot library

Generic roles for crews of [Orca bots](https://orca.dev/docs/bots), the bots that work on a project from Orca: triage, builds, reviews, releases. The `bot-team` skill, run by a Recruiter bot, turns them into a crew for one project. Nothing here is project-specific; a crew gets its project, repository and names when the Recruiter sets it up.

`fleet-setup-<ctx>` installs this folder, read-only, at `~/.config/fleet/bots`.

Some of this works around what Orca does not offer yet; [docs/bots.md](../../docs/bots.md#workarounds) lists each workaround with the upstream change that would replace it.

## Layout

| Path | What it is |
|---|---|
| `crew.example.json` | A crew plan: who is in a crew and what it may merge. Each crew has its own, `crew.json` in the [crew's folder](#crew-folder). |
| `CREW.md.tmpl` | The rules every bot of a crew follows. Filled in, it becomes `crew.md` in the [crew's folder](#crew-folder); each bot's `SOUL.md` tells it to read that file before any work. |
| `roles/<role>/SOUL.md` | The bot's persona and limits, written to `~/.orca/bots/<folder>/SOUL.md` |
| `roles/<role>/role.json` | The rest of its setup: offer text, agent, effort, look-around, automations, MCP servers, extra steps for the owner |
| `wizard.json` | What `fleet crew new` shows: the starting points with their roles, the order of the roles, and the name of each tool |
| `recruiter/` | The Recruiter's own `SOUL.md` and `role.json` |
| `roles/<role>/skills/` | Skills only this role needs, copied to the bot's own `skills/` folder. Skills every agent uses stay in `homes/skills`. |

## Placeholders

`SOUL.md`, `CREW.md.tmpl`, and the purpose and automation prompts in `role.json` use these, filled in by `fleet crew`:

| Placeholder | Value |
|---|---|
| `{{name}}` | The bot's name, such as `Hookhouse Builder` |
| `{{project}}` | The project's short name, such as `Hookhouse` |
| `{{repo}}` | Its GitHub repository, `owner/name` |
| `{{checkout}}` | Its local checkout on this machine |
| `{{crew}}` | The [crew's folder](#crew-folder), as a full path |

## Crew folder

A crew's files live on the machine its bots run on, in `~/.config/fleet/crews/<owner>/<repo>/` (the GitHub repository's name, in lower case), and never in the project's repository:

| File | What it is |
|---|---|
| `crew.json` | The [crew plan](#crew-plan) |
| `crew.md` | The crew rules, `CREW.md.tmpl` filled in |
| the script `signoff` names | Only with a [sign-off](#sign-off-script) |

`fleet crew` writes the plan and the rules (`fleet crew help`). The folder and its files are read-only, so a bot can't change them by mistake. Only the owner decides a change to them. fleet makes no backup of them.

## Crew plan

`crew.json` in the crew's folder says who is in a crew and what it may merge. `fleet crew new` and `fleet crew set` write it, and the bots read it.

```json
{
  "project": "Hookhouse",
  "repo": "flpdorea/hookhouse",
  "checkout": "/home/me/projects/hookhouse",
  "merge": "low-risk",
  "tools": ["grafana"],
  "bots": [
    { "role": "lead", "name": "Hookhouse Lead" },
    { "role": "builder", "name": "Hookhouse Builder" },
    { "role": "operator", "name": "Hookhouse Operator" }
  ]
}
```

- `checkout` is the project's clone on this machine, as Orca has it.
- `tools`, optional, lists the outside services the crew uses, by the names in [Optional tools](#optional-tools). Missing means none.
- `merge` is `peer-review`, `low-risk` (what the Recruiter proposes) or `all`; missing means `peer-review`. `CREW.md.tmpl` defines what each allows.
- `signoff`, optional, names a script in the crew's folder that runs the project's checks, for a project whose checks don't run on GitHub. With it, nothing merges until the reviewer has run it on the exact commit, in a stack the top one, and signed it off. Leave it out, as most projects should, to rely on GitHub's checks. The sign-off adds to those, it doesn't replace them: a failed GitHub check still blocks a merge, so first stop the workflows that can't run from starting on pull requests. See [Sign-off script](#sign-off-script).
- `role` is a folder of `roles/`. `name` is the project followed by the role's `title`, so names say what a bot does and stay unique on the machine. Two bots of one role add a word: `Hookhouse Web Builder`.

## Sign-off script

The script `signoff` names, such as `signoff`, is an executable in the crew's folder that runs every check of the project and exits 0 only if all pass. The reviewer's `run-signoff.sh` runs it:

- in a clean clone of the commit, as the folder it starts in, with nothing installed yet;
- with a clean environment: the usual login variables, `DOCKER_HOST`, an empty `TMPDIR` that is removed afterwards, and `CI=true`. Tokens and other variables are not passed on, but it runs as the context's user, not in a sandbox;
- one at a time per user, stopped after 90 minutes, with its output in `~/.cache/fleet-signoff/logs` for 30 days.

It must clean up what it starts outside its folder, containers and volumes above all:

```bash
#!/usr/bin/env bash
set -euo pipefail
export COMPOSE_PROJECT_NAME=signoff-$$
trap 'docker compose down --volumes --remove-orphans' EXIT

docker compose up --detach --wait
npm ci
npm run lint
npm test
```

The owner puts it in place by hand, since the crew's folder is read-only and only a crew that needs it has one:

```bash
crew=~/.config/fleet/crews/<owner>/<repo>
chmod u+w "$crew" "$crew/crew.json"
install -m 555 <your script> "$crew/signoff"
plan=$(jq '.signoff = "signoff"' "$crew/crew.json") && echo "$plan" >"$crew/crew.json"
chmod a-w "$crew" "$crew/crew.json"
```

It is outside the repository, so no pull request can change it. If it calls scripts elsewhere in the repository, a pull request that weakens those is the owner's to merge, by the reviewer's judgment.

## role.json

```json
{
  "role": "builder",
  "title": "Builder",
  "summary": "Turns tickets into finished PRs",
  "purpose": "One sentence: the offer card's purpose and the first line of SOUL.md.",
  "agent": "claude",
  "effort": "high",
  "lookAround": false,
  "automations": [
    { "name": "Weekly upkeep", "trigger": "weekly", "time": "10:00", "prompt": "..." },
    { "name": "CI failed", "on": "github.ci_failed", "prompt": "..." }
  ],
  "mcp": [],
  "ownerSteps": ["Connect GitHub in the bot's Connectors."],
  "tools": {
    "grafana": { "ownerSteps": ["Create a read-only key for this project."], "mcp": [] }
  }
}
```

- `title` is the job title that ends the bot's name.
- `summary` is what the wizard shows next to it, in 45 characters at most.
- `trigger` takes what `orca automations create --trigger` takes: a preset (`hourly`, `daily`, `weekdays`, `weekly`, with `time` and `day`), a cron expression or an RRULE. `on` takes a `<source>.<event>`, or a list of them with filters such as `from=me`; `fleet crew setup` adds the crew's repository to each. A pull request the owner's account opens, which includes the crew's workers', starts an automation only with `from=me`, as in the reviewer's "New pull request review". Orca takes `from=me` on `github.pr_opened` only, alone or in a list such as `from=me,@dana`. A pull request's merge, close or conflicts, CI results, deployments, security alerts and finished workflow runs need no `from=` rule, also when the owner's account caused them. The owner's own pushes, comments, reviews and labels start nothing.
- Automations are created disabled, and their results go to the bot's own chat (`--results-to chat`), never to the GitHub thread that started them: an event automation would otherwise post there publicly. The owner turns each one on once the bot has proven itself.
- `mcp` lists MCP servers (`{ "name": ..., "source": <url or command> }`) added to this bot only, with `orca bot tools add`. Leave it empty unless the role cannot work without one.
- `ownerSteps` are steps only the owner can do in Orca, added to the ones every bot gets, which `fleet crew setup` prints.

- `tools`, optional, holds what the role needs only when the crew plan lists that tool.

## Optional tools

Some roles work better with an outside service that not every project has. The crew plan names the ones a project uses in `tools`, and a role says in its own `tools` what each takes:

| Tool | Role | What it reads |
|---|---|---|
| `grafana` | operator | The project's metrics, logs, traces and alerts, through `gcx` |
| `posthog` | analyst | How people use the product: events, funnels, retention, errors, through PostHog's MCP server |

For each tool in the plan, a bot whose role has an entry for it gets that entry's `ownerSteps` and `mcp`, added to the role's own; both are lists, and either may be empty. A tool the plan doesn't list is skipped, and so is one no role in the crew has an entry for.

Give a bot the least it needs: a key that only reads, limited to that one project. Where the service cannot limit a key, as open source Grafana cannot within one organization, give the project an organization or instance of its own. The owner creates the key and stores it where the tool keeps its login, never in a chat, the crew plan or a bot's memory. Bots of one user can use each other's stored logins, so the limit has to be on the key itself.

A new tool is a new key under `tools` in the roles that use it, its name in `wizard.json`, a row above, and a line in the skill that uses it saying what to do without it.

## Adding or changing a role

`tests/bot-library.sh` checks that a role is complete and listed everywhere it should be, `wizard.json` included. Keep a role narrow: one area, mostly reading and proposing. A rule every bot needs goes in `CREW.md.tmpl`, not in each `SOUL.md`. The rule under "Never" that starts with "Change anything" is the exception: it keeps a bot read-only until its owner confirms it, and `fleet crew setup` looks for it word for word to [keep a confirmed bot confirmed](../../docs/bots.md#your-confirmation). A role may add to that rule, but not reword it; the test fails if it does. After a change, ask the Recruiter to refresh the crews that use the role; it shows the diff before writing.
