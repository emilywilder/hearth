# Spec: Directory stack

Status: approved 2026-12-15. Named directories are built in plan 1.4, the stack in 1.6, after
Prompt.

## Purpose

pwsh can go back (`cd -` and `cd +` since 6.2, the last 20 locations), and `Push-Location` keeps
an explicit stack. But you can't see either list, you can't jump to the third one back, the
history repeats a directory every time you return to it, and the location stack only holds what
you pushed on purpose. Long paths you visit often have no short names.

The directory stack records where you work, whichever command took you there. It keeps each
directory once, most recent first, and you can list it and jump to any entry by its number.
Named directories give long paths short names that work with `cd` and show up in paths.

## Model

### The stack

- **Entries.** A list of file system directories, most recent first, each one once. Entry 0 is
  always the current location; entry 1 is where you were before it, and so on.
- **When it records.** At each prompt, through the `Prompting` event (Hooks), the stack records
  the directory the prompt is in (decision 2). The prompt function must call
  `Invoke-ShellEvent Prompting`; the Hearth Prompt does. Changes made inside a running command
  or script don't count unless you are still there at the next prompt, so `Get-ChildItem -Recurse
  | ForEach-Object { Push-Location $_; …; Pop-Location }` doesn't fill the stack. `cd`,
  `Set-Location`, `Push-Location`, `Pop-Location`, `Switch-Location` and drive changes (`D:`) all
  count the same way, because the stack only compares directories.
- **No duplicates.** A directory already in the stack moves to the top instead of being added
  again. Two paths are the same directory when they compare equal under the rules Paths uses:
  case ignored on Windows and kept on Linux and macOS; `/` and `\` treated alike on Windows;
  trailing separators ignored.
- **Size.** At most `-Size` entries (default 20, the same as pwsh's `cd -` history); the oldest
  go first.
- **Only the file system.** Locations in other providers (`HKCU:\`, `Env:`, `Cert:\`) are not
  recorded (decision 4). pwsh's own `cd -` still covers them. While you are in one, entry 0 is
  the last directory recorded.
- **Missing directories** are dropped when the stack is read: a deleted directory can't be
  entered, so there's no point listing it.
- **State is per process.** The stack lives in the module. A child shell starts with an empty
  one.

### Named directories

- A **named directory** is a short name for a directory: `src` for `~/src`.
- Each one is also a **PowerShell drive** of that name (decision 5), so `cd src:`, `cd src:\hearth`
  and tab completion on `src:\` work wherever pwsh takes a path. Native programs don't know about
  drives; for them use `(Get-NamedDirectory src).Path`.
- **Short form.** A path is shown with `~` for `$HOME` and `name:` for a named directory it is
  under, whichever gives the shortest result, and only if that is shorter. `C:\Users\me\src\hearth`
  becomes `src:\hearth`. Because `~` and drives are pwsh syntax, the short form is itself a path
  you can type. The stack shows this form. The prompt (plan 1.5) will use it too.

## Commands

### Enable-DirectoryStack, Disable-DirectoryStack

```
Enable-DirectoryStack [-Size <int>]
Disable-DirectoryStack
```

- **Enable** starts recording by registering a `Prompting` hook named `DirectoryStack`
  (Hooks), and records the current location. It is the command for `Interactive.ps1`; running
  it again only changes `-Size`.
- **Disable** stops recording and keeps the entries.
- Neither command changes the location or pwsh's own history and location stack.
- When no prompt has called `Invoke-ShellEvent Prompting` yet, and the current prompt function is
  neither the Hearth prompt nor one whose text calls it, Enable warns, so the stack doesn't
  silently stay empty. (At startup the prompt hasn't run yet, so the warning names the call to
  add rather than claiming it is missing.)

### Get-DirectoryStack

```
Get-DirectoryStack [[-Index] <int[]>]
```

- Returns one `Hearth.DirectoryStackEntry` per entry, from 0 (the current location) up. With
  `-Index`, only those entries.
- An index past the end is an error that doesn't stop the others.
- It works even when recording is off: the list is then the current location plus whatever was
  recorded.

| Property | |
| --- | --- |
| `Index` | Position, from 0 (the current location) |
| `Path` | The full file system path |
| `ShortPath` | The short form (`~`, `name:`) |

Default table view: Index, ShortPath (headed `Path`).

`Path` takes the pipeline, so `Get-DirectoryStack | Where-Object Path -like '*hearth*' |
Select-Object -First 1 | Set-Location` works.

### Switch-Location

```
Switch-Location [[-Index] <int>]
```

- Goes to entry `-Index`, 1 by default (where you were before).
- The entry then counts as visited: at the next line it moves to the top, and the location you
  left becomes entry 1.
- `Switch-Location 1` twice goes back and forth between two directories, like `cd -`.
- `Switch-Location 0` stays where you are.
- An index past the end is an error.
- `-Index` takes the pipeline by property name, so `Get-DirectoryStack 3 | Switch-Location`
  works.
- It changes the location with `Set-Location`, so `LocationChanged` hooks run as usual.

### Clear-DirectoryStack

```
Clear-DirectoryStack
```

- Removes every entry except the current location. Takes `-WhatIf` and `-Confirm`.

### Get-NamedDirectory, Set-NamedDirectory, Remove-NamedDirectory

```
Get-NamedDirectory [[-Name] <string[]>]
Set-NamedDirectory [-Name] <string> [-Path] <string>
Remove-NamedDirectory [-Name] <string[]>
```

- **Get** returns `Hearth.NamedDirectory` objects (`Name`, `Path`), sorted by name. Wildcards in
  `-Name`. An unknown name without wildcards is an error.
- **Set** makes the name, or points an existing one at a new directory. It is the command for a
  startup file, and running it again gives the same result.
  - `-Path` is resolved like a Paths argument (`~`, relative paths, drives) and must be an
    existing directory.
  - A name that is already a drive not made by Set (`C`, `Env`, `HKCU`, `Function`) is refused.
  - Both refusals are errors that don't stop the script.
  - Takes `-WhatIf`.
- **Remove** removes the names and their drives. Takes `-WhatIf`.
- A name is letters, digits, `_` and `-`, and doesn't start with a digit, so it can't be taken
  for a drive letter or an index.

### ConvertTo-ShortPath

```
ConvertTo-ShortPath [[-Path] <string[]>]
```

- Returns the short form of each path. Without `-Path` it uses the current location.
- Paths in other providers come back as pwsh shows them.
- `-Path` takes the pipeline, by value and by property name.
- This is what `ShortPath` and the prompt use. Exporting it lets your own prompt or window title
  use it too.

## Behaviour

- **Importing changes nothing.** Nothing is recorded until `Enable-DirectoryStack`. No drive is
  made until `Set-NamedDirectory`.
- **Remove-Module** unregisters the hook and removes the drives that `Set-NamedDirectory` made.
- **pwsh's own lists stay as they are.**
  - `cd -` and `cd +` keep working.
  - `Push-Location`, `Pop-Location` and `Get-Location -Stack` keep their stack.
  - The directory stack only watches; it never changes either list.
- **Several lines in one go** (`cd a; cd b`, or a pasted block) record only the directory the
  next prompt shows: `a` is never recorded, because no prompt was shown there.
- **An empty Enter** records nothing new: the directory is already at the top.
- **Nested prompts** (`$Host.EnterNestedPrompt()`, the debugger) record like the top level when
  their prompt calls `Invoke-ShellEvent Prompting`.

## Examples

```powershell
# Interactive.ps1
Enable-DirectoryStack
Set-NamedDirectory src ~/src
Set-NamedDirectory dot ~/src/dotfiles

