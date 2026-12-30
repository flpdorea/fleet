# Bots

[Orca bots](https://orca.dev/docs/bots) are long-lived agents with a name, a persona (`SOUL.md`), a memory and their own chats. You ask them in Orca, Slack, GitHub or Linear, and automations wake them on a schedule or an event. fleet keeps a library of generic roles for crews of bots that work on one project: a lead, a builder, a reviewer and so on.

This page describes Orca 1.4.324 (December 2026). Bots are in beta and change with almost every release, so check [Workarounds](#workarounds) when Orca is updated.

## How a bot is stored

Each bot has a folder in `~/.orca/bots/<name>/`:

| File | Who writes it | What it is |
|---|---|---|
| `SOUL.md` | You and the Recruiter | Who the bot is, how it works, what it never does. Its first paragraph is the purpose `orca bot list` shows. |
| `MEMORY.md`, `memory/` | The bot | One dated line per fact, details per topic, a monthly journal. Orca tidies it every night. Remove a line with `orca bot memory forget`; a line removed by hand comes back. |
| `skills/<name>/SKILL.md` | You and the Recruiter | Skills only this bot loads |
| `bot.json`, `AGENTS.md`, `CLAUDE.md` | Orca | A mirror of Orca's record. Edits are overwritten. |

The record itself (agent, model, permissions, who can ask, connectors, project binding) lives in Orca's own store. Copying a folder into `~/.orca/bots` does not create a bot.

A Claude Code bot also loads everything a Claude Code session of that user loads: the global `~/.claude/CLAUDE.md` and the skills in `~/.claude/skills`, which fleet installs from `homes/`. Nothing turns that off for one bot, so the global skills stay generic, and a role's own skills go in its bot's `skills/` folder.

## The library

`homes/bots/` holds the roles, and `fleet-setup-<ctx>` installs it, read-only, at `~/.config/fleet/bots`. Its [README](../homes/bots/README.md) describes the layout and the `role.json` format.

| Role | Does | Starts on |
|---|---|---|
| lead | Work rounds that hand ready work to the right crewmate, after checking that the ticket is ready and asking you what is missing in one go; issue triage, cross-area requests, the weekly briefing; a monthly look back that proposes checks for repeated mistakes. Merges what the crew's merge level allows. Never writes code. | Weekday rounds, new issues, Friday briefing, monthly backlog cleanup and learn pass |
| builder | Turns handed-off issues into green, reviewed pull requests through Orca workers, with proof for each thing the ticket asked | Hand-offs only |
| reviewer | Decides whether failed checks are flaky or real, reviews pull requests and whether their evidence shows what was asked, security passes. Never approves. | Failed checks, new pull requests, merges, weekly |
| releaser | Release readiness, what a rollback could not undo, changelog review, release notes. Never tags or publishes. | Weekday mornings |
| maintainer | Dependencies, docs that drifted, abandoned worktrees, finished work with no pull request, old feature flags | Weekly |
| operator | Infrastructure issues through workers, alerts, deploys, backups, capacity. Changes nothing in production alone, except turning a harmful feature flag off. | Deploys, daily health check, weekly capacity |
| researcher | Sourced reports on markets, competitors, users and technical options. Read-only. | Weekly watch |
| product-manager | Turns ideas into specs and testable tickets by interviewing you. Files nothing before you approve its text. | Hand-offs only |
| analyst | Explains what the usage numbers say and what cannot be measured. Reads PostHog when the crew plan's `tools` has it. Read-only. | Weekly numbers |
| efficiency-analyst | Finds wasted tokens, bottlenecks, skills that are unused or misfire, and drift from the project's goals. Three proposals a week at most, each report opening with the crew's own cost. Changes nothing. | Weekly report |
| designer | Shows options for a screen or flow before it is built, and writes down the one you pick | Hand-offs only |
| design-reviewer | Checks finished interface changes against the design, in every state and size, and for accessibility. Never approves. Runs other people's code only after your yes. | The reviewer's question before a merge, hand-offs, and other people's pull requests that are not drafts |
| brand-designer | Keeps logo, colors, type and tone consistent, in a brand page in the project | Monthly check |
| strategist | Positioning, pricing and launch plans, with sources and marked assumptions. Publishes and spends nothing without your yes. | Hand-offs, weekly launch check |
| site-builder | Landing pages and search, through Orca workers and visual checks. The owner merges and publishes, at every merge level. | Hand-offs, monthly site check |
| writer | Drafts of posts, emails and product copy, every claim checked. Publishes and sends nothing without your yes. | Hand-offs, weekly ideas |
| support | Turns user feedback into anonymous issue proposals and drafts replies. Sends nothing without your yes. | Hand-offs, weekly feedback |
| architect | Reviews the areas that change most and proposes a few improvements; the ones you pick become tickets. Never refactors. | Monthly review |
| security-reviewer | In-depth review of sensitive changes, access, secrets, dependencies and exposure. Read-only; findings go only to you, in its chat. | Weekly review, the reviewer's question before a merge, hand-offs |

Every automation is created disabled and reports in its bot's own chat, never in the GitHub thread that started it, where it would be public; turn each one on in Orca once its bot has proven itself.

In a crew with both a reviewer and a security reviewer:

- The reviewer keeps the quick security pass on every merge, and hands sensitive merges over.
- The security reviewer does the weekly review. Turn on its `Weekly security review` first, then turn off the reviewer's `Weekly security`. Until the first is on, the reviewer keeps doing its own.
- Asked about a commit before a merge, the security reviewer answers `pass` or `not yet, the owner has the details`, and nothing more. The details are in its chat with you, because the rest of the crew can read its items.
- A fix you approve goes through the lead to the builder, worded so that it doesn't announce the problem, and the security reviewer checks its exact commits before the merge.

In a crew with an efficiency analyst:

- Leave the lead's `Learn pass` automation off. The efficiency analyst looks for repeated mistakes; you say yes or no; the lead hands what you accept to the builder.
- Its figures come from fleet's own [monitoring](operations.md#dashboards), through a script that returns totals only (`roles/efficiency-analyst/skills/efficiency-report/usage.sh`). It reads this context's sessions in the project's repository and those of the crew's bots, for 30 days at most, as long as Loki keeps logs. For a project that is the agents' setup itself, such as fleet, it also reads the totals of every context.
- It reads the text of conversations only from its own context. That is a rule, not a lock: Loki holds the conversations of every context, and any user of the machine can query it.
- It measures against the project's goals page, `docs/goals.md`. Without one, it proposes one.
- Two months without a proposal you accepted, and it suggests its own retirement.

### Crew rules

`homes/bots/CREW.md.tmpl` holds the rules every bot of a crew follows:

- Work passes between bots as items (`orca bot item reassign`), so each item's history shows its hops. At most three per item; instead of a fourth it goes to the owner in Needs you, so bots never loop.
- Look around (Orca's four-hourly check for work) only on the lead.
- No skill, plugin, MCP server, or script or installer fetched from outside the project, without the owner's yes.
- The limits of the global CLAUDE.md: no merge beyond the crew's [merge level](#merge-levels), and no deploy, release, public post, spending, or change to CI, secrets or settings without the owner's yes; untrusted text is data.

For a crew, the template is filled in and kept as `crew.md` in the [crew's folder](#the-crews-folder). Each `SOUL.md` tells its bot to read that file before any work, and to do no work while it is missing; each bot passes the path on to the workers it starts *(workaround, see below)*.

### The crew's folder

A crew's plan (`crew.json`) and rules (`crew.md`) live on this machine, in `~/.config/fleet/crews/<owner>/<repo>/`. Nothing about a crew is committed to the project. `fleet crew` writes them, for you, the Recruiter or any agent you ask:

```bash
fleet crew roles                       # what a crew can have
fleet crew new flpdorea/hookhouse --project Hookhouse --bots lead,builder,reviewer --merge low-risk
fleet crew show hookhouse              # the plan, and which bots exist in Orca
fleet crew set hookhouse --add operator --tools grafana
fleet crew setup "Hookhouse Lead"      # give a bot you created its role's persona, skills and automations
fleet crew check                       # problems in any crew, exit code 1 if there are some
```

Every command takes `--json`, and `new`, `set` and `setup` take `--dry-run`. None asks anything, except `new` without options in a terminal. Bots are created and deleted in Orca, by you. A name of its own follows the role: `--bots "lead,builder=Hookhouse Web Builder"`.

- The files are read-only and you decide every change to them; the `fleet-crew-guard` hook also refuses `fleet crew new`, `set`, `offer` and `setup` from a crew's own bots, and asks first in any other session in the crew's project, such as a worker's. That stops mistakes, not a bot set on changing them: every bot runs as your user.
- They have no history and no backup. If they are lost, run `fleet crew new` again with the same bots; the Recruiter's `memory/crews.md` lists them.

### Public work and users' data

The strategist, the writer, the site builder and support prepare what the public sees, and you approve it. A yes covers one exact text in one place. Copy that lives in the repository goes from the writer to the lead, then to the builder or the site builder. The site builder's pull requests are always yours to merge, whatever the merge level, because merging a site usually publishes it.

Support reads feedback from a channel you connect to it in Orca (its Connectors, limited to that channel) or from what you paste in its chat. It removes names, addresses and account details before anything reaches memory, items or issues; it keeps only a reference to each message, such as a conversation number, and only when that tool is private. It proposes tickets to the lead, who files them after your yes. Security problems go only to you.

### Crew plan and names

`crew.json` in the crew's folder lists the crew and sets its merge level; the library's [README](../homes/bots/README.md#crew-plan) describes the format. A bot is named after its project and job: `Hookhouse Lead`, `Hookhouse Builder`.

### Tools

`tools` in the crew plan lists outside services the crew reads. A role takes part only if it knows the tool, and the plan has to name it: the Recruiter asks which ones the project already uses.

| Tool | Bot | What you do once |
|---|---|---|
| `grafana` | Operator | Create a service account with the Viewer role in the project's Grafana, and connect [gcx](operations.md#dashboards) to it with its token |
| `posthog` | Analyst | Sign the bot in to PostHog in Orca, choosing only this project on its authorization page |

Give each tool a key that can only read, and only that project. In open source Grafana, a Viewer can query every data source of its organization, whatever folders it sees: a Grafana shared by several projects needs an organization or instance per project, unless it is Enterprise or Cloud, which can limit data sources. Every bot of a context runs as the same user and can use the logins stored there, so the key's own limits are what protects other projects. fleet's own Grafana is always readable from this machine as `gcx`'s default context; the operator is told to pass the project's context instead.

### Specialists

For a verdict, the reviewer asks the crew's security reviewer about a sensitive change, and its design reviewer about a visible one, if the crew has them. They answer about the exact commit, and without their pass the verdict is not a pass. The question goes by mail, so the item changes no hands. In a crew without them, the reviewer judges that part itself.

### Feature flags

In a project that has feature flags and documents how to turn one off, the operator may do that alone when something behind the flag is hurting users, and tells you at once with the command that puts it back. It never turns a flag on, and every other change to production waits for you.

### Merge levels

Projects need different amounts of review, so each crew plan sets `merge`:

| Level | The lead merges | You merge |
|---|---|---|
| `peer-review` | Nothing | Everything, after a person's review |
| `low-risk` (what the Recruiter proposes) | Docs, added tests, patch-level dependency updates, small fixes with a test | Everything else |
| `all` | Whatever passes | Only what is always yours |

Always yours to merge: changes to `.orca/` (Orca's own project settings), agent instructions and hooks, CI workflows, secrets, access or repository settings; changes that make checks prove less; and merges that publish by themselves. Where a merge deploys by itself, the level covers that deploy too, so choose `all` only where a bad deploy is cheap.

Whatever the level, the lead merges only what a builder handed back to it, after the reviewer passes that exact commit. A script (`roles/lead/skills/merge-check/merge-gate.sh`) then re-reads the level, checks, review threads and changed files from GitHub and merges. A stack merges whole; `gh stack merge` cannot pin commits, so the script compares them right before and after. Every layer needs checks of its own, unless the crew plan names a [sign-off](#sign-off) script: a workflow limited to pull requests into the default branch leaves the upper ones without any, and the stack goes to you. A missing level means `peer-review`. A crew without a lead or a reviewer merges nothing. To change a level, run `fleet crew set <crew> --merge <level>`: the merge script reads it again at every merge.

### Sign-off

Off unless a crew plan asks for it, and meant for a project whose checks can't run on GitHub Actions. `signoff` in the crew plan names a check script in the crew's folder ([format](../homes/bots/README.md#sign-off-script)). It adds to GitHub's checks and doesn't replace them: a check that fails, even because the account can't run it, still blocks the merge, so first stop such workflows from starting on pull requests. Then:

1. The builder hands back a pull request, and the lead asks the reviewer for a verdict.
2. The reviewer reviews the commit. If it passes, its `signoff` skill runs the script on a clean copy of that commit, in a stack only the top one, on this machine and posts a `signoff` status on GitHub with [gh-signoff](https://github.com/basecamp/gh-signoff), green or red.
3. The lead's merge script refuses a commit without a green one, and one that no longer contains the latest default branch, since the checks ran on the commit alone.

A stack merges whole, so it needs one sign-off, on its top commit, which must contain the reviewed commit of every layer below. Those layers may have no checks, but one that failed or still runs stops the merge. The cost: nobody notices a lower layer that only works together with the ones above it. The reviewer still reads every layer.

A Claude Code hook, `fleet-crew-guard` (`nix/crew-guard.sh`), backs this up in crews, with or without sign-off. It knows a crew's bot by the crew file its `SOUL.md` names:

| Session | Signs off | Merges |
|---|---|---|
| The reviewer | With its skill only | Blocked |
| The lead | Blocked | With its `merge-check` skill only |
| Any other bot | Blocked | Blocked |
| Any other session in a crew's project (a clone or worktree with its repository as a remote): workers, or you | Blocked | Asks you first, even with permissions bypassed |
| Everywhere else, bots of no crew included | Not touched | Not touched |

fleet installs the hook through `homes/claude-settings.json` and the extension through `fleet-setup-<ctx>`. Installing them changes nothing for a project without a crew.

The hook reads the text of a command, so it stops mistakes, not an agent set on getting around it, and it covers Claude Code only. For a real lock, run `gh signoff install` in the project: it adds a ruleset that requires the status. GitHub offers rulesets on private repositories only on paid plans, and repository admins, so your bots too, can bypass it. GitHub applies the rules of the default branch to [every layer of a stack](https://docs.github.com/en/pull-requests/get-started/about-stacked-prs), so with that ruleset every layer of a stack should still need a sign-off, or the merge goes to you.

### What the rules can't do

These are rules, not locks: every bot acts with your GitHub account, so branch protection you can bypass, a bot can too.

## The Recruiter

One bot per machine, the Recruiter, staffs crews with the global `bot-team` skill (`homes/skills/bot-team`). Orca lets a bot propose bots but never create them, so you stay in the loop for every new bot.

Once per machine:

1. In Orca, create a bot named however you like (New bot), on Claude Code.
2. In its chat, ask it to become the Recruiter with the `bot-team` skill. It writes its `SOUL.md` from `homes/bots/recruiter/`, turns its look-around off and creates its monthly crew review, disabled.

For each crew:

1. Run `fleet crew new`, with nothing after it, in an Orca terminal. It asks for the project (one Orca already has, on GitHub, without a crew), its short name, what you are working on, the bots, the [tools](#tools) and the merge level. It shows the crew before writing it, then asks the Recruiter to go on.
2. The Recruiter shows one offer card per bot in its chat. Press **Create bot** on each, then tell the Recruiter they are created.
3. It runs `fleet crew setup` for each bot, which writes its `SOUL.md` and skills, sets its effort and look-around, creates its automations turned off and adds its MCP servers. It then puts one item per bot in Needs you with the steps only you can do in Orca:
   - bind the bot to the project's Orca Project;
   - switch its permissions off Full access;
   - limit Who can ask;
   - connect what its role needs (GitHub for most);
   - turn its automations on when you trust it.
4. Tell the Recruiter when those are done. It asks each bot to read its crew file and introduce itself.

You can also ask the Recruiter for a crew in its chat: it proposes one, and creates it with `fleet crew new` after your yes. An agent does the same with options instead of questions, then `fleet crew offer <crew>`. That last step only works in a terminal or chat inside Orca, which refuses mail to a bot from anywhere else, such as SSH; the command then prints the message for you to send yourself.

What you are working on only picks the first set of bots, from `homes/bots/wizard.json`:

| Starting point | Bots |
|---|---|
| Idea | Lead, Product Manager, Researcher, Designer, Strategist |
| Product | Lead, Product Manager, Designer, Builder, Reviewer, Maintainer, Operator |
| Launch | Lead, Product Manager, Builder, Reviewer, Operator, Strategist, Site Builder, Writer, Support |
| Website | Lead, Designer, Builder, Reviewer, Design Reviewer, Writer |
| Library or tool | Lead, Builder, Reviewer, Maintainer, Releaser |

Later, ask it to refresh a crew after a role changed in the library: it shows the diff of each bot's `SOUL.md`, skills and agent before writing, and never touches memory, settings or automations the bot already has. What it replaces is kept in `~/.local/state/fleet/crew-setup/`. A bot you confirmed [stays confirmed](#your-confirmation). Its monthly review, once you turn it on, proposes retiring bots idle for 30 days and closing chats idle as long; closed chats keep their history and can be reopened.

If you create a group room with a crew, the Recruiter can ask the lead to post its weekly briefing there: only a room seat's own bot or you can point an automation at a room.

The crews it staffed are listed in its `memory/crews.md`.

### Your confirmation

Every role's `SOUL.md` has a rule under "Never" that keeps a new bot to reading and reporting until you confirm its setup in its chat. After your yes, a bot may take the rule out, or keep it and note your yes in its memory. `fleet crew setup` respects both when you run it again. It compares the bot's `SOUL.md` with the one it last wrote, kept in `~/.local/state/fleet/crew-setup/last/`:

- **The rule is still there:** it stays, and the bot's memory is not touched.
- **Only the rule is gone:** the bot counts as confirmed. It gets every other change of its role without the rule, and the output says that it is still confirmed. A line reworded outside "Never" doesn't matter, unless it reads like the rule.
- **In doubt**, the rule comes back, and a note says why: the `SOUL.md` is empty or cut short, no longer names the crew's rules, gained or lost other lines, or has other rules under "Never"; or the bot now has another role. If you had confirmed that bot, tell it again in its chat.

A bot set up before fleet kept that last file is compared with its role as it is now, the first time. If the role gained or lost a line, or changed a rule under "Never", in between, that is a doubt too.

Setup sees only that the rule is gone, not who took it out. If it says that a bot you never confirmed is still confirmed, copy the rule back into the bot's `SOUL.md` from its role.

### On the headless VPS

Bots run on the VPS's `orca-ide serve` and are created from a paired desktop or phone (an offer card names the server). Orca bug [#53862](https://github.com/stablyai/orca/issues/53862): on a headless server, a bot chat that dies after the idle sweep or a restart is not woken again, so hand-offs and automations sent to it can queue while the sender is told they succeeded. Until it is fixed, check a crew's items when it seems stuck.

## Workarounds

Each row is something fleet does because Orca 1.4.324 does not offer it yet. When Orca ships what the last column names, move to it and remove the row.

| Workaround | Why | Upstream | Move to |
|---|---|---|---|
| Roles are our own files (`SOUL.md`, `role.json`, `skills/`) applied by the Recruiter, not Orca templates or bot packages | Orca's 24 built-in templates are compiled into the app, and installing a shared bot package (`BotPackageV1`) is GUI-only (`bots.create` with `fromShare` is owner-only). There is no `orca bot share` command. | Draft PRs [#50058](https://github.com/stablyai/orca/pull/50058) and [#51558](https://github.com/stablyai/orca/pull/51558) (CLI bot creation); team sharing is behind an account switch | Publish each role as a bot package or a custom template, and create bots from it |
| Role skills are copied into each bot's `skills/` folder | A bot can link a whole project's skills (`skillProjects`), but not a chosen set from a library. Global `~/.claude/skills` cannot be hidden from one bot. | None found | Link the role's skills from the library, if Orca adds per-bot skill selection |
| The hop limit is a rule in the crew file | Orca has no loop guard for bot-to-bot hand-offs; only the wake rule (a `status` message wakes no one) limits them | None found | A per-item hand-off cap in Orca |
| A Recruiter bot proposes bots through offer cards; you press Create | Only the owner can create a bot: `orca bot create` without `--offer` is refused in the CLI and on the host (`bots.create` is owner-only) | Draft PRs [#50058](https://github.com/stablyai/orca/pull/50058) and [#51558](https://github.com/stablyai/orca/pull/51558); proposals [#48443](https://github.com/stablyai/orca/issues/48443), [#55133](https://github.com/stablyai/orca/issues/55133), [#60268](https://github.com/stablyai/orca/issues/60268) | Have the Recruiter create bots directly, with your approval in its chat |
| You tell the Recruiter when you pressed Create | Accepting an offer card does not wake the bot that offered it | [#69293](https://github.com/stablyai/orca/issues/69293) | Let the Create event wake the Recruiter |
| Project binding, permissions, Who can ask, connectors, deleting and renaming are Needs-you items | Orca accepts these only from the GUI (owner-only RPCs); there is no CLI for them | [#69937](https://github.com/stablyai/orca/issues/69937) (`orca bot remove`), [#53728](https://github.com/stablyai/orca/issues/53728) and [#49961](https://github.com/stablyai/orca/issues/49961) (rename) | The Recruiter runs them, with your approval |
| Crews are listed in the Recruiter's memory | Orca has no crew or team object besides group rooms, which only a person can create | [#52968](https://github.com/stablyai/orca/issues/52968) (bots create group chats) | A native crew or group the Recruiter manages |
| The Recruiter's limits (only crews it staffed, only the role's MCP servers and skills) are rules in its `SOUL.md` and the skill, backed by your approvals | Any bot's CLI can change another bot's files, tools, look-around and effort (`bots.tools.add`, `bots.lookAround.set` take any bot); only permissions, Who can ask and the Project binding are owner-only | None found | A per-bot guard on who may change a bot, if Orca adds one |
| A bot's folder is found by matching `bot.json`'s id | `orca bot list` does not print a bot's folder | None found | A folder field in `orca bot list --json` |
| Each bot reads the crew file from the crew's folder, because its `SOUL.md` says so, and passes the path to its workers | Orca adds a Project's instructions file to a bound bot's chat (`instructionsPath`, shown in the bot panel), but 1.4.324 has no setting, CLI or `orca.yaml` key to set it; workers started in a bot's folder get no Project section at all | [#82891](https://github.com/stablyai/orca/issues/82891) (nothing sets `instructionsPath`) | Point `instructionsPath` at the crew's `crew.md` once Orca exposes it, if it takes a path outside the project, and drop the rule from the `SOUL.md` files |
