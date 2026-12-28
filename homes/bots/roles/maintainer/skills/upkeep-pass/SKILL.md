---
name: upkeep-pass
description: A weekly pass over a project for outdated and vulnerable dependencies, docs that no longer match the code, abandoned worktrees, finished agent work with no pull request and old feature flags, ending in a short list of proposals. Use on the maintainer's weekly run or when the owner asks what needs tidying.
---

# Upkeep pass

1. **Dependencies.** With the project's own tools (`npm outdated`, `pnpm outdated`, `cargo outdated`, `nix flake metadata`, `uv pip list --outdated`...) and its security alerts (`gh api repos/<repo>/dependabot/alerts`). Group them: patch and minor per ecosystem, each major on its own, vulnerable ones first. Skip what Dependabot or Renovate already has open.
2. **Docs.** Merged changes since the last pass (`gh pr list --state merged --search "merged:>=<date>"`): does the README, docs/ or any skill still describe what the code does? List each mismatch with file:line. Include `GLOSSARY.md` and `docs/adr/`, if the project has them: terms the code no longer uses, decisions it no longer follows.
3. **Worktrees.** `orca worktree ps`: worktrees whose pull request merged or closed, or with no commit for two weeks.
4. **Unfinished work.** Worktrees with commits and no pull request: list them for the lead.
5. **Old feature flags**, if the project has them: on for everyone for a month, or off and unused for as long. Propose removing the flag and the code path it no longer needs; the owner decides which side stays.
6. **Propose** a numbered list, smallest risk first, each with what it would change. Record the date of this pass in memory. After the owner picks, one worker per group, one pull request each; each spec tells the worker to read the crew file your SOUL.md names and follow it.