cd ~/src/hearth/src/Hearth
cd /tmp
cd ~/Downloads
Get-DirectoryStack

# Index Path
#     0 ~/Downloads
#     1 /tmp
#     2 src:/hearth/src/Hearth
#     3 ~

Switch-Location 2      # back to src:/hearth/src/Hearth
Switch-Location        # and back to ~/Downloads

cd dot:\powershell     # a named directory as a drive
& code (Get-NamedDirectory dot).Path   # for a native program
```

## Compared with pwsh and zsh (background)

| | pwsh `cd -`/`cd +` | pwsh `Push-Location` | zsh (`auto_pushd`, `pushd_ignore_dups`) | Directory stack |
| --- | --- | --- | --- | --- |
| Records | every location change | only `Push-Location` | every `cd` | the directory at each prompt |
| Duplicates | yes | yes | no | no |
| Visible | no | `Get-Location -Stack` | `dirs -v` | `Get-DirectoryStack` |
| Jump by number | no | no | `cd +N` | `Switch-Location N` |
| Short names | no | no | `hash -d`, `~name` | `Set-NamedDirectory`, `name:` |

zsh's `~name` isn't pwsh syntax: on the command line pwsh expands only `~` itself. A drive is
pwsh's own way to give a directory a short name, and cmdlets, tab completion and `Resolve-Path`
already understand it.

## Not included (for now)

- Saving the stack between sessions, or ranking entries by frequency and recency (as `z` and
  zoxide do).
- Jumping by part of a name (`Switch-Location hearth`). Use `Where-Object`, as in the example
  above.
- Removing single entries. `Clear-DirectoryStack` clears everything except the current location.
- Locations in other providers.
- Expanding `~name` on the command line.
- Passing named directories to child processes.

## Migration from the dotfiles

- `rc.ps1` stops importing `Zsh.Directories`, and pwsh's own `cd`, `pushd`, `popd` and `pwd`
  aliases come back.
- `Enable-DirectoryStack` replaces `setopt auto_pushd pushd_ignore_dups`.
- `Get-DirectoryStack` replaces `dirs -v`.
- `Switch-Location N` replaces `cd +N`.
- `Set-NamedDirectory` replaces `Add-NamedDirectory` (`Zsh.PromptEscapes`).

## Decisions (2026-12-15)

1. Nouns: `DirectoryStack` for the list, `Switch-Location` to jump, `NamedDirectory` for the
   names.
2. The stack is recorded at `Prompting`, not `LocationChanged` (which fires inside scripts too, so
   a loop would push out everything) or `CommandStarting` (which wraps `PSConsoleHostReadLine`:
   atuin replaces that function without chaining, and it needs PSReadLine). `Prompting` records
   exactly the directories you saw a prompt in. So the stack is built after Prompt (plan 1.6),
   and named directories, which Prompt uses, before it (plan 1.4).
3. Entry 0 is the current location, so `Switch-Location 1` means "back".
4. Only file system directories are recorded.
5. Named directories are drives, and the short form is `name:` and `~`: what you see is
   something you can type.
6. The stack holds 20 entries by default, like pwsh's `cd -` history.
