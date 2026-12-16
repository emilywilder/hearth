# Spec: Prompt

Status: approved 2026-12-15, revised after review.

## Purpose

pwsh's prompt is one function, `prompt`, that returns a string. Everything else is up to you:

- `$?` must be read in its first statement, or it's lost.
- `$?` only covers the line's last statement. `$LASTEXITCODE` keeps an old program's code across
  later lines. So neither alone says whether the last line failed.
- A right-hand prompt needs cursor escapes and width sums.
- A prompt of more than one line needs `Set-PSReadLineOption -ExtraPromptLineCount`, or PSReadLine
  redraws it wrong.
- One bad line in it leaves the shell without a prompt.

Tools that solve this (oh-my-posh, starship) run a separate program at every prompt and use their own
config language.

Hearth's prompt stays in-process and in pwsh. You write the left and right prompts as
scriptblocks. Each gets an object with what a prompt shows: the status of the last line (as an
object of its own), the short path, the user, the host, and whether the shell is elevated. Hearth
does the plumbing:

- reads `$?`;
- runs the `Prompting` hooks;
- places the right prompt;
- tells PSReadLine how many lines the prompt has;
- keeps a broken block from breaking the shell.

## Model

### Left and right

- **Parts.** The prompt is a left part, which ends where you type, and an optional right part,
  drawn at the right edge of one of the left part's lines.
- **Blocks.** Each part is a scriptblock. What a block outputs is joined with no separator, so it
  can output several pieces.
- **The context.** Each block gets a `Hearth.PromptContext` object as `$_` and as its first argument
  (as hook handlers do). It is built once per prompt, so both blocks see the same values.
- **Styles** are ANSI escape sequences in the text, from `$PSStyle` or `Format-PromptText`. They take
  no columns when the right prompt is placed.

### Hearth.PromptContext

| Property | |
| --- | --- |
| `Status` | The status of the last command line, a `Hearth.CommandStatus` (below) |
| `Path` | The current location as pwsh shows it |
| `ShortPath` | `ConvertTo-ShortPath` of it: `~`, `name:` (named directories) |
| `UserName` | `[Environment]::UserName` |
| `HostName` | The host name up to the first `.` |
| `Elevated` | Administrator on Windows, root elsewhere |
| `ShellLevel` | `$env:SHLVL` as a number (Startup counts it), 0 when unset |
| `NestedPromptLevel` | `$NestedPromptLevel`: 1 or more in a nested prompt or the debugger |

Repository info (plan 1.7) isn't part of it: the block calls `Get-Repository` when it wants it.

### The status of the last line: Hearth.CommandStatus

pwsh gives two signals, and neither alone says "did the last line fail":

- **`$?`** covers only the last statement. A function counts as succeeded when its own last
  statement did, even if a program inside it failed.
- **`$LASTEXITCODE`** is the code of the last native program, from any earlier line. It is never
  reset.

Nushell makes it one fact by turning a program's non-zero exit into an error. pwsh only does that
when you opt in with `$PSNativeCommandUseErrorActionPreference`. So Hearth puts the pieces together
itself, and keeps them visible in one object:

| Property | |
| --- | --- |
| `Succeeded` | The verdict: false when `$?` was false, or when a program that ran on this line exited non-zero |
| `Code` | An int, 0 exactly when `Succeeded`. Otherwise the exit code of the program that ran last on this line, when it failed, or else 1 |
| `Text` | `Code` as text. On Windows, status codes are in hex (`0xC000013A` for Ctrl+C, not `-1073741510`). `ToString()` returns it, so `"$($_.Status)"` works |
| `ExitCode` | The exit code of a program that ran **on this line**, or `$null`; never a stale `$LASTEXITCODE` |
| `StatementSucceeded` | `$?` as it was: whether the line's last statement succeeded |
| `Errors` | The error records added to `$Error` during this line. Shown, not counted in `Succeeded`, because errors silenced with `-ErrorAction SilentlyContinue` land there too |
| `Line` | The command line, from history |
| `StartTime`, `EndTime`, `Duration` | From the history entry |
| `IsNew` | True at the first prompt after the line ran. False on a redraw of the same prompt or after an empty Enter |

