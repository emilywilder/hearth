# Spec: Paths

Status: approved 2026-12-15.

## Purpose

PATH-like variables (`PATH`, `PSModulePath`, `CDPATH`, …) are one string joined by the platform's
separator. pwsh gives no help with them: a profile builds them with string joins, every nested
shell adds its entries again, and nothing shows which entries are missing or repeated, or which
tool put them there. Paths treats such a variable as a list of entries kept in named groups, in
an order you set, with no duplicates, shows each entry's state, and tells you when something
else changed the variable.

## Model

- **Variable.** Any environment variable of the process whose value is a list joined by
  `[IO.Path]::PathSeparator` (`;` on Windows, `:` elsewhere). `PATH` is the default. Only the
  process environment changes; nothing is written to the registry or to files.
- **Group.** A named, ordered list of entries of one variable. The variable is the groups'
  entries joined in group order.
- **Same entry.** Two entries are the same when they match after normalising (below). A
  variable never holds the same entry twice: the first one in group order wins.

### Groups

Each variable has the groups you make, and two built-in ones:

| Group | Holds | Place | If removed outside Paths |
| --- | --- | --- | --- |
| `Added` | Entries that appeared in the variable without Paths putting them there | First | Dropped silently: they were never Paths' |
| Your groups | What `Set-PathGroup` and `Add-PathEntry -Group` put there | In the order you set, before `Default` | Put back, with a warning |
| `Default` | What the variable held when Paths first saw it, and what `Add-PathEntry` adds without `-Group` | Last | Put back, with a warning |

- `Default` is "what this shell started with, and what you added without choosing a group".
  Those entries came from the parent process or from you, so they raise no warning.
- `Added` is "something changed the variable behind Paths' back": `conda activate`, a tool's
  prompt hook, a script. It comes first because such tools almost always prepend so that they
  win, and a later Paths write shouldn't silently change which `python` runs.
- Both built-ins can be moved, not removed, and their names can't be used for your groups.
- Groups are made the first time a command names them. A new group goes before `Default`
  unless placed elsewhere.

### What Paths knows, and when it looks

Paths owns every group except `Added`. For each variable it remembers what it knows: the value
it last wrote, or, before its first write, the value when it first saw the variable (the
baseline, all in `Default`).

Each command that changes a variable first reads it and compares it with what Paths knows:

1. **Unknown entries** go to `Added`, each with one warning:
   `PATH: 'C:\x\bin' was added outside Paths; give it a group: Move-PathEntry 'C:\x\bin' -Group <name>`
2. **Known entries that are gone** are put back, each with one warning:
   `PATH: 'C:\y' was removed outside Paths and is put back; to drop it: Remove-PathEntry 'C:\y'`
3. The command makes its change, and the variable is written in full, in group order.

After the write every entry is known, so each change warns once. `-WarningAction Ignore`
silences the warnings. Between commands the variable is left alone.

`Get-*` commands show the same view (unknown entries under `Added`) but don't warn and change
nothing. The first Paths command on a variable takes its baseline, whichever it is: if that is a
`Get`, entries that appear before the first write count as `Added`; otherwise they count as
`Default`. Nothing is lost either way; only the label differs.

### Normalising

Used only to compare; the entry is written as given (after resolving, below).

