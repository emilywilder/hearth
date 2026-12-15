# Spec: Startup

Status: draft for review, 2026-12-15.

## Purpose

pwsh reads one profile file per host and scope, and every kind of shell reads the same files:
`pwsh -Command`, a script run with `-File`, and an interactive terminal all run the same code.
Anything slow or interactive (PSReadLine options, prompt, tool inits) has to guard itself, and
nothing helps a profile tell which kind of shell it is in. Startup splits the profile into
phases kept in one folder, runs each phase only in the shells it is meant for, isolates a
failing file, records what ran and how long it took, and offers an opt-in logout script.

## Phases

A startup folder holds up to four files, all optional:

| File | Runs in | Typical content |
| --- | --- | --- |
| `env.ps1` | Every shell, including `-Command` and `-File` | Environment variables, PATH, helpers that scripts need |
| `login.ps1` | Login shells (below) | Session-wide setup: agents, tool settings for interactive use |
| `interactive.ps1` | Interactive shells | PSReadLine, prompt, keybindings, completions, aliases, tool inits |
| `logout.ps1` | At exit of an interactive shell | Cleanup, session log |

Order: `env`, `login`, `interactive`, then `logout` at exit. `login` comes before
`interactive` so that what it sets up for the session is there when the interactive setup runs.

**Shell kinds.**

