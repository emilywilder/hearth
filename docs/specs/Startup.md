# Spec: Startup

Status: approved 2026-12-15.

## Purpose

pwsh reads one profile file per host and scope, and every kind of shell reads the same files:
`pwsh -Command`, a script run with `-File`, and an interactive terminal all run the same code.
Anything slow or interactive (PSReadLine options, prompt, tool inits) has to guard itself, and
nothing helps a profile tell which kind of shell it is in. Startup splits the profile into
files kept in one folder, runs each file only in the shells it is meant for, isolates a failing
file, records what ran and how long it took, and offers an opt-in exit script.

## Phases

A startup folder holds up to four files, all optional. Each is named after the pwsh switch or
command that selects it:

| File | Runs in | Typical content |
| --- | --- | --- |
| `All.ps1` | Every shell, including `-Command` and `-File` | Environment variables, PATH, helpers that scripts need |
| `Login.ps1` | Login shells (below): `-Login`, and interactive shells | Session-wide setup: agents, tool settings for interactive use |
| `Interactive.ps1` | Interactive shells; not with `-NonInteractive`, `-Command` or `-File` | PSReadLine, prompt, keybindings, completions, aliases, tool inits |
| `Exit.ps1` | At `exit` of an interactive shell | Cleanup, session log |

Order: `All`, `Login`, `Interactive`, then `Exit` at exit. `Login` comes before `Interactive`
so that what it sets up for the session is there when the interactive setup runs.

**Shell kinds.**

