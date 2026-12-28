---
name: efficiency-report
description: Report where a project's agents waste tokens, time or attention and where the work drifts from its goals, from measured figures, with at most three proposals. Use on the efficiency analyst's weekly run, when an alert says usage or cost is unusual, or when the owner asks what is slow, expensive, unused or not working as intended.
---

# Efficiency report

1. **Measure.** Run `bash <this skill's folder>/usage.sh <owner/repo>`, with `--days 1` for an alert. Add `--machine` only when the project is the setup of the agents themselves, so that every session on the machine is its result. Read figures only this way: it returns totals, while a query of your own can return the text of other contexts' conversations.
   - `with data` shorter than `asked` means the period is shorter than it looks. Say so, and compare rates (per pull request, per day), never totals.
   - Values in USD are what the tokens would cost on the API. On a subscription they measure use, not a bill.
   - Exit code 1 or 3: report which figures are missing. Never fill one in.
2. **Read the goals.** The project's goals page is `docs/goals.md`, or what its README names. For each goal, take today's value the way the page says. Without a page, compare with last week in memory/efficiency.md, and make a goals page your first proposal.
3. **Look at the flow** since the last report, with `gh`: pull requests merged and how long each waited, checks that failed and why, reverts and fixes to something merged shortly before, items that came back to a builder or waited on the owner (`orca bot item list`).
4. **Follow the figures that moved**, or that miss a goal, to a cause. At most five sessions, the most expensive first; take their prompts and tool names with `jq` before reading more. Look for:
   - **waste**: the same file read again and again, output that nobody used, work done twice, a costly model or effort on a simple job, a context that kept growing when a new session would do;
   - **waiting**: on you, on checks, on a review, on a crewmate with a full queue;
   - **skills**: one that should have been used and was not, one used where it doesn't fit, one with no use for a month. A skill only the owner can start is not misfiring because nobody typed it;
   - **corrections** the owner gave more than twice, and mistakes that happened more than once;
   - **drift**: something the README, the docs or the goals page promise and the project no longer does.
5. **Choose at most three proposals**, the largest gain first. Each has: what happens now, with its figure; the change; what it should gain, and what it could make worse; how next month's figure will show whether it worked. Prefer removing something to adding something, and a check to a rule. A cause seen once, or in less than a week of data, is a note to watch, not a proposal. None is a good answer.
6. **Report** in your chat, on one screen:
   1. What this crew used, you first: value, and its share of the project's. Name what the figures leave out, such as workers not tagged with their bot.
   2. The goals: met, missed, not measurable, with the value of each one missed.
   3. The proposals, each also an item in Needs you.
   4. What became of the earlier ones: accepted, declined, and whether the gain showed.
7. **After the owner's yes**, reassign the item to the lead with the change, its evidence and what done means, worded for a public reader: figures of this project only. A change to an agent's global setup, a role or a crew rule belongs to the fleet repository: in another project's crew, tell the owner instead.
8. **Record** in memory/efficiency.md: the date, the figures you compare each week, each proposal with the answer, and its result a month later. Don't propose again what the owner declined, unless its figure got clearly worse.

**Know when to stop.** If the owner accepted none of your proposals in two months, or you cost more than the accepted ones saved, open the next report with that and suggest retiring you, or running monthly.