- **Interactive**: PSReadLine is loaded when the profile runs. The console host loads it for
  an interactive shell, and not for `-Command`, `-File` or `-NonInteractive`, except with
  `-NoExit`. Hosts that load it (VS Code's extension) count as interactive too.
- **Login**: the shell is interactive, or pwsh was started with `-Login` in any spelling pwsh
  accepts. pwsh has no other notion of a login shell: terminals rarely pass `-Login`, and on
  Windows it does nothing else. Treating every interactive shell as a login shell means
  `login.ps1` runs where people expect it.

| Start | Phases |
| --- | --- |
| `pwsh` in a terminal, `pwsh -Login`, `pwsh -NoExit -Command` | env, login, interactive; logout at exit |
| `pwsh -Login -Command`, `-Login -File` | env, login |
| `pwsh -Command`, `-File`, `-NonInteractive` | env |
| `pwsh -NoProfile` | nothing (pwsh doesn't run the profile) |

## Commands

### Invoke-ShellStartup

```
Invoke-ShellStartup [-Path] <string> [-Interactive <bool>] [-Login <bool>] [-WhatIf] [-Confirm]
```

Called once, from the profile:

```powershell
# $HOME/.config/powershell/profile.ps1 (CurrentUserAllHosts)
Invoke-ShellStartup (Join-Path $PSScriptRoot startup)
```

- Updates the shell level (below), then runs the phase files for this shell kind, in order.
- `-Interactive` and `-Login` override the detection, for hosts it gets wrong and for tests.
- `-WhatIf` lists the files that would run, and runs nothing.
- When `logout.ps1` exists and the shell is interactive, registers it as an `Exiting` hook
  named `Logout` (Hooks), so it shows in `Get-ShellHook`.
- Running it again (`. $PROFILE`) is safe: the shell level isn't counted twice, the `Logout`
  hook is replaced in place, and `Get-ShellStartup` shows the latest run.

### Get-ShellStartup

```
Get-ShellStartup
```

Returns one `Hearth.StartupFile` per phase of the last run, in run order:

| Property | |
| --- | --- |
| `Phase` | `Env`, `Login`, `Interactive`, `Logout` |
| `Path` | Full path |
| `Status` | `Ran`, `Failed` (stopped by an error), `Missing` (no file), `Skipped` (not this kind of shell), `Registered` (logout, waiting for exit) |
| `Duration` | TimeSpan; `$null` unless it ran |
| `Error` | The ErrorRecord that stopped the file, or `$null` |

Default table view: Phase, Status, Duration, Path. The object also carries the run's
`Interactive`, `Login` and `ShellLevel`, shown by `Format-List`.

### Test-InteractiveShell, Test-LoginShell

```
Test-InteractiveShell
Test-LoginShell
```

Return `[bool]` by the rules above, for code outside the phase files (a module, a function).
Inside a phase file the answer is already known from which file runs.

## Behaviour

- **Scope.** Each file runs in the scope `Invoke-ShellStartup` was called from, as if it were
  dot-sourced there. From the profile that is the global scope, so variables, functions and
  aliases a file defines stay in the session. `$PSScriptRoot` and `$PSCommandPath` are the
  file's own, and error positions point into it.
- **Failures are isolated.** An error that stops a file is written as an error (red, in
  `$Error`), the file's `Status` becomes `Failed`, and the next phase still runs. Errors that
  don't stop a file are left alone, as in any script.
- **Output** from a file goes where a profile's output goes.
- **Shell level.** `$env:SHLVL` is the nesting depth of shells, read by prompts and tools.
  `Invoke-ShellStartup` adds one to it once per process: a missing, negative or non-numeric
  value counts as 0. The marker that this process has counted lives in the process
  (`AppContext`), so child processes don't inherit it and re-running the profile doesn't count
  twice. It happens before `env.ps1`, so every phase sees the new value.
- **Logout runs in the session.** It runs in the closing runspace as an `Exiting` hook, so it
  sees the session's functions and variables and adds no noticeable time to exit. The Hooks
  limit applies: modules that aren't loaded can't load at exit, so registering logout loads
  `Microsoft.PowerShell.Management` and `Microsoft.PowerShell.Utility` if they aren't already
  (they nearly always are in an interactive shell). Logout doesn't run when the terminal or
  console window is closed, or on a signal: pwsh gives no reliable hook there.
- **Timing** uses a Stopwatch per file. Startup adds no caching or deferral.

## Examples

```powershell
# What ran, and how long it took
Get-ShellStartup

# Phase   Status    Duration          Path
# Env     Ran       00:00:00.0312     ~/.config/powershell/startup/env.ps1
# Login   Ran       00:00:00.0040     ~/.config/powershell/startup/login.ps1
# Interactive Ran   00:00:00.4170     ~/.config/powershell/startup/interactive.ps1
# Logout  Registered                  ~/.config/powershell/startup/logout.ps1

# Which files a -Command shell would run
Invoke-ShellStartup ~/.config/powershell/startup -Interactive $false -WhatIf

# In a module
if (Test-InteractiveShell) { Set-PSReadLineKeyHandler -Chord Ctrl+g -Function ClearScreen }
```

## Not included (for now)

- `<phase>.d/` folders read in name order. A phase file can dot-source its own pieces in the
  order it wants, which is what the dotfiles do today; the timing then covers the phase file.
- System-wide files (an `/etc` equivalent) and per-host files (`Microsoft.PowerShell_profile.ps1`):
  pwsh already reads those.
- Logout on a closed window, SIGHUP or SIGTERM.
- Detecting `-Interactive` (`-i`): the console host ignores it and doesn't load PSReadLine.
- A phase between `env` and `login` for every shell (zsh's `.zprofile`): `env.ps1` covers it.

## Migration from the dotfiles

`profile.d/` becomes `startup/`: `env.ps1` and `profile.ps1` merge into `env.ps1` (or `env.ps1`
dot-sources a paths file), `rc.ps1` becomes `interactive.ps1` and keeps sourcing `rc.d/`,
`login.ps1` drops its logout registration, `Update-ShellLevel` goes. `logout.ps1` is only kept
if it does something, because its presence turns logout on.

## Decisions to make

1. **Phase names:** `env`, `login`, `interactive`, `logout`. `interactive` instead of `rc`,
   because it says when it runs.
2. **Order:** `login` before `interactive` (zsh reads `.zlogin` last).
3. **No phase for every shell after `env`**: the old `profile.ps1` folds into `env.ps1`.
4. **Logout is on when `logout.ps1` exists** (interactive shells only), run in the session. The
   old module needed a call from the login file because it ran logout in a fresh runspace,
   which made every exit slower.
5. **Shell level is part of `Invoke-ShellStartup`**, with no separate command. Alternative: an
   `Update-ShellLevel` command for profiles that don't use Startup.
6. **Login = interactive or `-Login`**, as now. Alternative: `-Login` only, which leaves
   `login.ps1` unused in most terminals.
