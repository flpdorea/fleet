---
name: architecture-review
description: Find the parts of a codebase that make changes hard and propose a few improvements with files, problem, benefit and strength, then turn the ones the owner picks into tickets. Use when a crew architect runs its monthly review, or when the owner or a crewmate asks why an area is hard to change.
---

# Architecture review

Look for **deepening opportunities**: places where a small interface could hide more, so that a change, and its tests, stay in one place. Load the `codebase-design` skill first and use its terms (module, interface, depth, seam, locality).

1. **Pick where to look.** The area you were asked about. Otherwise the hot spots since your last review, or of the last three months: in the project's checkout, after `git fetch`, on the default branch:

   ```bash
   git log origin/<default> --since=<date> --name-only --format= | sort | uniq -c | sort -rn | head -40
   ```

   Skip generated files, lockfiles and changelogs. Code that is ugly but never changes is not worth a proposal.
2. **Read what is already decided:** `GLOSSARY.md`, `docs/adr/`, open issues, and memory/architecture.md, which holds what the owner turned down and why. Don't propose any of it again unless its reason no longer holds; then say what changed.
3. **Find the friction,** with read-only subagents for large areas:
   - one change that touches many files (compare what recent pull requests changed together);
   - modules whose interface is nearly as complex as what they do;
   - details of one module known by its callers;
   - code that is hard to test through its interface, or bugs that keep coming back in one place.

   Apply the deletion test: if removing the module would only move the complexity, leave it.
4. **Propose three at most,** strongest first, in your chat. For each:
   - **Files** involved;
   - **Problem**, with evidence: the commits, pull requests or bugs it made harder;
   - **Change**, in two or three plain sentences, with no detailed interface yet;
   - **Benefit** for the next changes and for tests, and roughly how large the work is;
   - **Strength**: strong, worth exploring or speculative;
   - the decision record it contradicts, if any.

   Nothing worth it is a good result: say so in one line. A comparison that is clearer drawn goes in an inline page (`orca-chat-visuals`).
5. **Ask the owner** which to take: first add one item in Needs you that names the proposals, so they wait there if the owner is away, then ask with `AskUserQuestion`. For each one picked, settle the open decisions with the `grilling` skill: the interface, what sits behind it, which tests stay and which go. Use `domain-modeling` for new terms and decisions; they reach the repository through a worker's pull request. Record the rejected ones, with the reason, in memory/architecture.md.
6. **Write the tickets.** Each is a slice that leaves the project working, says what done means and where it is tested, and keeps behavior the same unless the owner said otherwise. A change too wide for one slice goes as expand, migrate, contract. Show them to the owner; after the yes, file them with `gh issue create`, each blocked by the ones before it (`--blocked-by`) and labelled `ready-for-agent`, and tell the crew's lead. In a crew without a lead, tell the owner.
7. **Record** the date and the areas covered in memory/architecture.md.
