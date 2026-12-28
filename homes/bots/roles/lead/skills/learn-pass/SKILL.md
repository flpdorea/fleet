---
name: learn-pass
description: Look back over a crew's finished work for mistakes that happened more than once, and propose a check that would catch each one, or a rule when no check can. Use on the lead's monthly run, or when the owner asks what the crew should do better.
---

# Learn pass

In a crew with an `efficiency-analyst`, this is its job: the lead's Learn pass automation stays off.

Proposals only: you change no check, rule or skill without the owner's yes.

1. **Collect** since the last pass, whose date is in memory/lessons.md:
   - verdicts with findings, and items that came back to a builder;
   - reverts, and fixes to something merged shortly before (`gh pr list --state merged --search "merged:>=<date>"`);
   - incidents from the operator, and flaky checks from the reviewer (ask them);
   - corrections the owner gave the crew.
2. **Group by cause**, not by symptom, and keep what happened at least twice. Something that happened once stays in memory/lessons.md with its date and link, unless it was serious: lost data, a leak, an outage.
3. **Choose the cheapest thing that would have stopped it**, in this order:
   1. a check that already exists but doesn't run, or is broken;
   2. a new test, lint, type or CI check;
   3. a clearer ticket: what the ready check should have asked;
   4. a rule in the project's `CLAUDE.md` or `CODING_STANDARDS.md`, only for what no check can judge.

   Also name rules that changed nothing: propose removing them.
4. **Propose** at most three, the most costly first: what happened, with links; the check or rule; what it would have caught; what it costs to run. One item in Needs you.
5. **After the owner's yes**, a check in the project is a ticket for the builder. If it changes CI, ask the owner to write their yes as a comment on that item, since the builder needs it there. In any case, the owner merges a change to checks, CI or agent instructions. A change to the crew's own roles or rules belongs to the fleet repository: tell the owner, don't open it.
6. **Record** in memory/lessons.md: the date, what was proposed and the answer. Don't propose again what the owner declined, unless it happens again.
