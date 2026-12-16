# Spec: Repository info

Status: approved 2026-12-15, revised after review.

## Purpose

A prompt usually shows the repository you are in: the branch, an operation in progress (a merge,
a rebase), and whether there are changes. pwsh has nothing for this. The usual ways in are:

- **posh-git:** its own prompt and its own settings;
- **oh-my-posh, starship:** a separate program at every prompt;
- **calling git yourself:** each call changes `$LASTEXITCODE`. Hearth's status (`Hearth.CommandStatus`)
  uses that variable to tell whether a program ran on the last line. So a prompt that calls git
  would make every line look like it ran a program.

Hearth's `Get-Repository` returns the repository's state as an object. It leaves the session as it
was, and doesn't start git outside a repository. How the state looks is up to the prompt block: in
pwsh the block is the format, so there are no format strings for now.

## Model

### Hearth.Repository

| Property | |
| --- | --- |
| `Vcs` | `git` (the only backend for now) |
| `Root` | The top of the work tree, with the platform's separators |
| `Name` | The last part of `Root` |
| `RelativePath` | Where you are below `Root`: `.` at the top, else `src\Hearth` |
| `GitDir` | The repository folder (`.git`, or a worktree's own folder) |
| `Branch` | The branch name. During a rebase, the branch being rebased. `$null` when detached |
| `Detached` | Whether HEAD is detached |
| `Commit` | The full commit id of HEAD; `$null` on a branch with no commits yet |
| `Action` | The operation in progress, a `Hearth.RepositoryAction` (below); `None` when there is none |

With `-Status` (otherwise `$null`, so "not checked" differs from "clean"):

| Property | |
| --- | --- |
| `Staged`, `Unstaged`, `Untracked`, `Conflicted` | Counts of files |
| `Upstream` | The upstream branch (`origin/main`), or `$null` |
| `Ahead`, `Behind` | Commits ahead of and behind the upstream; `$null` without one |

`ToString()` gives the short form: the branch, or the first 7 characters of the commit when
detached, then `|` and the action when there is one: `main`, `main|rebase`, `1a2b3c4`. So
`"⎇  $repo"` works in a block.

### Hearth.RepositoryAction

An enum, read from the files git leaves in its folder (no git call):

| Value | Short form | git leaves |
| --- | --- | --- |
| `None` | | |
| `Merge` | `merge` | `MERGE_HEAD` |
| `Rebase` | `rebase` | `rebase-merge`, or `rebase-apply/rebasing` |
| `ApplyMailbox` | `am` | `rebase-apply/applying` |
| `CherryPick` | `cherry-pick` | `CHERRY_PICK_HEAD` |
| `Revert` | `revert` | `REVERT_HEAD` |
| `Bisect` | `bisect` | `BISECT_LOG` |

The short form is what `ToString()` uses. A plain and an interactive rebase can't be told apart: since
git 2.26 both leave `rebase-merge/interactive`, and git's own prompt shows `REBASE` for both.

## Commands

### Get-Repository

```
Get-Repository [[-LiteralPath] <string[]>] [-Status]
```

- Returns a `Hearth.Repository` for the repository the folder is in, or nothing outside one.
- **`-LiteralPath`** defaults to the current location. It takes the pipeline by property name
  (alias `PSPath`), so `Get-ChildItem -Directory | Get-Repository` lists the repositories in a
  folder.
- **`-Status`** adds the counts and the upstream, from one `git status --porcelain=v2 --branch`.
  Untracked files follow git's `status.showUntrackedFiles` setting.
  That is one more git call, which takes longer in a large work tree. Without it, one git call
  answers everything else.
- **Nothing is an error that a prompt meets every day.** No output, and no error, for:
  - a folder outside a repository, inside `.git`, or in a bare repository;
  - a location outside the file system (`HKCU:\`);
  - git not installed.
- **Errors** (written, not thrown, as elsewhere in Hearth): a path that doesn't exist, and git
  failing in a repository (a corrupt one, say). `-ErrorAction Ignore` silences them in a block.

## Behaviour

- **Importing changes nothing.**
- **The session is left as it was.** `$LASTEXITCODE` (the same object, so Hearth's status still
  tells), `$?` before the call, and `$Error`. git is started as a .NET process, not as a pwsh
  native command, so `$PSNativeCommandUseErrorActionPreference` doesn't apply either.
- **git isn't started outside a repository.** It first looks for a `.git` folder or file in the
  folder and those above it, which takes well under a millisecond; starting git takes about 65ms on
  Windows. With `GIT_DIR` set, git is always asked.
- **No locks.** git runs with `--no-optional-locks`, so a prompt's `git status` never holds
  `index.lock` while your own git command runs.
- **Text is UTF-8.** git's output is read as UTF-8 whatever the console's code page, so branch
  names with non-ASCII letters come out right.
- **Submodules:** changes inside a submodule's own work tree don't count as changes (git's
  `--ignore-submodules=dirty`). A moved submodule commit does.
- **Display:** a table with `Name`, `Head` (the short form), `Changes` (`+2 ~1 ?3 !1` for staged,
  unstaged, untracked and conflicted, or `clean`), `Upstream` (`origin/main ↑1 ↓2`) and `Root`.
  `Changes` and `Upstream` are empty without `-Status`.
- **Speed.** The prompt must always show current, correct information.
  - **Now:** nothing is cached. Each call asks git.
  - **For large repositories,** turn on git's own file-system monitor:
    `git config core.fsmonitor true` (Windows and macOS, git 2.37+). It is a long-lived process per
    repository that keeps `git status` fast and is always correct. `Get-Repository` gains from it
    with no Hearth code, because it runs git.

## Examples

```powershell
# The dotfiles' prompt: the branch after the path
Enable-Prompt -Left {
    Format-PromptText $_.ShortPath -Foreground Green -Bold
    if ($repo = Get-Repository) { ' '; Format-PromptText "⎇  $repo" -Foreground Cyan -Bold }
    '> '
}

# Changes and upstream, zsh's check-for-changes and more
Enable-Prompt -Right {
    if ($repo = Get-Repository -Status) {
        if ($repo.Staged)   { Format-PromptText "+$($repo.Staged)" -Foreground Green }
        if ($repo.Unstaged) { Format-PromptText "!$($repo.Unstaged)" -Foreground Yellow }
        if ($repo.Ahead)    { " ↑$($repo.Ahead)" }
        if ($repo.Behind)   { " ↓$($repo.Behind)" }
    }
}

# Which repositories in ~/src have uncommitted changes
Get-ChildItem ~/src -Directory | Get-Repository -Status |
    Where-Object { $_.Staged -or $_.Unstaged } | Select-Object Name, Branch, Staged, Unstaged
```

## A flags mode: measured, not added

`-Status` always counts. A mode that only says whether there are changes of each kind was
considered. It would run quick checks that stop at the first file they find: `git diff --quiet`,
`git diff --cached --quiet`, and the first line of `git ls-files --others --exclude-standard`.

Measured on Windows, 2026-12-15, in a work tree of 50,000 files (git 2.56; ms per call):

| Call | ms | ms with `core.fsmonitor` |
| --- | --- | --- |
| `git rev-parse …` (what every call runs) | 74 | 73 |
| `git status --porcelain=v2 --branch` (`-Status`) | 90 | 87 |
| `git diff --quiet` | 89 | 79 |
| `git diff --cached --quiet` | 75 | 74 |
| `git ls-files --others`, first line | 93 | 90 |

Starting git is most of the cost. Three quick checks would take about three times as long as the one
status call, so flags would be slower, not faster. Counts it is. In this measurement the file-system
monitor made little difference; it matters more for larger trees and slower disks.

## Not included (for now)

- **Format strings (possible later).** A `Format-Repository`, or a `-Format` on `ToString()`, that
  parses a format string such as `'⎇  {Branch}{Action:|}'` over the object's properties. Until then
  the prompt block formats the object, and a layout's theme (Prompt spec, later) can colour it.
- **Caching (possible later).** Allowed for this feature, as long as the prompt always shows current
  and correct information. Two ways:
  - **A watched cache:** the last answer per repository. A `FileSystemWatcher` on the work tree and
    the git folder drops it on any change, and also on a watcher error or overflow. Otherwise git is
    asked.
  - **A long-lived git process** per repository, such as `git cat-file --batch` for refs. git status
    has no batch mode, so this would cover the branch and commit only.
  - **Design rule 7:** either would be an exception to it, for this feature only. It would be
    recorded in `design.md` when it is built.
- **Other VCSs** (hg, svn, jj). The object has `Vcs` and the backend is internal, so one can be added
  without changing the interface. There is no public way to register a backend.
- **Hooks into the lookup** (zsh's `+vi-*`). Add to the object in the block instead.
- **Rebase progress** (step 2 of 5), stash count, and tag names when detached. Each is cheap to add
  later.
- **Running git in the background.**

## Migration from the dotfiles

| zsh / Zsh.VcsInfo | Hearth |
| --- | --- |
| `zstyle ':vcs_info:*' enable git` | (always git) |
| `formats '⎇  %b'`, then `$vcs_info_msg_0_` | `"⎇  $(Get-Repository)"` in the block |
| `%b`, `%a`, `%i`, `%r`, `%R`, `%S` | `Branch`, `Action`, `Commit`, `Name`, `Root`, `RelativePath` |
| `check-for-changes`, `%c`, `%u` | `-Status`, then `Staged`, `Unstaged` |
| `disable-patterns` (slow shares) | Don't call it there: `if ($_.Path -notlike '\\*') { … }` |

## Decisions (2026-12-15)

1. **No format strings for now.** The block formats the object, and `ToString()` covers the common
   case. A later version could parse a format string.
2. **One command, `Get-Repository`, with the `-Status` switch** as the opt-in for the slower part. No
   global settings.
3. **Counts** of staged, unstaged, untracked and conflicted files, plus ahead and behind. Untracked
   files are counted, unlike zsh, because the counts come from the same call. A separate flags
   mode was measured and would be slower (see "A flags mode").
4. **Quiet outside a repository**, so a block needs no `-ErrorAction`.
5. **git as a .NET process,** to leave `$LASTEXITCODE` alone and read UTF-8. No cache for now.
   Caching, or a long-lived git process, is allowed later, as long as the prompt always shows current
   and correct information.
6. **Names:**
   - `Get-Repository`, `Hearth.Repository`, `Hearth.RepositoryAction`, and the nested module
     `Hearth.Repository`;
   - considered and not chosen: `Get-RepositoryStatus`, `Get-VersionControl`, and `Get-VcsInfo`
     (zsh's name).
