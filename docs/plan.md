# Hearth: plan

Goal and rules: `design.md`. Each phase ends in a working state with passing tests.

## Settled (2026-12-15)

- Name: Hearth. PowerShell 7.4+. Private until the first preview release.
- New repo, started fresh. `feature/portZshPrompt` stays unmerged as reference material.
- Dotfiles load the core from a checkout on `PSModulePath` during 0.x, then from PSGallery.
- Path management is a core feature: ordered, named groups and no duplicates.
- Personal config uses only core features and plain pwsh, never experimental code.
- The experimental shims stay out of the core repo. For now they live only on the reference
  branch, and they get their own repo only if they are revived.

## Phase 0: repo

0.1 Create the repo, private. (Done locally 2026-12-15; GitHub pending.)
0.2 Scaffold: `src/Hearth/` (one module; each feature a nested module inside it, so it is one
    PSGallery package), `tests/`, a justfile (test, try in a nested pwsh), a LICENSE, a README, and
    CI that runs Pester on Windows, Linux and macOS.
0.3 Commit `design.md` and this plan. Write a `CLAUDE.md` with the layout, commands and rules,
    and point it to `design.md`.
0.4 Remove the `.docs/design.md` and `.docs/redesign-plan.md` drafts from the dotfiles. Keep a
    short note in the dotfiles CLAUDE.md that says where the project lives.

## Phase 1: features, each as spec → review → code → tests

The order goes from fewest dependencies to most, and each feature is useful on its own:

1.1 **Hooks** (done 2026-12-15): events (LocationChanged, Prompting, CommandStarting, HistoryAdding, Exiting),
    `Register-/Unregister-/Get-` commands, handlers as scriptblocks or command names, output
    objects that show whether the wiring is still in place.
1.2 **Startup** (done 2026-12-15): a startup folder with `All.ps1`, `Login.ps1`,
    `Interactive.ps1` and `Exit.ps1` (uses Hooks); interactive/login tests; shell level.
1.3 **Paths** (done 2026-12-15): works on any PATH-like variable; named groups in a defined
    order, with built-in `Added` (changes by other tools, with a warning) and `Default`;
    duplicates removed by the platform's comparison rules; add/remove/move entries and groups;
    missing directories reported; `-WhatIf`.
1.4 **Named directories** (done 2026-12-15): short names for directories that are also drives (`cd src:\x`), and
    the short form of a path (`~`, `name:`) used by the prompt and the directory stack.
    Spec: `specs/DirectoryStack.md`.
1.5 **Prompt** (done 2026-12-15): the prompt as scriptblocks with a context object and a style helper
    (`Format-PromptText`), enable/disable, right prompt; a status object for the last line, built
    at Prompting (changes Hooks' Prompting argument); uses named directories for path display.
    Spec: `specs/Prompt.md`.
1.6 **Directory stack** (done 2026-12-15): recorded at each prompt through the Prompting event, so built-in `cd`
    and `Set-Location` both work; no duplicates; indexed get/jump. After Prompt, which makes
    Prompting fire. Spec: `specs/DirectoryStack.md`.
1.7 **Repository info** (done 2026-12-15): `Get-Repository`, a typed repository-state object, git backend, counts
    of changes. Spec: `specs/Repository.md`.

## Phase 2: 0.1 release

2.1 Formats and types, help, README examples per feature. (Done 2026-12-15.)
2.2 SemVer 0.x, changelog, PSGallery publishing from CI (prereleases `0.1.0-previewN` at first;
    the repository goes public just before the first publish). (Built 2026-12-15. The
    repository is public and the API key is in 1Password. First release: 0.1.0-preview1, tag
    `v0.1.0-preview1`, 2026-12-16.)

Spec: `specs/Release.md`.

## Phase 3: dotfiles move over (this repo)

3.1 Add the core checkout to `PSModulePath` (`winfiles`/env on Windows, `env.ps1` elsewhere).
3.2 Replace the `Zsh.*` uses in the config:
    - `rc.ps1`: `setopt` and `Set-ZshHistory` → `Set-PSReadLineOption`/`Set-PSReadLineKeyHandler`.
      Stop importing Directories/Print/Commands/Builtins.
    - `keybindings.ps1`: `bindkey` → `Set-PSReadLineKeyHandler`.
    - `profile.ps1`: `Get-/Set-ZshPath` → core Paths.
    - `prompt.ps1`: zstyle + `Enable-ZshPrompt` → core Prompt and Repository info.
    - `env.ps1`, `profile.ps1`, `login.ps1`: core Startup.
    - `Emily.PowerShell.Aliases`: `Set-Alias` and functions, no Zsh.Alias.
3.3 Remove the `Zsh.*` modules and their tests from `main`. Update README, CLAUDE.md and
    `startup-order.md`. Remove omp.

The dotfiles could switch one feature at a time as each one is ready, instead of all at once
after phase 2. That gives earlier real-world use. Suggestion: do that, starting with Paths
and Startup.

## Later: prompt layouts and themes

Layouts saved as `.ps1` files (they hold code), with import, export and switching by name; colour
themes as JSON, which a layout names and `Format-PromptText -Style` uses. See
`specs/Prompt.md`, "Not included".

## Later, optional: experimental repo

Only if you want the zsh shims back. A separate repo that requires the published core, with no
support promise.

## Open questions

None.