**How "a program ran on this line" is told.** Each program run stores a new boxed int in
`$LASTEXITCODE`, so a different object from the one seen at the last prompt means a new run.

**It belongs to the history entry.** A redraw and an empty Enter, which adds no history, keep the
same status, as zsh does. Only `IsNew` changes, so "took 12s" can be shown once.

Example lines, typed in order:

| Line | `Succeeded` | `Code` | `ExitCode` | `StatementSucceeded` | `Errors` | `IsNew` |
| --- | --- | --- | --- | --- | --- | --- |
| `git status` outside a repository | false | 128 | 128 | false | 0 | true |
| `Get-ChildItem` | true | 0 | `$null` | true | 0 | true |
| `function build { dotnet build; 'done' }; build`, and the build fails | false | 1 | 1 | true | 0 | true |
| `Get-Item nosuch -ErrorAction SilentlyContinue` | true | 0 | `$null` | true | 1 | true |
| `Get-Item nosuch` | false | 1 | `$null` | false | 1 | true |
| `cmd /c exit 3; Get-Date` | false | 3 | 3 | true | 0 | true |
| (empty Enter) | false | 3 | 3 | true | 0 | false |

What the rows show:

- **Row 2:** the stale `$LASTEXITCODE` (128) is ignored.
- **Row 3:** the failure is caught, though `$?` is true.
- **Row 4:** the error is visible, and the line still counts as succeeded.
- **Row 6:** the program's failure counts, though a cmdlet ran after it.
- **Row 7:** nothing new ran.

**Hooks builds it.** `Invoke-ShellEvent Prompting` works out the status, and its hook argument
becomes `Status`, which replaces today's `Succeeded`, `ExitCode` and `History`.

- The prompt uses that same object, so hooks and the prompt always agree.
- Prompt depends on Hooks, never the other way, as design rule 8 asks.
- This changes `Hooks.md`, `Hearth.Hooks.psm1` and their tests. That is a separate commit, made
  when Prompt is built. Hearth isn't released, so nothing outside breaks.

### Layouts

A layout is the whole prompt setting: a `Hearth.PromptLayout` with `Name`, `Description`, `Left`,
`Right`, `RightLine` and `RightIndent`.

- **Now:** `Get-Prompt` returns the active layout, and `Enable-Prompt` takes the same properties
  from the pipeline. So `$work = Get-Prompt; …; $work | Enable-Prompt` switches between layouts in a
  session.
- **Later:** layouts saved as `.ps1` files, and colour themes as JSON (see "Not included").

Three rules keep that later step open:

1. **A block is self-contained.** It uses only `$_` and commands, never variables from your profile.
   Saving a layout keeps only a block's text, not its scope. Hearth calls every block the same way,
   so one read back from a file behaves the same as one written in the profile.
2. **A layout is a plain object.** It holds only text, numbers and blocks, so it can be written out
   again.
3. **Styles use the theme's terms.** `Format-PromptText`'s parameters (`Foreground`, `Background`,
   `Bold`, `Italic`, `Underline`, `Reverse`) have the names and values a theme entry will use. A
   later `-Style` is then only a lookup.

## Commands

### Enable-Prompt, Disable-Prompt

```
Enable-Prompt [[-Left] <scriptblock>] [[-Right] <scriptblock>] [-RightLine <int>]
              [-RightIndent <int>] [-Name <string>] [-Description <string>]
Disable-Prompt
```

