---
name: design-options
description: Turn an open design question into options the owner can see and compare, then a written design a builder can follow. Use when a crew designer is asked for a screen, flow, component or redesign, or when a ticket's interface is still open.
---

# Design options

1. **Understand it.** Who uses the screen, what they came to do, what the worst case looks like (nothing there yet, an error, very long text, a small phone). Ask the owner only what the ticket and the product don't answer.
2. **Look at what exists** in the project's checkout: tokens, components, similar screens. Read it, don't change it.
3. **Show options** with the `ui-prototype` skill, steps 1 to 4: two to four that really differ, in the states and sizes that matter, with your recommendation. Its step 5, building the real thing, is the builder's. If you can't run the app to see today's screens, say so and work from the code.
4. **Check them yourself** before showing them: readable contrast, everything reachable by keyboard, targets large enough to touch, nothing told by color alone, motion that can be turned off.
5. **Iterate** until the owner picks one. If the owner is away, set the item to Needs you with the pages and stop. For a question sent by mail, add an item of your own first (`orca bot item add`).
6. **Write the design down** in `designs/<name>/` in your own folder: the picked page, and a `design.md` with what was picked and why, every state, how it behaves at each size, the components and tokens to reuse, new ones and why, the exact texts, and how it works with a keyboard and a screen reader. No open questions left.
7. **Hand it over**: the folder's full path, which every bot on this machine can read, and a short summary a ticket can quote. Answer a question with `orca orchestration reply` once the owner has picked. Comment on an item handed to you, and reassign it to whoever handed it over, within the crew file's limit.
