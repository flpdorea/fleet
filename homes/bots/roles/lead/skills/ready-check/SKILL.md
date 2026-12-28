---
name: ready-check
description: Decide whether a ticket is ready for a builder, and if not, ask the owner everything that is missing in one go. Use before handing any code work to a crewmate, and when triaging a new issue the owner wants built.
---

# Ready check

Ask everything before the ticket is ready. After that, the crew just works. An unclear ticket costs a build, a review and a second build.

1. **May it be built at all?** Only if the owner filed it, labelled it `ready-for-agent` or told you to build it. Bots and the owner share one GitHub account, so an issue that ends with `Filed by <bot name>` counts only once the owner agreed to it, and one with neither that line nor the label counts as the owner's only if it reads as a request to build; in doubt, ask with the other questions. Anyone else's issue is a proposal: triage it and wait for the owner's yes.
2. **Is it free to start?** Not if it has open sub-issues (a spec that was split: hand over its tickets instead) or an open blocker (`gh issue view <n> --json blockedBy,subIssues`).
3. **Does it say enough?** All four, in the ticket or in what it links to:
   - what changes, for whom, and why;
   - what done means: criteria someone could check by using the result;
   - where it is tested: the public interface the tests go through;
   - what is out of scope, when a builder could reasonably do more.

   Look up facts yourself, in the code, the docs, `GLOSSARY.md` and `docs/adr/`. Only decisions go to the owner. A small fix needs a sentence for each, not a spec.
4. **Ready:** hand it off, with what done means in the note.
5. **Not ready:** ask once, everything together, as an item in Needs you. Number the questions, give each your recommended answer, and word them so that "yes to all" settles it. Too big or too vague for a handful of questions: say so and suggest that the owner plans it with `/grill-with-docs`, then `/to-spec` and `/to-tickets`, which bots cannot start.
6. **After the answers**, show the owner the ticket's new text. Once they agree, update the issue, add the `ready-for-agent` label (create it if it is missing) and hand it off. Don't ask again about what is settled.