- **Enable** installs Hearth's `prompt` function and keeps the one that was there before. It is the
  command for `Interactive.ps1`.
  - Calling it again changes only the parameters it is given, and puts Hearth's prompt back if
    another tool has replaced it since.
  - Every parameter also takes the pipeline by property name, so a `Hearth.PromptLayout` can be
    piped in.
  - `-Left` defaults to pwsh's own prompt with the short path: `PS ~\src> `, with one more `>` per
    nested prompt.
  - `-Right` defaults to none. `-Right {}` removes it.
  - `-RightLine` is the line of the left prompt the right one goes on, counted like an array index.
    The default, 0, is the first line; -1 is the last.
  - `-RightIndent` is the number of columns left free at the right edge, 1 by default.
- **Disable** puts back the prompt that was there before. It does nothing when the prompt is no
  longer Hearth's (another tool or your profile has defined one since): that one stays.

### Get-Prompt

```
Get-Prompt
```

Returns the active `Hearth.PromptLayout`, with two more properties:

| Property | |
| --- | --- |
| `Name`, `Description` | As set; empty by default |
| `Left`, `Right` | The blocks (`Left` is the default one when none was given) |
| `RightLine`, `RightIndent` | As set |
| `Installed` | Whether `prompt` is still the function Enable installed |
| `LastError` | The last error a block threw, or `$null` |

### Get-PromptContext

```
Get-PromptContext [-Succeeded <bool>]
```

- Returns the `Hearth.PromptContext` for the current line. It is for your own `prompt` function, if
  you'd rather write the whole thing yourself, and for trying a block out:
  `& $block (Get-PromptContext)`.
- `-Succeeded` passes `$?`, read in the prompt's first statement. Without it, a line whose last
  statement failed counts as succeeded unless a program on it failed.

### Format-PromptText

```
Format-PromptText [-Text] <string> [-Foreground <string>] [-Background <string>]
                  [-Bold] [-Italic] [-Underline] [-Reverse]
```

- Returns the text with the escape sequences for its style before it and `$PSStyle.Reset` after
  it. It's shorter than `"$($PSStyle.Bold)$($PSStyle.Foreground.Green)$x$($PSStyle.Reset)"`.
- A colour is one of the names in `$PSStyle.Foreground` (`Green`, `BrightBlack`), a number from 0
  to 255, or `#RRGGBB`. An unknown colour is an error.
- Empty or `$null` text gives an empty string, with no sequences, so an empty piece adds nothing.
- `-Text` takes the pipeline.
- It works outside prompts too.

## Behaviour

- **Importing changes nothing.** The prompt is replaced only by `Enable-Prompt`.
- **What the prompt does, in order:**
  1. reads `$?`;
  2. runs the `Prompting` hooks (`Invoke-ShellEvent Prompting`), which also works out the status,
     so the directory stack and other hooks run before the prompt is drawn;
  3. builds the context, with that status;
  4. calls the left and right blocks;
  5. places the right prompt;
  6. sets PSReadLine's `ExtraPromptLineCount` to the number of lines above the input line, when
     PSReadLine is loaded and the number has changed.
- **The session state is preserved.** After the prompt, `$LASTEXITCODE` and `$Error` are what the
  last command left. Errors inside the blocks don't land in `$Error`.
- **A broken block doesn't break the shell.**
  - When the left block throws, the default left prompt is drawn.
  - When the right block throws, there is no right prompt.
  - Either way the error is reported once as a warning, not at every prompt, and kept in
    `Get-Prompt`'s `LastError`. Enabling again with a new block reports again.
  - Blocks run with `$ErrorActionPreference` set to `Stop`, so an error a block writes counts as
    a failure too. Use `-ErrorAction Ignore` for errors a block expects.
- **The right prompt:**
  - **Default line.** It goes on the first line by default. With a prompt of two or more lines,
    that line is above the input, so PSReadLine never redraws it: typing and inline suggestions
    leave it alone.
  - **One-line prompts.** There the first line is the input line, so typing or a long inline
    suggestion can write over it. `-RightLine -1` puts it on the last line of a longer prompt, as
    zsh does, with the same risk.
  - **Fit.** It is left out when it doesn't fit beside its line with a column to spare.
  - **Line breaks** in it become spaces.
  - **Width.** Double-width characters (CJK, most emoji) count as two columns, as the console host
    counts them.
  - **Resizing.** It is drawn once, with the prompt, and isn't moved when the window is resized.
