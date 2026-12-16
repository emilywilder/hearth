# Spec: Hooks

Status: approved 2026-12-15.

## Purpose

pwsh has at most one handler for each of the moments a shell user wants to react to:
`LocationChangedAction` holds one delegate, `prompt` is one function, `PSConsoleHostReadLine` is
one function, and `AddToHistoryHandler` is one delegate. Whoever sets it last wins, and tools
overwrite each other (oh-my-posh, atuin, zoxide, direnv integrations). Hooks gives each moment a
list of named handlers, which run in order and fail independently, plus a way to see what is
wired and whether another tool has replaced it.

## Events

Names follow .NET convention: `-ing` before the moment, `-ed` after it.

| Event | When | Handler gets (`$_` and the first argument) | Handler returns |
| --- | --- | --- | --- |
| `LocationChanged` | After the current location changes, by any command (`cd`, `Set-Location`, `Push-/Pop-Location`, in a function too), not when the path stays the same | `OldPath`, `NewPath` (PathInfo) | Ignored |
| `Prompting` | Before the prompt is drawn | `Status`: the status of the last command line, a `Hearth.CommandStatus` (below) | Ignored |
| `CommandStarting` | After a line is accepted, before it runs; not for empty lines | `Line` | Ignored |
| `HistoryAdding` | Before a line goes into history | `Line` | `[AddToHistoryOption]` or `[bool]` (see below) |
| `Exiting` | When the shell exits (also at the end of `-Command`/`-File`) | Nothing | Ignored |

Each event's argument is an object with a type name (`Hearth.LocationChangedEventArgs`, …), so
handlers can use `$_.NewPath` or `param($e)`.

### The status of the last line

`Prompting` works out whether the last command line failed, from `$?` (passed in), whether a
program ran on that line (a new value in `$LASTEXITCODE`), the records it added to `$Error`, and
the history entry. The result is a `Hearth.CommandStatus`: `Succeeded`, `Code`, `Text`,
`ExitCode`, `StatementSucceeded`, `Errors`, `Line`, `StartTime`, `EndTime`, `Duration` and
`IsNew`. `specs/Prompt.md` defines them, with examples.

- It is built once per history entry. A redraw or an empty Enter keeps it, with `IsNew` false.
- Programs that hooks run don't count, as `$LASTEXITCODE` is restored after them.
- Hearth's prompt uses the same object, so hooks and the prompt agree.

## Commands

### Register-ShellHook

```
Register-ShellHook [-Event] <ShellEvent> [-Action] <scriptblock> -Name <string> [-PassThru]
Register-ShellHook [-Event] <ShellEvent> -CommandName <string> [-Name <string>] [-PassThru]
```

- `-Action` follows `Register-EngineEvent`. `-CommandName` names a function or script that is
  looked up at each call, so redefining it takes effect.
- `-Name` identifies the hook. Registering the same name for the same event again replaces the
  handler in place and keeps its position, so a profile can be run again safely. `-Name` is
  required with `-Action`. With `-CommandName` it defaults to the command name.
- Handlers run in the order they were registered.
- The first registration for an event wires it into the shell (see Wiring). Before that,
  importing the module changes nothing.
- `-PassThru` returns the registration (below).

### Unregister-ShellHook

```
Unregister-ShellHook [-Name] <string[]> [-Event <ShellEvent>] [-WhatIf] [-Confirm]
Unregister-ShellHook -InputObject <Hearth.ShellHook[]> [-WhatIf] [-Confirm]   # from the pipeline
```

Wildcards in `-Name`. A name that matches nothing is an error, as with `Unregister-Event`. The
wiring stays in place and does nothing once an event has no handlers.

### Get-ShellHook

```
Get-ShellHook [[-Name] <string[]>] [-Event <ShellEvent[]>]
```

Returns `Hearth.ShellHook` objects in run order:

| Property | |
| --- | --- |
| `Event` | `ShellEvent` |
| `Name` | |
| `Action` / `CommandName` | One of the two |
| `Order` | Position within the event |
| `Errors` | How many times the handler has failed |
| `LastError` | The last ErrorRecord, or `$null` |

Default table view: Event, Order, Name, Action (shortened) / CommandName, Errors.

### Get-ShellEvent

```
Get-ShellEvent [[-Event] <ShellEvent[]>]
```

Returns one `Hearth.ShellEventStatus` per event: `Event`, `HookCount`, `Status`, `Detail`.

| Status | Meaning |
| --- | --- |
| `Wired` | Hearth's handler is the current one. |
| `Replaced` | Another tool replaced Hearth's handler since, so the hooks won't run. `Detail` says what to do, e.g. "register after atuin init". |
| `Unwired` | No hook registered yet, so nothing is wired. |
| `Unavailable` | Needs PSReadLine, which isn't loaded. |
| `Manual` | `Prompting`: the prompt function must call `Invoke-ShellEvent` (see Wiring). `Detail` says whether a call has been seen since the last registration. |

