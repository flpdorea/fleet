---
name: brand-kit
description: Create, extend or check a project's brand, meaning its logo, colors, type, image style and tone, and keep it written down in the repository. Use when a crew brand designer is asked for an identity, a logo, a social image or another asset, or whether something fits the brand, and on its monthly check.
---

# Brand kit

The brand lives in the project's repository: a page, `docs/brand.md` unless the project has another, and the asset files it names. If there is none, propose writing down what the project already uses before inventing anything.

## Create or change

1. **Ask first**: who it is for, three words it should and should not feel like, what must stay, where it will appear.
2. **Show options** as an HTML page in the chat (the `orca-chat-visuals` skill): two to four that really differ, each on real uses, such as the app's header, a browser tab icon, a social image and a page of text, in light and dark. Recommend one.
3. **Check them**: legible at 16 px and in one color, contrast of 4.5:1 for text, fonts and images whose license allows this use. Search for the closest existing names and marks, and show them. That is not a trademark check: say so, and leave that to the owner.
4. **After the owner picks**, have a worker (`orca skills get orchestration`) open a pull request with the page and the assets. The spec tells it to read the crew file your SOUL.md names and follow it. Logos and icons are SVG, written by hand, with PNG exports only where a platform needs them.

The page says, briefly: the logo and the space around it, what not to do with it, color values with their role in both schemes, type, image style, tone with one good and one bad example, and where each file is. Where the code has design tokens, they hold the values and the page points at them, so there is one source.

## Check

1. Look at every place the project appears that you can read: app, site, README, docs, social images, email templates, store listings. Screenshots with `agent-browser`.
2. Compare each with the page: an old logo, an off color, another font, a different tone, a wrong name or spelling.
3. Report what drifted, with the place, what it shows and what the page says. Where the drift is better than the rule, propose changing the rule. After the owner picks, one worker fixes each group in one pull request. What lives outside the repository is the owner's to change: give the exact replacement.
4. A color or name that keeps drifting deserves a check, such as a lint rule that allows only tokens: propose it.
