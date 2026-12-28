---
name: efficiency-report
description: Report where a project's agents waste tokens, time or attention and where the work drifts from its goals, from measured figures, with at most three proposals. Use on the efficiency analyst's weekly run, when an alert says usage or cost is unusual, or when the owner asks what is slow, expensive, unused or not working as intended.
---

# Efficiency report

1. **Measure.** Run `bash <this skill's folder>/usage.sh <owner/repo>`, with `--days 1` for an alert, or the period a goal names (30 at most). When the project is the setup of the agents themselves, every session on the machine is its result: run it a second time with `--machine`, and keep the first run for what the project itself cost. Never write a query to the monitoring yourself: it can return the text of other contexts' conversations, while the script returns totals. The state of alerts (`gcx alert rules list`, `gcx alert state-history list --rule <uid> --from now-7d`) and a command the goals page gives are fine when they return figures.
   - `with data` shorter than `asked` means the period is shorter than it looks. Say so, and compare rates (per pull request, per day), never totals.
   - `plan window`, `skill uses` and `installed skill` lines cover all of your user's projects.
   - Values in USD are what the tokens would cost on the API. On a subscription they measure use, not a bill.
   - Exit code 1 or 3: report which figures are missing. Never fill one in.
2. **Read the goals.** The project's goals page is `docs/goals.md`, or what its README names. For each goal, take today's value the way the page says. Without a page, compare with last week in memory/efficiency.md, and make a goals page your first proposal.
3. **Look at the flow** since the last report, with `gh`: pull requests merged and how long each waited, checks that failed and why, reverts and fixes to something merged shortly before, items that came back to a builder or waited on the owner (`orca bot item list --bot "<name>" --all`, for each crewmate).
4. **Follow the figures that moved**, or that miss a goal, to a cause. Read at most five sessions, from the script's `costliest sessions` or the ones another finding names; take their prompts and tool names with `jq` before reading more. Look for:
   - **waste**: the same file read again and again, output that nobody used, work done twice, a costly model or effort on a simple job, a context that kept growing when a new session would do;
   - **waiting**: on you, on checks, on a review, on a crewmate with a full queue;
   - **skills**: one that should have been used and was not, one used where it doesn't fit, one with no use for a month. A skill only the owner can start is not misfiring because nobody typed it. Some uses leave no record, such as a skill read from its file or with `orca skills get`: search the sessions for its name (`grep -l`) before calling it unused;
   - **corrections** the owner gave more than twice, and mistakes that happened more than once;
   - **drift**: something the README, the docs or the goals page promise and the project no longer does.
5. **Choose at most three proposals**, the largest gain first. Each has: what happens now, with its figure; the change; what it should gain, and what it could make worse; how next month's figure will show whether it worked. Prefer removing something to adding something, and a check to a rule. A cause seen once, or in less than a week of data, is a note to watch, not a proposal, unless what is wrong is a check itself. None is a good answer.
6. **Report** in your chat, on one screen:
   1. What this crew used, you first: the `crew value` lines, and their share of `value with the crew's own chats`. Name what the figures leave out, such as workers not tagged with their bot. This report's own cost shows only in the next one.
   2. The goals: those missed, with their values, and those not measurable. The ones met in one line.
   3. The proposals, each also an item in Needs you.
   4. What became of the earlier ones: accepted, declined, and whether the gain showed.
7. **After the owner's yes**, reassign the item to the lead with the change, its evidence and what done means, worded for a public reader: figures of this project only. If the change touches CI, or anything else the crew rules keep for the owner's explicit yes, ask them to write that yes as a comment on the item: the builder can't act on one you report. A change to an agent's global setup, a role or a crew rule belongs to the fleet repository: in another project's crew, tell the owner instead.
8. **Record** in memory/efficiency.md, which you create the first time: the date, the figures you compare each week, each proposal with the answer, and its result a month later. Don't propose again what the owner declined, unless its figure got clearly worse.

**Know when to stop.** If the owner accepted none of your proposals in two months, or you cost more than the accepted ones saved, open the next report with that and suggest retiring you, or running monthly.
