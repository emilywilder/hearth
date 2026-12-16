# Hearth

[![lint](https://github.com/emilywilder/hearth/actions/workflows/lint.yml/badge.svg)](https://github.com/emilywilder/hearth/actions/workflows/lint.yml)
[![test](https://github.com/emilywilder/hearth/actions/workflows/test.yml/badge.svg)](https://github.com/emilywilder/hearth/actions/workflows/test.yml)

Shell features PowerShell is missing, written for PowerShell 7.4+ on Windows, Linux and macOS:
lifecycle hooks, a startup folder, PATH as named groups, a directory stack with named
directories, a scriptable prompt with a right prompt, and the git repository's state as an
object.

> Status: preview (0.1.0-preview1). Commands may still change before 0.1.0.

Importing Hearth changes nothing in your session. Each feature is switched on by its own
command, so you can use one and ignore the rest.

## Install

```powershell
Install-PSResource Hearth -Prerelease
```

`Get-Help about_Hearth` gives an overview; every command has `Get-Help <command> -Full`.

Every package on the Gallery has a build provenance attestation from this repository's
release workflow. To check one:

```powershell
Save-PSResource Hearth -Prerelease -AsNupkg -Path .
gh attestation verify ./Hearth.0.1.0-preview1.nupkg --repo emilywilder/hearth
```

## A minimal profile

Put this in `$PROFILE.CurrentUserAllHosts`:

```powershell
Import-Module Hearth
Invoke-ShellStartup (Join-Path $PSScriptRoot Startup)
```

Then, in the `Startup` folder beside the profile, one file per kind of shell:

```powershell
# Startup/All.ps1: every shell, scripts and -Command ones included
Set-PathGroup User '~/bin', '~/.local/bin'

# Startup/Interactive.ps1: only shells you type into
Set-NamedDirectory src ~/src
Enable-Prompt -Left {
    $repo = Get-Repository
    Format-PromptText $_.ShortPath -Foreground Green -Bold
    if ($repo) { ' '; Format-PromptText "⎇  $repo" -Foreground Cyan }
    '> '
} -Right {
    if (-not $_.Status.Succeeded) { Format-PromptText "↳ $($_.Status)" -Foreground Red }
}
Enable-DirectoryStack        # after Enable-Prompt: it records at each prompt
```

## Features

### Hooks

Several named handlers per event: the location changed, before the prompt, before a command
runs, before a line goes into history, and at exit. A failing handler is reported once and
doesn't stop the others.

```powershell
Register-ShellHook LocationChanged -Name Title { $Host.UI.RawUI.WindowTitle = $_.NewPath }
Register-ShellHook HistoryAdding -Name NoSpace { if ($_.Line.StartsWith(' ')) { 'SkipAdding' } }
Get-ShellHook          # what runs, in order, and how often it failed
Get-ShellEvent         # whether each event is still wired to pwsh
```

Commands: `Register-ShellHook`, `Unregister-ShellHook`, `Get-ShellHook`, `Get-ShellEvent`,
`Invoke-ShellEvent`. Spec: [docs/specs/Hooks.md](docs/specs/Hooks.md).

### Startup

A folder of startup files, each run only in the shells it is for: `All.ps1` in every shell,
`Login.ps1` in login shells, `Interactive.ps1` in interactive ones, and `Exit.ps1` when an
interactive shell exits. It also counts the shell level in `$env:SHLVL`.

```powershell
Invoke-ShellStartup (Join-Path $PSScriptRoot Startup)
Get-ShellStartup       # which files ran, and how long each took
Test-InteractiveShell; Test-LoginShell
```

Commands: `Invoke-ShellStartup`, `Get-ShellStartup`, `Test-InteractiveShell`,
`Test-LoginShell`. Spec: [docs/specs/Startup.md](docs/specs/Startup.md).

### Paths

PATH, or any PATH-like variable such as `PSModulePath`, as named groups in a fixed order.
Duplicates are removed by the platform's rules, entries other tools add are kept in the group
`Added`, and every change supports `-WhatIf`.

```powershell
Set-PathGroup User '~/bin', '~/.local/bin'
Add-PathEntry ./target/release -Group Dev
Add-PathEntry ~/src/hearth/src -Group Dev -Variable PSModulePath
Get-PathEntry | Where-Object Status -ne Present     # missing or duplicate entries
```

Commands: `Get-PathEntry`, `Add-PathEntry`, `Remove-PathEntry`, `Move-PathEntry`,
`Get-PathGroup`, `Set-PathGroup`, `Move-PathGroup`, `Remove-PathGroup`.
Spec: [docs/specs/Paths.md](docs/specs/Paths.md).

### Directory stack and named directories

Every location you visit is recorded, whichever command moved you there, without duplicates.
Named directories are short names that also work as drives.

```powershell
Enable-DirectoryStack
Get-DirectoryStack     # 0 is here, 1 is where you were before
Switch-Location 2      # go back two
Set-NamedDirectory src ~/src
Set-Location src:\hearth
ConvertTo-ShortPath $PWD                            # src:\hearth
```

Commands: `Enable-DirectoryStack`, `Disable-DirectoryStack`, `Get-DirectoryStack`,
`Switch-Location`, `Clear-DirectoryStack`, `Get-NamedDirectory`, `Set-NamedDirectory`,
`Remove-NamedDirectory`, `ConvertTo-ShortPath`.
Spec: [docs/specs/DirectoryStack.md](docs/specs/DirectoryStack.md).

### Prompt

The prompt as scriptblocks, left and right, which get a context object as `$_`: the short
path, the status of the last line, user, host, shell level. A block that throws falls back to
the default prompt instead of breaking the shell.

```powershell
Enable-Prompt -Right {
    $s = $_.Status
    if (-not $s.Succeeded) { Format-PromptText "↳ $s" -Foreground Red }
    elseif ($s.IsNew -and $s.Duration.TotalSeconds -ge 5) {
        Format-PromptText "$([int]$s.Duration.TotalSeconds)s" -Foreground BrightBlack
    }
}
Get-Prompt             # what is set, and whether it is still installed
Disable-Prompt         # back to the prompt you had before
```

Commands: `Enable-Prompt`, `Disable-Prompt`, `Get-Prompt`, `Get-PromptContext`,
`Format-PromptText`. Spec: [docs/specs/Prompt.md](docs/specs/Prompt.md).

### Repository info

The git repository's state as an object: branch or commit, the operation in progress (merge,
rebase, …), and with `-Status` the counts of staged, unstaged, untracked and conflicted files
and how far you are ahead of or behind the upstream. It prints nothing outside a repository and
leaves `$LASTEXITCODE` and `$Error` alone.

```powershell
if ($repo = Get-Repository) { "⎇  $repo" }           # main, or main|rebase
Get-ChildItem ~/src -Directory | Get-Repository -Status   # a table of all your repositories
```

Commands: `Get-Repository`. Spec: [docs/specs/Repository.md](docs/specs/Repository.md).

## Development

```powershell
just test          # all tests, in a fresh pwsh
just test tests/Manifest.Tests.ps1
just lint          # PSScriptAnalyzer: fails on warnings and errors, shows information
just lint-workflows  # actionlint and zizmor on .github/ (needs uv)
just try           # nested pwsh with Hearth imported from src/
just package       # build the package into out/Hearth
```

Design and plan: [docs/design.md](docs/design.md), [docs/plan.md](docs/plan.md). Changes:
[CHANGELOG.md](CHANGELOG.md).

## License

MIT
