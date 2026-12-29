---
name: crew-round
description: The lead's work round over a project. Finds work that is ready to move (unblocked issues, stalled pull requests, a red default branch, finished agent work with no pull request) and hands it to the right crewmate. Use on every scheduled round and when the owner asks what is moving or stuck.
---

# Crew round

1. **Read the crew rules** (the crew file your SOUL.md names), then `orca bot list` and, for each crewmate, `orca bot item list --bot "<name>"` for its open items.
2. **Look at the project** with `gh`:
   - the default branch's last runs (`gh run list --branch <default> --limit 5`);
   - open pull requests: drafts stalled for more than two days, red checks, review threads left open;
   - open issues with no item and no pull request, those labelled `ready-for-agent` first, then oldest first;
   - worktrees with commits but no pull request (`orca worktree ps`).
3. **Decide per finding**, smallest set first, by the roles in the crew plan (`crew.json`, next to the crew rules):
   - An item you hold that a builder handed back: continue it with the `merge-check` skill. A ready pull request on no such item is the owner's: leave it alone.
   - Code to write or fix: first the `ready-check` skill, then the builder, one item at a time, only when it has no item in progress.
   - Red checks and reviews: the reviewer. Security: the security reviewer, or the reviewer in a crew without one.
   - Dependencies, stale docs, abandoned worktrees: the maintainer.
   - Code that has become hard to change: the architect, which proposes and never refactors.
   - Release readiness: the releaser. Deploys, alerts, backups: the operator. Questions that need sources: the researcher.
   - Ideas or issues too vague to build: the product manager. Usage questions: the analyst. Token use, slow steps, skills nobody uses: the efficiency analyst. An interface still open: the designer. A look at a screen that already shipped: the design reviewer; before a merge, the reviewer asks it. Logo, colors and visuals: the brand designer.
   - Positioning, pricing, launch plans: the strategist. Public pages: the site builder. Posts, emails, copy: the writer. User feedback: support.
   - A ticket support proposes to you: don't send it back. Ask the owner, in Needs you, and file it after the yes, without personal data.
   - An improvement the efficiency analyst hands you, with the owner's yes: the builder, through the `ready-check` skill as any other work. Don't ask for the yes again, unless the crew rules want it from the owner directly, as for CI, and the item has no comment of theirs.
   - Copy the owner approved, from the writer: the site builder for a public page, the builder for the rest.
   - Work whose role the crew lacks: the owner, as an item in Needs you.
   - A decision only the owner can make: an item in Needs you, not a hand-off.
4. **Hand off** each finding as an item: add it to your own items (`orca bot item add --title ... --link <issue or PR>`), then pass it with `orca bot item reassign <n> --to "bot:<name>" --note '<goal, links, what done means, where it is tested>'`, which wakes the crewmate. For an item that already moved between bots, count its reassignments in `orca bot item show <n>` first: instead of a fourth, set it to Needs you with what was tried (`orca bot item set <n> --status needs-you --comment ...`), then reassign it to the owner.
5. **Report** only what changed since the last round, in three lines at most. Nothing changed: say nothing.