- **Interactive**: PSReadLine is loaded when the profile runs. The console host loads it for
  an interactive shell, and not for `-Command`, `-File` or `-NonInteractive`, except with
  `-NoExit`. Hosts that load it (VS Code's extension) count as interactive too.
- **Login**: the shell is interactive, or pwsh was started with `-Login` in any spelling pwsh
  accepts. See "Login shells in pwsh" for why.

| Start | Files |
| --- | --- |
| `pwsh` in a terminal, `pwsh -Login`, `pwsh -NoExit -Command` | All, Login, Interactive; Exit at exit |
| `pwsh -Login -Command`, `-Login -File` | All, Login |
| `pwsh -Command`, `-File`, `-NonInteractive` | All |
| `pwsh -NoProfile` | nothing (pwsh doesn't run the profile) |

### Login shells in pwsh

pwsh has no login files and no way for a profile to ask whether the shell is a login shell.
It reads the same profile files in every shell. `-Login` (`-l`) must be the first argument;
on Linux and macOS it makes pwsh run `/etc/profile` and `~/.profile` through `sh -l` before
starting, so their environment carries over. pwsh started as the login shell (`chsh`) does the
same. On Windows `-Login` is accepted and does nothing. The only sign left for the profile is
the command line, and terminals rarely pass `-Login`. Counting every interactive shell as a
login shell makes `Login.ps1` run where people expect it.

### Compared with zsh (background)

| zsh | Runs in | Startup |
| --- | --- | --- |
| `.zshenv` | Every shell | `All.ps1` |
| `.zprofile` | Login shells, before `.zshrc` | `All.ps1`: on Unix, shells inherit PATH and the environment from the login shell, so setting them there once is enough. On Windows nothing runs first, so they must be set in every shell. |
| `.zshrc` | Interactive shells | `Interactive.ps1` |
| `.zlogin` | Login shells, after `.zshrc` | `Login.ps1`, before `Interactive.ps1` |
| `.zlogout` | Exit of a login shell | `Exit.ps1` |

## Commands

### Invoke-ShellStartup

```
Invoke-ShellStartup [-Path] <string> [-Interactive <bool>] [-Login <bool>] [-WhatIf] [-Confirm]
```

Called once, from the profile:

```powershell
# $HOME/.config/powershell/profile.ps1 (CurrentUserAllHosts)
Invoke-ShellStartup (Join-Path $PSScriptRoot Startup)
```

- Updates the shell level (below), then runs the files for this shell kind, in order.
- `-Interactive` and `-Login` override the detection, for hosts it gets wrong and for tests.
- `-WhatIf` lists the files that would run, and runs nothing.
- When `Exit.ps1` exists and the shell is interactive, registers it as an `Exiting` hook named
  `Exit` (Hooks), so it shows in `Get-ShellHook`.
- Running it again (`. $PROFILE`) is safe: the shell level isn't counted twice, the `Exit` hook
  is replaced in place, and `Get-ShellStartup` shows the latest run.

### Get-ShellStartup

```
Get-ShellStartup
```

Returns one `Hearth.StartupFile` per phase of the last run, in run order:

| Property | |
| --- | --- |
| `Phase` | `All`, `Login`, `Interactive`, `Exit` |
| `Path` | Full path |
| `Status` | `Ran`, `Failed` (stopped by an error), `Missing` (no file), `Skipped` (not this kind of shell), `Registered` (Exit, waiting for exit) |
| `Duration` | TimeSpan; `$null` unless it ran |
| `Error` | The ErrorRecord that stopped the file, or `$null` |
| `Interactive`, `Login`, `ShellLevel` | The run's shell kind and level, the same on every record |

Default table view: Phase, Status, Duration, Path.

### Test-InteractiveShell, Test-LoginShell

```
Test-InteractiveShell
Test-LoginShell
```

Return `[bool]` by the rules above, for code outside the startup files (a module, a function).
Inside a startup file the answer is already known from which file runs.

## Behaviour

- **Scope.** Each file runs in the scope `Invoke-ShellStartup` was called from, as if it were
  dot-sourced there. From the profile that is the global scope, so variables, functions and
  aliases a file defines stay in the session. `$PSScriptRoot` and `$PSCommandPath` are the
  file's own, and error positions point into it.
- **Failures are isolated.** An error that stops a file is written as an error (red, in
  `$Error`), the file's `Status` becomes `Failed`, and the next file still runs. Errors that
  don't stop a file are left alone, as in any script.
- **Output** from a file goes where a profile's output goes.
- **Shell level.** `$env:SHLVL` is the nesting depth of shells, read by prompts and tools.
  `Invoke-ShellStartup` adds one to it once per process: a missing, negative or non-numeric
  value counts as 0. The marker that this process has counted lives in the process
  (`AppContext`), so child processes don't inherit it and re-running the profile doesn't count
  twice. It happens before `All.ps1`, so every file sees the new value.
- **Exit runs in the session.** It runs in the closing runspace as an `Exiting` hook, so it
  sees the session's functions and variables and adds no noticeable time to exit. The Hooks
  limit applies: modules that aren't loaded can't load at exit, so registering it loads
  `Microsoft.PowerShell.Management` and `Microsoft.PowerShell.Utility` if they aren't already
  (they nearly always are in an interactive shell). Exit doesn't run when the terminal or
  console window is closed, or on a signal: pwsh gives no reliable hook there.
- **Timing** uses a Stopwatch per file. Startup adds no caching or deferral.

## Examples

```powershell
# What ran, and how long it took
Get-ShellStartup

# Phase       Status     Duration          Path
# All         Ran        00:00:00.0312     ~/.config/powershell/Startup/All.ps1
# Login       Ran        00:00:00.0040     ~/.config/powershell/Startup/Login.ps1
# Interactive Ran        00:00:00.4170     ~/.config/powershell/Startup/Interactive.ps1
# Exit        Registered                   ~/.config/powershell/Startup/Exit.ps1

# Which files a -Command shell would run
Invoke-ShellStartup ~/.config/powershell/Startup -Interactive $false -WhatIf

# In a module
if (Test-InteractiveShell) { Set-PSReadLineKeyHandler -Chord Ctrl+g -Function ClearScreen }
```

## Not included (for now)

- `<Phase>.d/` folders read in name order. A file can dot-source its own pieces in the order
  it wants; the timing then covers the whole file.
- System-wide files (an `/etc` equivalent) and per-host files (`Microsoft.PowerShell_profile.ps1`):
  pwsh already reads those.
- Exit on a closed window, SIGHUP or SIGTERM.
- Detecting `-Interactive` (`-i`): the console host ignores it and doesn't load PSReadLine.
- A separate file for every shell after `All` (zsh's `.zprofile`): `All.ps1` covers it.
- A separate `Update-ShellLevel` command: easy to split off later if wanted.

## Migration from the dotfiles

`profile.d/` becomes `Startup/`: `env.ps1` and `profile.ps1` merge into `All.ps1` (or
`All.ps1` dot-sources a paths file), `login.ps1` becomes `Login.ps1` without its logout
registration, `rc.ps1` becomes `Interactive.ps1` and keeps sourcing `rc.d/`, and
`Update-ShellLevel` goes. `logout.ps1` becomes `Exit.ps1` only if it does something, because
its presence turns Exit on.

## Decisions (2026-12-15)

1. File and phase names follow pwsh's switches: `All`, `Login`, `Interactive`, `Exit`.
2. `Login` runs before `Interactive`.
3. No separate file for every shell after `All`: the old `profile.ps1` folds into `All.ps1`.
4. Exit is on when `Exit.ps1` exists (interactive shells only), and runs in the session.
5. The shell level is part of `Invoke-ShellStartup`, with no separate command for now.
6. A login shell is one that is interactive or was started with `-Login`.