### Invoke-ShellEvent

```
Invoke-ShellEvent [-Event] <ShellEvent> [-Succeeded <bool>] [-ArgumentObject <object>]
```

Runs an event's hooks. It exists for the `Prompting` event, which the prompt function triggers
itself, and for tests. For `Prompting`, `-Succeeded` passes `$?`, which the prompt must read in
its first statement.
For other events, `-ArgumentObject` replaces the arguments the event normally builds.
For `HistoryAdding`, it returns the combined answer.

## Behaviour

- **Failures are isolated.** A handler that throws is reported once as a warning (event,
  name, message). Its `Errors` and `LastError` are updated, and the other handlers still run.
- **The session state is preserved.** `$LASTEXITCODE` and `$Error` are the same after the hooks
  run as before, so the prompt and the user see the last command's result, not a hook's.
  `$?` can't be preserved, which is why `Prompting` passes it in.
- **Output goes to the host**, except for `HistoryAdding`, where it is the answer.
- **Scope:** a scriptblock runs in the scope it was created in, as with `Register-EngineEvent`.
  To change session variables, use `$global:`.
- **Changes during a run:** registering or unregistering inside a handler takes effect from the
  next time the event fires.
- **`HistoryAdding` answers:** each handler returns an `AddToHistoryOption` (`SkipAdding`,
  `MemoryOnly`, `MemoryAndFile`) or a bool (`$true` = `MemoryAndFile`, `$false` = `SkipAdding`).
  No output means no objection. The strictest answer wins, and the handler that was there before
  (PSReadLine's default, which keeps lines that look like secrets out of the file) also counts.
- **`Exiting` limits:** the runspace is closing. Commands from modules that aren't loaded yet
  can't load (e.g. `Join-Path` if Management hasn't been used), but .NET calls and loaded
  commands work. This is documented in the help. Running a whole script at exit is Startup's
  job (logout script).
- **Path comparison:** `LocationChanged` fires only when the path changes, compared ordinally on
  Linux and ignoring case on Windows and macOS.

## Wiring

| Event | Extension point | Notes |
| --- | --- | --- |
| `LocationChanged` | `$ExecutionContext.InvokeCommand.LocationChangedAction` | The previous delegate is kept and called first. |
| `Prompting` | none: manual call | See below. |
| `CommandStarting` | Wraps `PSConsoleHostReadLine` | The wrapper's first statement calls the previous function, because PSReadLine reads `$?` there. atuin replaces this function without chaining, so register after `atuin init`; `Get-ShellEvent` reports `Replaced` otherwise. |
| `HistoryAdding` | `Set-PSReadLineOption -AddToHistoryHandler` | The previous handler is kept and counts toward the answer. |
| `Exiting` | `Register-EngineEvent PowerShell.Exiting` | Its own subscriber. The other subscribers keep running. |

**Why `Prompting` is manual.** Wrapping `prompt` breaks in two ways. Any tool that defines
`prompt` later (oh-my-posh, starship, the user) silently drops the wrapper. And the wrapper's own
statements change `$?` before the original prompt can read it, so every wrapped prompt would show
the wrong status. The prompt function calls the hooks instead:

```powershell
function prompt {
    $succeeded = $?                       # must be the first statement
    Invoke-ShellEvent Prompting -Succeeded $succeeded
    "$PWD> "
}
```

Hearth's Prompt feature does this itself. Other prompts need that one line.

**Remove-Module** puts back each previous handler whose Hearth wiring is still current. Wiring
that another tool has replaced since is left alone, because that tool may chain to it.

## Examples

```powershell
# Window title follows the location
Register-ShellHook LocationChanged { $Host.UI.RawUI.WindowTitle = $_.NewPath } -Name Title

# Time every command, once
Register-ShellHook Prompting -Name Timer {
    $s = $_.Status
    if ($s.IsNew -and $s.Duration.TotalSeconds -gt 5) { Write-Host "took $($s.Duration)" -ForegroundColor DarkGray }
}

# Keep lines that start with a space out of history entirely
Register-ShellHook HistoryAdding -Name NoSpace { if ($_.Line.StartsWith(' ')) { 'SkipAdding' } }

# What is wired, and what's registered
Get-ShellEvent
Get-ShellHook | Format-Table

# Remove hooks
Get-ShellHook -Event LocationChanged | Unregister-ShellHook
Unregister-ShellHook Timer
```

## Not included (for now)

- Priorities or ordering beyond registration order.
- A periodic or timer event (`Register-ObjectEvent` on a Timer already covers this).
- An event after a command ends: `Prompting` with `Status` covers that.
- The line as history stores it vs as it runs (zsh's extra preexec arguments).

## Decisions (2026-12-15)

1. Plain nouns, no product prefix (`ShellHook`, `ShellEvent`). This applies to all features.
2. Event names as above.
3. `-Name` is required with `-Action`.
4. `$Error` is restored after hooks run.
5. `ShellEvent` is a `[ValidateSet]` string with tab completion.