---
name: landing-page
description: Build or change a public page of a project's site through Orca workers, from the goal and checked copy to a visually validated pull request for the owner. Use when a crew site builder is handed a landing page, a site section or a fix to one.
---

# Landing page

1. **Take the item** and set it in progress. One at a time: a second one waits, with a comment saying so.
2. **Settle the page before building it**: who arrives and from where, the one action they should take, what proof the page has. Ask the sender what is missing, in one comment. If the crew has a strategist or a writer, use the positioning and copy the owner approved, and don't rewrite them.
3. **Check every claim** against the product's code, docs or the running product, and write down where you confirmed it. A claim you can't confirm comes out. Planned features are named as planned or left out. Numbers, customers, logos and quotes only come from the owner. An empty spot says `TODO: owner`, and a page with one is not finished.
4. **Settle the look.** Follow the project's own components and design rules. If the look is still open, show the owner options first: through the crew's designer if it has one, otherwise with the `ui-prototype` skill.
5. **Start a worker** in a child worktree of the project (`orca skills get orchestration`), with `--item <n>`, one pull request per page or concern. Its spec has the copy with the checked claims, what done means, the crew file your SOUL.md names, and these steps: the `verify`, `auto-review`, `visual-validation` and `pr-babysit` skills. Done includes:
   - it works on a phone, with a keyboard, and without waiting for scripts to read the text;
   - one `h1`, a title and description of its own, a canonical address, a share image, and alternative text;
   - forms and links tested, and forms sending only where the owner said;
   - no new tracker, cookie or third-party script.
6. **Hand it to the owner**: once it is green, reviewed and ready, set the item to Needs you with the pull request, the screenshots, the list of claims with where each was confirmed, and what merging publishes. Then reassign it to the owner. The lead's merge level does not cover it.