- **Another tool's prompt.** oh-my-posh, starship or a `function prompt` later in the profile
  replaces Hearth's: the last definition wins. `Get-Prompt` then shows `Installed` as false. Hearth
  never wraps or overrides another prompt.
- **Remove-Module** puts back the previous prompt, if Hearth's is still the current one.
- **Your own prompt** can use Hearth's parts without `Enable-Prompt`:

  ```powershell
  function prompt {
      $succeeded = $?                                   # must be the first statement
      Invoke-ShellEvent Prompting -Succeeded $succeeded
      $ctx = Get-PromptContext -Succeeded $succeeded
      "$($ctx.ShortPath)> "
  }
  ```

## Examples

```powershell
# Interactive.ps1: pwsh's look with short paths, and the status when the last line failed
Enable-Prompt -Right {
    if (-not $_.Status.Succeeded) { Format-PromptText "↳ $($_.Status)" -Foreground Red }
}

# The dotfiles' prompt, two lines, with the right prompt on the first:
#   ~\src\hearth ⎇  main                                        ↳ 1 ↓2
#   ● emily@host %
Enable-Prompt -Name dotfiles -Left {
    $repo = Get-Repository                            # plan 1.7
    Format-PromptText $_.ShortPath -Foreground Green -Bold
    if ($repo) { ' '; Format-PromptText "⎇  $repo" -Foreground Cyan -Bold }
    "`n"
    Format-PromptText '● ' -Foreground ($_.Status.Succeeded ? 'Green' : 'Red') -Bold
    Format-PromptText "$($_.UserName)@$($_.HostName) $($_.Elevated ? '#' : '%') " -Foreground White -Bold
} -Right {
    if (-not $_.Status.Succeeded) { Format-PromptText "↳ $($_.Status)" -Foreground Red }
    if ($_.ShellLevel -ge 2) { Format-PromptText " ↓$($_.ShellLevel)" -Foreground White }
}

# How long a slow command took, shown once
Enable-Prompt -Right {
    $s = $_.Status
    if ($s.IsNew -and $s.Duration.TotalSeconds -ge 5) {
        Format-PromptText "$([int]$s.Duration.TotalSeconds)s" -Foreground BrightBlack
    }
}

# Switch between layouts in a session
$full = Get-Prompt
Enable-Prompt -Left { '> ' } -Right {} -Name minimal
$full | Enable-Prompt

