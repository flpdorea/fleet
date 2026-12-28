# Workflow

How work goes from an idea to a merged pull request with the skills fleet installs for every Claude Code session, and which parts a bot can do by itself. The rules are in `homes/CLAUDE.md`; [Claude Code skills](configuration.md#claude-code-skills) lists each skill and its source.

One idea holds it together: **ask everything before the ticket is ready; after that, just work.** You decide what to build and what done means. From there an agent builds, proves and reviews the change alone, and comes back with evidence.

```mermaid
flowchart LR
  subgraph you [With you]
    A["/grill-with-docs"] --> B["/to-spec"] --> C["/to-tickets"]
  end
  C -->|ready-for-agent| D[tdd<br>diagnosing-bugs]
  subgraph agent [Agent alone]
    D --> E[verify] --> F[auto-review<br>visual-validation] --> G[pr-babysit]
  end
  G --> H[Merge]
```

## 1. Decide

| You type | What happens | What it leaves |
|---|---|---|
| `/grill-with-docs` | An interview, in rounds, until no decision is open. `/grill-me` is the same without the files. | Terms in `GLOSSARY.md`, hard-to-reverse decisions in `docs/adr/` |
| `/to-spec` | Turns the conversation into a spec: the problem, user stories, decisions, where it is tested, what is out of scope | One GitHub issue |
| `/to-tickets` | Splits it into thin slices that each work end to end and fit in one session | One sub-issue per slice, with its blockers |

Use what the size calls for. A small fix needs no spec: say what you want, or file one issue. A change of a few hours needs a short interview and a ticket. The full path is for features with several parts.

A ticket is ready when it says **what done means** (acceptance criteria someone could check) and **where it is tested** (the public interface the tests go through). It then gets the `ready-for-agent` label; a spec that was split loses it, so nobody builds the whole and its slices. Claude shows you the issues before filing them.

The glossary and decision records are ordinary files in the checkout. Claude merges them through a pull request before work on the tickets starts, because agents in new worktrees see only what is merged.

These commands normally ask for `/setup-matt-pocock-skills` in each project, to learn where its issues live. fleet doesn't install that skill: `homes/CLAUDE.md` answers the question once for every project (GitHub issues, through `gh`). A project that tracks work elsewhere says so in its own `CLAUDE.md`.

## 2. Build

Claude loads these itself:

- `tdd`: one failing test, the code that passes it, then the next.
- `diagnosing-bugs`: a command that reproduces the bug comes before any theory about it. After two failed fixes, Claude stops and tests the assumption both shared.
- `codebase-design` and `domain-modeling`: a shared vocabulary for modules and for the project's own terms.
- `gh-stack`: anything too big for one review becomes a stack of small pull requests.
- `ui-prototype`: an open question about a screen is settled on a prototype first.

## 3. Prove

Each step answers a question the one before it cannot:

| Skill | Question | Who |
|---|---|---|
| `verify` | Does the real thing do what was asked? A bug's reproduction must fail before the fix and pass after it. | The agent that built it |
| `auto-review` | Is it correct? Does it match the request? Can it be broken by running it? | A second agent |
| `visual-validation` | Does it look right, and did anything else change? Web UI only. | A second agent |
| `pr-babysit` | Do the checks pass, and is every comment answered? | The agent that built it |

The evidence goes in the pull request, including what was not checked. The pull request stays a draft until all of this is done; ready for review means it is your turn.

## 4. Learn

| You type | Use it when |
|---|---|
| `/retro` | A session went badly, or better than usual. It looks for what to change in the setup, and prefers a check that catches the mistake over a rule that forbids it. |
| `/improve-codebase-architecture` | Changes in one area keep being hard. It reports modules worth deepening, and interviews you about the one you pick. |
| `/wait-what` | The last message made no sense. |

Changes to the global setup go through `self-improve`, as a pull request to this repository.

## With bots

A bot loads the same global skills as any other session, plus its role's own ([Bots](bots.md#how-a-bot-is-stored)). What differs is who starts them:

- **A bot can start** any skill Claude loads itself, such as `grilling`, `domain-modeling`, `codebase-design`, `tdd`, `diagnosing-bugs`, `writing-for-agents`, `verify`, `auto-review`, `visual-validation`, `pr-babysit`, `gh-stack`.
- **Only you can start** the typed commands: `/grill-me`, `/grill-with-docs`, `/to-spec`, `/to-tickets`, `/improve-codebase-architecture`, `/retro`, `/wait-what`. Their authors turned off starting them by a model (`disable-model-invocation`), so a bot or a worker never starts one of them by itself. You can type them in a bot's chat as in any other. When a role needs one of these steps, the library gives it a skill of its own.

In a crew, each step has a bot:

| Step | Bot | What it does |
|---|---|---|
| Decide | You, then the lead | You plan. The lead's `ready-check` lets a ticket through only if it says what done means and where it is tested; otherwise it asks you everything missing at once. |
| Build | Builder, or the site builder for public pages | Starts one Orca worker per pull request, told to use `tdd`, or `diagnosing-bugs` for a bug. The site builder hands its pull requests to you. |
| Prove | Builder's workers | `verify`, `auto-review`, `visual-validation` and `pr-babysit`. The builder hands back evidence for each thing the ticket asked. |
| Judge | Reviewer | A verdict on the exact commit, including its `proof-check`: does the evidence show what was asked? |
| Merge | Lead | Merges or asks you, as the crew's [merge level](bots.md#merge-levels) says. |
| Learn | Lead, or the efficiency analyst in a crew that has one | Monthly, the lead's `learn-pass` proposes a check for each mistake that happened more than once, or a rule where no check can work. The efficiency analyst's weekly report also covers token use, waiting and unused skills. You decide. |

## Changing it

- Our own skills are in `homes/skills/`. Matt Pocock's come from the pinned `mattpocock-skills` input; `pocockSkills` in `nix/module.nix` lists the ones installed. To change what one of them does here, write the rule in `homes/CLAUDE.md` rather than copying the skill.
- `implement`, `implement-spec`, `triage` and `code-review` from the same collection are left out on purpose: the crew's own roles, `auto-review` and Claude Code's built-in `/code-review` already cover them.
