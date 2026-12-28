---
name: proof-check
description: Check that the evidence in a pull request really shows what its ticket asked for, item by item. Use as part of every verdict, and when the owner asks whether something was really tested.
---

# Proof check

A review asks whether the code is right. This asks whether anyone saw it work.

1. **List what done means** from the ticket, one line per criterion, before reading the pull request's own story. No criteria: use the ticket's request, and say that it had none.
2. **Match each line to evidence** in the testing section or the item: a command or action and what it showed, a before and after screenshot, a test that goes through the interface the ticket names.
3. **Judge each:**
   - *Shown*: the evidence would look different if the change did not work.
   - *Claimed*: "tested", "works", "tests pass", or a test that only repeats the code.
   - *Missing*: nothing, or listed under "Not checked".

   For a bug, the same reproduction must fail without the change and pass with it.
4. **Run one yourself**: the criterion that matters most, or the one with the weakest evidence, in a scratch worktree at the reviewed commit, on fake data, never against production. Remove it afterwards. If the result differs from the claim, distrust the rest and run more.
5. **Report** one line per criterion. A criterion that is claimed or missing is a finding, unless the pull request says why it can't be shown and that reason holds. Also report what the change does beyond the ticket.