| | Windows | Linux | macOS |
| --- | --- | --- | --- |
| Case | ignored | kept | kept |
| `/` and `\` | the same | different | different |
| Trailing separator | ignored, except on a root (`C:\`, `/`) | ignored, except on `/` | ignored, except on `/` |
| `.` and `..` segments | resolved | resolved | resolved |

macOS volumes usually ignore case, but not always, so case is kept there. Empty entries are
dropped: on Unix an empty entry means the current directory, which is rarely meant and unsafe.

### Resolving

Paths given to a command are resolved the way pwsh resolves a path argument: `~`, relative
paths and PowerShell drive paths become full file system paths, so `./bin` doesn't change
meaning with every `cd`. The directory doesn't have to exist. Entries already in the variable
are taken as they are.

## Commands

All commands take `-Variable <string>` (default `PATH`). The ones that change something take
`-WhatIf` and `-Confirm`; the ones that add, move or set entries take `-PassThru` to return
those entries.

### Get-PathEntry

```
Get-PathEntry [[-Group] <string[]>] [-Variable <string>]
```

Returns one `Hearth.PathEntry` per entry of the variable, in order. Wildcards in `-Group`.

| Property | |
| --- | --- |
| `Variable` | The variable's name |
| `Group` | The group that holds it, `Added` or `Default` included |
| `Index` | Position in the variable, from 0 |
| `Path` | The entry as written |
| `Status` | `Present` (a directory), `Missing` (nothing there), `NotDirectory` (a file), `Duplicate` (a later copy of an earlier entry: only in a variable Paths hasn't written yet) |

Default table view: Index, Group, Status, Path.

### Add-PathEntry, Remove-PathEntry, Move-PathEntry

```
Add-PathEntry [-Path] <string[]> [-Group <string>] [-First] [-Variable <string>]
Remove-PathEntry [-Path] <string[]> [-Variable <string>]
Remove-PathEntry -Duplicate [-Variable <string>]
Move-PathEntry [-Path] <string[]> -Group <string> [-First] [-Variable <string>]
```

- **Add** puts entries at the end of a group, or at its start with `-First`, in the order given.
  Without `-Group` they go to `Default`: at its end they come after the inherited system
  directories, so those still win; with `-First` they come before them, but still after your
  groups. An entry already in the variable moves to the new place. Add warns about a directory
  that doesn't exist, since at the prompt that is usually a typo; the entry is added anyway.
  `-Group Added` is refused.
- **Remove** takes entries out of whatever group holds them, and they stay out: they are no
  longer known, so they don't come back. An entry that isn't there is an error that doesn't stop
  the others. If a tool adds a removed `Added` entry again, it is new again and warns again.
  `-Duplicate` only removes later copies, for a variable Paths hasn't written yet.
- **Move** puts entries into another group, at its end or with `-First` at its start.
  `Move-PathEntry X -Group Default` accepts an added entry as one of the shell's own;
  `-Group Added` gives one back to the tool that added it.
- `-Path` takes pipeline input by property name, so `Get-PathEntry | Where-Object Status -eq
  Missing | Remove-PathEntry` works.

### Get-PathGroup, Set-PathGroup, Move-PathGroup, Remove-PathGroup

```
Get-PathGroup [[-Name] <string[]>] [-Variable <string>]
Set-PathGroup [-Name] <string> [[-Path] <string[]>] [-Before <string> | -After <string>] [-Variable <string>]
Move-PathGroup [-Name] <string> (-Before <string> | -After <string>) [-Variable <string>]
Remove-PathGroup [-Name] <string[]> [-Variable <string>]
```

- **Get** returns `Hearth.PathGroup` objects in order: `Variable`, `Name`, `Index`, `Path`
  (the entries, `string[]`). Default table view: Index, Name, Count, Path.
- **Set** makes a group or replaces its entries with exactly `-Path`; without `-Path` the
  entries stay, so `Set-PathGroup Dev -Before User` only places the group. It is the command
  for a startup file: running it again gives the same result. It doesn't warn about missing
  directories: a startup file often lists one that appears later (`~/.cargo/bin` before rustup
  is installed). A new group goes before `Default` unless `-Before` or `-After` places it; an
  existing group keeps its place unless they are given. `Set-PathGroup Default` is allowed and
  replaces the inherited entries too, that is, the system's PATH for this shell. `Added` is
  refused.
- **Move** changes a group's place, the built-ins included.
- **Remove** removes a group and its entries from the variable. The built-ins can't be removed.
- An unknown group name in `-Before`, `-After`, `Move` or `Remove` is an error.

## Behaviour

- **State is per process.** Groups live in the module. A child process inherits only the
  variable's value, which becomes its baseline, all in `Default`. When the child's startup runs
  the same `Set-PathGroup` calls, the groups claim their entries again, so the child ends with
  the same value as its parent instead of a longer one. Entries that were in the parent's
  `Added` are inherited in the child: they are in `Default`, without a warning, and so after
  your groups instead of first.
- **Re-running is safe.** `Set-PathGroup` with the same entries changes nothing and warns about
  nothing, so running the profile again (`. $PROFILE`) doesn't grow the variable.
- **Tools that undo their change.** `conda activate` prepends an entry; the next Paths write puts
  it in `Added` and warns. `conda deactivate` restores the value from before activation: the
  conda entry is gone and stays gone, and anything you added with Paths in between is missing
  from that value, so the next Paths write puts it back with a warning.
- **Tools that rebuild the variable at every prompt** (mise's hook) show up in `Added` and warn
  once per entry. `Move-PathEntry … -Group <name>` makes them known.
- **Missing directories are kept** and shown as `Missing`. They do no harm (the command lookup
  skips them at once), and a directory that appears later works in the current shell straight
  away. Only `Add-PathEntry` warns about them.
- **`-WhatIf`** names each entry or group that would change, and the variable.
- **Importing changes nothing**; `Get-*` commands change nothing either, even on a variable with
  duplicates.

## Examples

```powershell
# All.ps1
Set-PathGroup User '~/bin', '~/.local/bin', '~/.cargo/bin', '~/.local/share/powershell/Scripts'
if ($IsMacOS) {
    Set-PathGroup MacPorts /opt/local/bin, /opt/local/sbin
    Set-PathGroup Apps /Library/TeX/texbin, '~/Library/Application Support/JetBrains/Toolbox/scripts'
}