Get-Prompt            # what is set, and whether it is still installed
Disable-Prompt        # back to the prompt that was there before
```

## Compared with pwsh and others (background)

| | pwsh `prompt` | oh-my-posh, starship | zsh `PROMPT`, `RPROMPT` | nushell | Hearth |
| --- | --- | --- | --- | --- | --- |
| Written in | pwsh | their own config (JSON, TOML) | `%` escapes | closures (`PROMPT_COMMAND`) | pwsh scriptblocks |
| Runs | in-process | a separate program each time | in-process | in-process | in-process |
| Last line's status | `$?` (first statement only), `$LASTEXITCODE` (may be old) | an exit code | `%?` | `$env.LAST_EXIT_CODE`; a failing program is an error | `Status` object |
| Right prompt | by hand | yes | `RPROMPT` | `PROMPT_COMMAND_RIGHT` | `-Right` |
| Several lines | by hand, plus `ExtraPromptLineCount` | yes | yes | yes | yes |
| Hooks before drawing | no | no | `precmd` | `pre_prompt` | `Prompting` |

## Not included (for now)

- **Layout files (planned).** A layout saved as a `.ps1` file that returns a hashtable. It stays
  pwsh because it holds code.

  ```powershell
  # two-line.ps1
  @{
      Name      = 'two-line'
      Theme     = 'default'
      RightLine = 0
      Left      = { Format-PromptText $_.ShortPath -Style path; "`n> " }
      Right     = { if (-not $_.Status.Succeeded) { Format-PromptText "↳ $($_.Status)" -Style error } }
  }
  ```

  - **Commands:**
    - `Import-PromptLayout x.ps1` runs the file and returns a layout to pipe into `Enable-Prompt`;
    - `Export-PromptLayout -Path x.ps1` writes the active layout from its blocks' text;
    - `Save-PromptLayout -Name`, `Get-PromptLayout`, `Switch-PromptLayout` and
      `Remove-PromptLayout` keep named layouts in a folder.
  - **Trust:** a layout file runs code, as a profile does. The help will say so.
- **Themes (planned).** Colours as JSON, since they are pure data:

  ```json
  { "Version": 1, "Name": "default",
    "Styles": { "path": { "Foreground": "Green", "Bold": true }, "error": { "Foreground": "Red" } } }
  ```

  - A layout names a theme, and its blocks use `Format-PromptText -Style path`.
  - Changing the theme recolours a layout without touching its code.
  - `Import-` and `Export-PromptTheme`.
- **A `%` escape language** like zsh's. It could come back in the experimental repo, on top of
  `Format-PromptText` and the context.
- **Other prompt kinds:**
  - a transient prompt (earlier prompts drawn shorter);
  - a continuation prompt (PSReadLine's `ContinuationPrompt` covers it);
  - the window title.
- **PSReadLine's `-PromptText`**, which recolours the end of the prompt while the input doesn't
  parse. Set it with `Set-PSReadLineOption` to match the end of your left prompt.
- **Right prompt redraws:** on resize, or to hide it when typing reaches it.
- **Running blocks in the background or caching their output** (design rule 7).

## Migration from the dotfiles

- `function global:LeftPrompt { Expand-PromptEscape '…' }` and `RightPrompt` become the `-Left` and
  `-Right` blocks of `Enable-Prompt`, which replaces `Enable-ZshPrompt`.
- The escapes map to the context and `Format-PromptText`:

  | Escape | Replacement |
  | --- | --- |
  | `%~` | `$_.ShortPath` |
  | `%d` | `$_.Path` |
  | `%n` | `$_.UserName` |
  | `%m` | `$_.HostName` |
  | `%?` | `$_.Status` |
  | `%(?.a.b)` | `$_.Status.Succeeded ? 'a' : 'b'` |
  | `%L`, `%(2L…)` | `$_.ShellLevel` |
  | `%#` | `$_.Elevated ? '#' : '%'` |
  | `%B%F{green}…%f%b` | `Format-PromptText … -Foreground Green -Bold` |

- `Enable-ZshPrompt -RightPromptLine` becomes `-RightLine`, which now defaults to the first line.
  `$RightPromptIndent` becomes `-RightIndent`. The comment in `prompt.ps1` about `-RightPromptLine 0`
  and the ListView goes.
- `Set-PSReadLineOption -PromptText` stays, with `Format-PromptText` instead of
  `Expand-PromptEscape`.

## Decisions (2026-12-15)

1. **pwsh data, no escape language.** The prompt is scriptblocks with a context object and
   `Format-PromptText` (design rule 5).
2. **The status is an object** (`Hearth.CommandStatus`) that shows its parts as well as a verdict.
   It is worked out once, in Hooks' `Prompting`, so hooks and the prompt agree.
3. **The default left prompt is pwsh's own** (`PS <path>> `) with the short path.
4. **The right prompt goes on the first line by default.** It suits PSReadLine's inline
   suggestions, which redraw the input line.
5. **Names:**
   - `Enable-`, `Disable-` and `Get-Prompt`;
   - `Get-PromptContext`;
   - `Format-PromptText`;
   - `Hearth.PromptContext`, `Hearth.CommandStatus` and `Hearth.PromptLayout`.
6. **A broken block warns once**, and its last error is kept in `Get-Prompt`.
7. **Layouts and themes come later.** Layouts will be `.ps1` files, because they hold code, and
   colour themes JSON, because they are data. The rules under "Layouts" keep that open.
