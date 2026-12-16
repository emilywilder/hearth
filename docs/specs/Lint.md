# Spec: Linting

Status: approved 2026-12-16.

## Goal

Check the code with PSScriptAnalyzer from the repository, by hand: `just lint`. Not in CI yet.
Once the rule set has settled, a later change can add it to `test.yml`.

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
- `-CI` leaves Information out, for the CI step a later change adds: there it would be noise.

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

- **CI.** Later, as its own change: `./build/Invoke-Lint.ps1 -CI` in `test.yml` (one OS is enough).
- **Formatting rules** (`PSPlaceOpenBrace`, `PSUseConsistentIndentation`,
  `PSUseConsistentWhitespace`...). Off by default; turning them on would touch most files.
- **A Pester test that runs the linter.** It would put linting in CI through the back door.
