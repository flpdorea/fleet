---
name: ui-prototype
description: Prototype and iterate on web UI before implementing it. Renders React components (the project's real ones or quick sketches) as HTML pages inline in the Orca chat, with alternatives side by side, their states and viewports, and screenshots of the current app, then asks the user to pick a direction with AskUserQuestion. Use during frontend work whenever the look or behavior of a screen or component is still open, the user asks to prototype, mock up, sketch, explore options or "try a few versions" of some UI, or wants to see a component before it is built; also to iterate on an existing component's design. Not for checking a finished change for regressions: that is `visual-validation`.
---

# UI prototype

Iterating on UI through prose and code diffs is slow: the user can't judge a layout they haven't seen. Instead, render the options as HTML pages shown inline in the chat (Orca's `orca-chat-visuals` skill), ask the user to choose with `AskUserQuestion`, and code the real thing only once the direction is settled.

The page is a thinking tool, not the deliverable. It can cut corners (fake data, no routing, no API) as long as what the user is judging looks and behaves like the real thing.

Once the UI exists and runs, fine adjustments no longer need a prototype: the user points at elements with the Design Mode of Orca's browser, which sends their HTML, styles, a screenshot and the source location to the agent.

## 1. Gather what the prototype must match

- **Design system.** Find the project's tokens, Tailwind config, component library and global CSS before writing any markup. A prototype in a different style can't be judged, and the user will comment on the wrong things.
- **Current state.** If the UI already exists, run the app and take screenshots of the relevant screens and states with `agent-browser` (Orca's embedded browser captures unreliably on the headless VPS; see `visual-validation`).
- **Constraints.** The data the component really gets, the viewports that matter, light and dark mode if the app has both.

## 2. Build the pages

Follow the `orca-chat-visuals` skill for where to save each page and how to show it. Its limits shape the prototype:

- One self-contained HTML file per page, under 512 KB, with styles, scripts and data inline. Libraries may load only from the CDNs that skill lists.
- A page that shows local images can't run scripts or load CDN libraries. So put the screenshots of today's UI in one page (plain HTML and CSS) and the alternatives in another.
- No `100vh`, no outer padding or centering: Orca fits the frame to the content and the reply's width.

Lay the alternatives page out like this:

- **The question at the top**: what is being decided ("Empty state for the projects list").
- **2 to 4 alternatives side by side**, genuinely different rather than variations of one idea, each with a short label (A, B, C) and its trade-off. Render each in the states that matter: default, hover and focus, empty, loading, error, long or missing text. Show them at the viewports that matter (a fixed-width frame per viewport works) and in both color schemes when the app has them.
- **Controls for tunable values**, such as spacing, radius, density or animation timing, as sliders or toggles that display their current value, so the user can name the values they want.

## 3. Render React

- **The project's real components**, best when they exist or the prototype should become the real component. Write a small `entry.tsx` that renders the alternatives with the real components and fixture props, bundle it, and inline the bundle in a classic `<script>` in the page:

  ```sh
  npx esbuild entry.tsx --bundle --minify --format=iife --jsx=automatic \
    --define:process.env.NODE_ENV='"production"' --outfile=proto.js
  ```

  Build the project's CSS too (for Tailwind, its CLI with the project's config) and inline it in a `<style>`. Keep both out of the project: build them in the scratch directory or a temporary one. If the page goes over 512 KB, render fewer states per page or split alternatives across pages.
- **Quick sketches**: React from esm.sh, written with `htm` instead of JSX, in an inline `<script type="module">`:

  ```js
  import React, { useState } from "https://esm.sh/react@19";
  import { createRoot } from "https://esm.sh/react-dom@19/client";
  import htm from "https://esm.sh/htm@3";
  const html = htm.bind(React.createElement);
  ```

Before showing a page, open it in `agent-browser`, take a screenshot and look at it: a blank or broken frame wastes a round.

## 4. Iterate

Show the pages, then ask with `AskUserQuestion`: which alternative to keep (one option per alternative, your recommendation first, with a short preview of each), and, in the same call, the open values or states when there are any. The user's notes on an answer are the round's feedback. Apply it, show the updated page under a new file name, and say in one line what changed. Keep a dropped alternative collapsed in the page rather than deleted, unless the user wants it gone; it helps to see what was rejected.

## 5. Implement

Once the user picks a direction, build it in the real codebase, using the prototype as the reference for every state and viewport it showed. Then the change goes through `visual-validation` like any visual change. Screenshots from the prototype can go in the PR body with `gh pr edit --attach` when they explain the decision.