# What is on PATH, and from where
Get-PathEntry

# Index Group    Status  Path
#     0 Added    Present /home/me/miniconda3/bin
#     1 User     Present /home/me/bin
#     2 User     Missing /home/me/.cargo/bin
#     3 Default  Present /usr/local/bin
#     4 Default  Present /usr/bin

# The next change after conda activated itself
Add-PathEntry ./target/release -Group Dev
# WARNING: PATH: '/home/me/miniconda3/bin' was added outside Paths; give it a group: Move-PathEntry '/home/me/miniconda3/bin' -Group <name>

# Keep conda first, under a name
Set-PathGroup Conda -Before User
Move-PathEntry /home/me/miniconda3/bin -Group Conda

# A quick addition, after the system's directories
Add-PathEntry ~/scratch/tools

# Clean up a variable another tool keeps
Remove-PathEntry -Duplicate -Variable __MISE_ORIG_PATH

# Modules from a checkout first
Add-PathEntry ~/src/hearth/src -Group Dev -Variable PSModulePath
```

## Compared with zsh (background)

zsh ties the array `$path` to `PATH`, and `typeset -U path` keeps it unique; the order is
whatever the assignments built (`path=(~/bin $path)`). It compares entries exactly, has no
groups and doesn't notice changes made by others. Paths keeps the uniqueness, adds names and an
order you can change later, follows each platform's rules for what counts as the same directory,
and reports changes made behind its back.

## Not included (for now)

- Writing the user or machine environment (the Windows registry, shell rc files).
- Passing group names to child processes (for example in an extra environment variable).
- Entries that contain the separator (quoted `"C:\a;b"` on Windows).
- Expanding variables written inside entries (`%SystemRoot%`): pwsh expands `$HOME` in
  arguments, and Paths resolves `~` itself.
- Watching the variable between commands: changes by others are noticed at the next Paths
  command that changes the variable.
- `PATHEXT` and other lists that aren't paths.

## Migration from the dotfiles

`profile.ps1` becomes the `Set-PathGroup` lines in the example above, in `All.ps1`. The
`__MISE_ORIG_PATH` clean-up becomes `Remove-PathEntry -Duplicate -Variable __MISE_ORIG_PATH`.
`Get-ZshPath` and `Set-ZshPath` go.

## Decisions (2026-12-15)

1. Nouns `PathEntry` and `PathGroup`; `-Variable` for variables other than `PATH`.
2. Entries no group claims are in the built-in group `Default`, last; new groups go before it.
3. Entries something else adds are in the built-in group `Added`, first, with one warning each.
   Paths owns the other groups: their entries removed by something else are put back, with a
   warning.
4. Missing directories are kept and shown as `Missing`; only `Add-PathEntry` warns about them.
5. macOS compares with case, like Linux.
6. Paths given to a command are resolved to full paths (`~`, relative, PowerShell drives).
7. `Add-PathEntry` without `-Group` adds to `Default`.
