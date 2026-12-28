# Goals

What fleet should achieve, as expectations someone can check. The crew that maintains fleet measures against this page: its [efficiency analyst](bots.md#the-library) every week, its operator every day for the machine. A goal that is missed leads to a proposal; a goal nobody can measure gets a better check, or goes.

**The numbers are first proposals.** "Today" was measured on 28 December 2026. For usage, monitoring held only 30 hours of data, dominated by building the bot library, so those values say little about a normal week. Review them at the end of January 2027, with a month of data.

`usage.sh` is the efficiency analyst's script, `homes/bots/roles/efficiency-analyst/skills/efficiency-report/usage.sh`. Run it as `usage.sh --days 30 flpdorea/fleet`, without `--machine`: these goals are about the work on fleet itself. GitHub figures come from `gh`.

The [Goals dashboard](operations.md#dashboards) shows the goals that can be measured on the machine. Its targets are in `nix/monitoring/dashboards/goals.nix`: change a number in both places.

## Work quality

| Goal | Check | Today |
|---|---|---|
| `main` stays green: at least 98% of the `nix` workflow's runs on it pass | `gh run list --branch main --workflow nix --limit 100` | 88 of 89 |
| Merged work holds: at most 1 merged pull request in 10 is a revert, or a fix to something merged in the week before | `gh pr list --state merged`, by title, then by reading the fixes | At most 2 fixes in 45, no revert, since 1 December |
| A change to behavior shows its proof: every such pull request says what was run and what it showed | Read the Testing section of five, chosen at random, each month | Not measured |

## Token use

| Goal | Check | Today |
|---|---|---|
| The plan lasts the week: no weekly window ends early | The alert "Week heading over the limit" does not fire | Not firing |
| A merged pull request to fleet costs at most 10 USD of API-equivalent value | `usage.sh`: value with the crew's own chats (plain value while there is no crew), divided by the pull requests GitHub shows as merged in the same period | About 8 |
| Sessions stay light: the median request sends at most 150,000 tokens | `usage.sh`: context per request | About 165,000: **missed** |
| The prompt cache works: at least 90% of the input comes from it | `usage.sh`: input read from the cache | 96% |
| The watchers stay cheap: the crew's bots that build nothing (every one but the builder) use at most 15% of the value spent on fleet | `usage.sh`: crew value, over value with the crew's own chats | No crew yet |

## Flow

| Goal | Check | Today |
|---|---|---|
| Nothing waits unseen: no pull request is ready for review for more than three days | `gh pr list --search "draft:false"` | None waiting |
| Drafts move or close: none is untouched for a month | `gh pr list --search "draft:true"` | None. One [is open since October](https://github.com/flpdorea/fleet/pull/66), last touched on 11 December |
| Half of the pull requests merge within a day of opening | `gh pr list --state merged --json createdAt,mergedAt` | Median 1.5 hours |

## Autonomy

| Goal | Check | Today |
|---|---|---|
| Agents don't stop for permission: at most 2 permission prompts a day on fleet. Questions asked with `AskUserQuestion` don't count, since asking before the work is what the rules want | `usage.sh`: permission prompts to the owner | None |
| Agents have what they need: at most 5% of tool calls fail | `usage.sh`: tool calls, by success | 2% |

## Machine health

| Goal | Check | Today |
|---|---|---|
| No critical alert lasts more than an hour | `gcx alert state-history list --rule <uid> --from now-7d`, for each rule whose channel is `critical` in `gcx alert rules list` | None fired since monitoring started |
| The disk has room: `/` stays under 85% | The Machine dashboard, or `df /` | 84 to 85%: **on the line** |
| Memory holds: no process is killed for lack of it | The alert "Out of memory kill" | None |
| A lost machine loses at most a day of work: each context's home is backed up daily, and a restore was tried in the last three months | The operator's daily check | No backup exists ([Back up each context's home directory](https://github.com/flpdorea/fleet/issues/44)): **missed** |

## Setup freshness

| Goal | Check | Today |
|---|---|---|
| Tools are current: each pinned package is at most two weeks behind its latest release | The `packages` workflow succeeds, and none of its pull requests is older than two weeks | The workflow fails until [its GitHub App is set up](https://github.com/flpdorea/fleet/issues/118): **missed** |
| Everything installed earns its place: each skill is used at least once in 30 days, or this page says why it stays | `usage.sh`: installed skill with no recorded use, then a search of the sessions, since some uses leave no record | Needs 30 days of data |
| Workarounds end when they can: each month, someone checks whether Orca now does what [a workaround](bots.md#workarounds) replaces | The maintainer, or the efficiency analyst in a crew without one | Not started |

## Security

| Goal | Check | Today |
|---|---|---|
| No open secret or dependency alert on the repository for more than a day | `gh api repos/flpdorea/fleet/secret-scanning/alerts` and `.../dependabot/alerts` | None open |
| Nothing private becomes public: no secret, token, client or other project's name in this repository | The reviewer, on every pull request | Not measured |
| The public address answers on nothing but SSH | A port scan from outside the tailnet, each quarter | Not measured |

## Changing a goal

By pull request, like any other change here. The owner decides the numbers. A goal met with ease for three months is worth tightening or removing.
