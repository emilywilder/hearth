# Spec: Linting

Status: approved 2026-12-16. CI step and workflow checks added 2026-12-16.

## Goal

Check the code with PSScriptAnalyzer: by hand with `just lint`, and in CI in the workflow
`lint.yml`.

## What runs

- **Tool:** PSScriptAnalyzer 1.25 or later, installed by the developer
  (`Install-PSResource PSScriptAnalyzer -Scope CurrentUser`). Without it the script stops with
  that command and exit code 2.
- **Entry point:** `build/Invoke-Lint.ps1`, and `just lint [files]` calls it.
  - Checks the `.ps1`, `.psm1` and `.psd1` files in `src`, `tests` and `build` (not `out`, a copy
    of `src`). `-Path` checks only the given files or folders.
  - Prints each finding as `file:line Severity Rule: message`, then a count.
  - Exits 1 if any finding is a warning or an error, else 0.
- **Settings:** `PSScriptAnalyzerSettings.psd1` at the root. Editors that run PSScriptAnalyzer
  (the VS Code PowerShell extension looks for that name) show the same findings, except the two
  test-only exclusions below.

## Severity

- `just lint` shows all three severities. Information findings (today
  `PSAvoidUsingPositionalParameters`, e.g. `Join-Path $a $b`, and `PSUseOutputTypeCorrectly`)
  are shown but don't fail the run.
- `-CI` leaves Information out (in CI it would be noise) and writes a GitHub Actions annotation
  (`::warning file=…,line=…,title=<rule>::<message>`) for each finding, so it shows on the line
  in the run and in a pull request's diff.

## CI

The workflow `lint.yml` (its own file since 2026-12-16; before that a job in `test.yml`), on the
same triggers as `test.yml`. Its `code` job:

- ubuntu only: PSScriptAnalyzer gives the same findings on every system;
- installs PSScriptAnalyzer `[1.25.0,2.0.0)` (fixes within 1.x; a new major version waits for a
  deliberate update), then runs `./build/Invoke-Lint.ps1 -CI`;
- same hardening as the other jobs: pinned checkout without saved credentials, only
  `contents: read`, a time limit (10 minutes).

`publish.yml` calls `lint.yml`, so a release also needs a clean lint.

## Workflow files (added 2026-12-16)

The `workflows` job of `lint.yml` checks `.github/` (the workflows and `dependabot.yml`). It is
a job of its own, apart from `code`: its tools come from PyPI, and only zizmor gets the token.

- **actionlint** (`actionlint-py` 1.7.12.25): syntax, expressions, shell scripts in `run:`.
- **zizmor** (1.33.1): security problems, such as template injection, unpinned actions or tools,
  token permissions that are too broad, and a Dependabot without a cooldown. In CI it gets the
  read-only `github.token` for its online checks (known-vulnerable action versions) and writes
  annotations (`--format=github`).
- Both are pinned and run with `pipx run`. A new version is a deliberate update, in the workflow
  and the justfile together. zizmor runs even if actionlint failed, so one run shows all
  findings.
- **By hand:** `just lint-workflows` runs the same versions with `uvx` (needs uv). zizmor runs
  `--offline` there, because it would need a GitHub token.
- **Findings fixed when this was added:** `load-secrets-action` now pins the op CLI it installs
  (`version: 2.43.0`, updated by hand), and Dependabot waits 7 days before proposing a new
  version. One finding is ignored inline, with its reason: zizmor suggests `uses: $/…` for the
  reusable test workflow, which actionlint 1.7 rejects.

## Rules

The default rules, with these exceptions.

Off everywhere (in the settings file):

| Rule | Why |
| --- | --- |
| `PSUseBOMForUnicodeEncodedFile` | Hearth needs pwsh 7.4+, which reads UTF-8 without a BOM. Only Windows PowerShell 5.1 needs one. |

Off in `tests` only (Invoke-Lint adds them for files under `tests/`):

| Rule | Why |
| --- | --- |
| `PSAvoidGlobalVars` | The tests use globals on purpose. Hooks and startup files run in the global scope, and a global (`$global:HookLog`) is how a test sees what they did. |
| `PSUseDeclaredVarsMoreThanAssignments` | False positives: a variable set in `BeforeAll` and read in `It` looks unused to the analyzer. |

Everything else that is intended is suppressed where it occurs, with
`[Diagnostics.CodeAnalysis.SuppressMessageAttribute(rule, '', Justification = ...)]`, so a new
occurrence elsewhere is still reported.

## Fixes in the code

1. **`PSUseShouldProcessForStateChangingFunctions`:** suppressed on each private helper that has
   a state-changing verb: 14 in `src` (`New-DirectoryError`, `Remove-NamedDrive`,
   `Set-StatusMark`, `New-EventArgs`, `New-KeySet`, `New-PathGroupState`, `Remove-PathKey`,
   `Stop-PathCommand`, `New-PromptContext`, `Set-PromptLineCount`, `New-RepositoryError`,
   `Update-ShellLevel`, `New-StartupFile`, `New-StartupError`) and 4 test helpers. `-WhatIf`
   belongs on the exported commands; the rule stays on for them.
2. **`$Event` (Hearth.Hooks.psm1):** `-Event` is the public parameter name of
   `Register-ShellHook` and four other commands, and the automatic `$Event` only exists inside
   event actions. One file-level suppression.
3. **`$Sender`:** the `LocationChangedAction` handler's parameter is renamed to `$source`.
4. **Empty catch blocks:** `GetFullPath` in `Get-NormalPath` and `Get-PathKey`, and
   `LengthInBufferCells` in `Measure-PromptWidth`, each fall back on purpose. Suppressed on each.
5. **Plural nouns:** `Test-PromptRecords` is renamed to `Test-PromptRecording`. `New-EventArgs`
   keeps its name, after the .NET `EventArgs`; suppressed.

Functions that get an attribute move their parameters into a `param()` block; behaviour is the
same.

## Not included

- **Formatting rules** (`PSPlaceOpenBrace`, `PSUseConsistentIndentation`,
  `PSUseConsistentWhitespace`...). Off by default; turning them on would touch most files.
- **A Pester test that runs the linter.** The `lint` job does that job, once instead of on three
  systems.
