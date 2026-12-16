# Hearth: design

Status: adopted 2026-12-15. This replaces the earlier goal of a zsh compatibility layer.
Read this before any design or code work. The plan is in `plan.md`.

## Goal

Give PowerShell the shell features it really lacks. They are written in pwsh and for pwsh, build
on pwsh's strengths, follow its best practices, and stand on their own merit. zsh is where the
ideas came from. It is not the spec: behaviour is designed for pwsh, not copied from zsh.

Not a goal: running zsh scripts or syntax, zsh names, or matching zsh's behaviour.

## Where things live

- **This repo (Hearth)**: the core features. A single module `Hearth`, one nested module per
  feature. Started fresh, not extracted from the dotfiles. Public since just before the first preview
  release.
- **`feature/portZshPrompt`** in the dotfiles: the old compatibility port. Left unmerged and kept
  as reference material: what was learned about pwsh's extension points, edge cases and test
  techniques. Not copied as it is.
- **Experimental** (zsh-syntax shims: alias, setopt, zstyle, bindkey, print, …): not part of the
  core repo. For now they exist only on the reference branch. If they are revived, they get a
  repo of their own that builds on the published core.
- **Dotfiles**: a consumer. During 0.x it loads the core repo from a checkout on `PSModulePath`,
  later from PSGallery.

## Core features

| Feature | What pwsh is missing |
| --- | --- |
| Lifecycle hooks | Several handlers per event: directory changed, before prompt, before a command runs, adding a line to history, shell exiting |
| Startup phases | Profile split into phases (env, profile, rc, login) read from a directory; an opt-in logout script; login/interactive tests; shell level |
| Paths | Manage PATH and any PATH-like variable (`PSModulePath`, …) as organized, ordered, named groups, with no duplicates (platform-aware comparison: case, trailing separators, normalization) |
| Directory stack | A stack that records directory changes made by any command, with no duplicates, indexed access, and named directories (short names for long paths) |
| Prompt | A declarative, in-process, scriptable prompt: an escape/format language, a right prompt, exit status |
| Repository info | Repository state (branch, action, staged/unstaged changes) as an object, which the prompt formats |

## Rules

1. **pwsh first.** Design each feature from what a pwsh user needs. When pwsh and zsh conventions
   disagree, pwsh wins. Using a zsh idea is fine; copying zsh for its own sake is not.
2. **Cmdlet-style interface.** Advanced functions with `[CmdletBinding()]`, approved verbs,
   plain singular nouns with no product prefix (`Register-ShellHook`, `Get-Repository`), pipeline input where it makes sense, `-WhatIf` on
   commands that change state, typed objects as output (formatting in `.format.ps1xml`), and
   comment-based help on every export.
3. **No zsh names in core.** Aliases such as `chpwd` or `vcs_info` belong to an experimental
   project, if anywhere.
4. **Don't fight pwsh.** Never hide or replace built-in aliases or cmdlets. Build on pwsh's own
   extension points: `LocationChangedAction`, `PSConsoleHostReadLine`, PSReadLine handlers,
   `PowerShell.Exiting`, the `prompt` function. Coexist with other tools that use the same points:
   chain to the previous handler and undo the wiring on `Remove-Module`.
5. **Configuration is pwsh data.** Parameters, hashtables, objects. No option strings.
6. **Importing changes nothing.** A module changes the session only when one of its commands is
   called (`Enable-*`, `Register-*`, `Add-*`).
7. **Plain and safe at startup.** No caching or deferral machinery.
8. **One-way dependencies.** Core modules depend only on each other and on PSReadLine. Nothing in
   core knows about experimental code or the dotfiles.
9. **Shareable.** Author `Emily Wilder`, nothing else personal.
10. **Cross-platform.** Windows, Linux and macOS, PowerShell 7.4+ (the LTS). Path comparison follows the
    platform's rules.

## Working method

- **Spec before code.** For each feature, write a short spec first (commands, parameters,
  objects, examples) for the user to review.
- **Check the reference branch for traps.** Before building on an extension point, read how the
  old `Zsh.*` module handled it. Its header comments record pitfalls, such as the closing runspace
  at `PowerShell.Exiting` and how PSReadLine's history handler works. Reuse what was learned, not
  the interface.
- **Tests:** Pester 6.3+, one file per module, `Unit` and `Integration` tags, written once the
  behaviour has been confirmed. CI on all three OSes.
