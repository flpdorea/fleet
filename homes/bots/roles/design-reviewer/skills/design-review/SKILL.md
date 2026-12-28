---
name: design-review
description: Review a finished interface change against its design, in every state and size, and for accessibility, and report findings with screenshots. Use when a crew design reviewer is woken by a pull request, or asked whether a screen is right or accessible.
---

# Design review

1. **Scope it.** `gh pr diff <n> --repo <repo>` and the full commit SHA. Nothing users see: say so and stop. Find what it should look like: the ticket, the designer's `design.md` it names, or else the project's similar screens.
2. **Read the evidence it brings.** The pull request should already carry a "Visual validation" section with before and after screenshots. Check that it is for this commit's interface and covers the states and sizes the change affects. List what is missing.
3. **See it running.** Start a worker (`orca skills get orchestration`) in a new worktree of the project at that commit, with a spec that tells it to read the crew file your SOUL.md names, to run the app on seed data, and to:
   - follow the validator spec of the `visual-validation` skill for the views the evidence lacks, or for all of them when there is none;
   - run the accessibility checks below;
   - edit, commit, push and post nothing, leave the pull request alone, stop what it started, and send its report and screenshots back.

   Look at the screenshots yourself. A worker's "pass" is not a review.
4. **Accessibility**, on every changed screen:
   - Keyboard only: everything reachable, in a sensible order, focus always visible, dialogs keep it and give it back, Escape closes them.
   - Names: every control and image has a useful one in the accessibility tree (`agent-browser snapshot -i`), errors are tied to their field, headings and landmarks are in order.
   - Contrast: 4.5:1 for text, 3:1 for large text and controls, measured, in both color schemes.
   - Size: no loss at 200% zoom or 320 px wide; touch targets of at least 24 by 24 px.
   - Nothing told by color, sound or motion alone; reduced motion respected.
   - An automated check such as axe, if the project already has one. It finds only part of the problems.
5. **Compare with the design**: layout, spacing, texts, states, behavior. A difference that improves on the design is a question for the designer, not a failure.
6. **Report** on the item: pass or fail for that SHA; findings, worst first, each with the screen, state and size, what is wrong, what it breaks (the design, a project rule, a WCAG criterion), a screenshot's path and the likely file; and what you could not check. If the same kind of finding keeps coming back, propose a check that would catch it. Then remove the worktree you created.
