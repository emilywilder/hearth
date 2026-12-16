# Hearth.Repository
# :: Get-Repository: the state of the git repository a folder is in, as a Hearth.Repository object.
# :: Spec: docs/specs/Repository.md.
#
# How git is asked
# :: One `git rev-parse` gives the git folder, whether this is a work tree, its top, the path below
# :: it and HEAD's commit. The branch comes from the HEAD file in the git folder, which says
# :: "ref: refs/heads/<branch>", or holds a commit id when detached. The reftable ref store leaves
# :: "ref: refs/heads/.invalid" there; then `git symbolic-ref` is asked. -Status adds one
# :: `git status --porcelain=v2 --branch -z`.
#
# Pitfalls
# :: git runs as a .NET process, not as a native command: a native command stores a new
# ::   $LASTEXITCODE, which Hearth's status (Hooks) takes as "a program ran on this line". It also
# ::   lets the output be read as UTF-8 whatever the console's code page.
# :: Outside a repository git isn't started: a .git folder or file above the folder is looked for
# ::   first (well under a millisecond; starting git takes ~65ms on Windows).
# :: `rev-parse --symbolic-full-name HEAD` prints "HEAD" both when detached and on a branch with no
# ::   commits yet, so it can't tell them apart; hence the HEAD file.
# :: Refusals are written with WriteError, never throw (see Hearth.Directories.psm1).

# Hearth.RepositoryAction: a real enum with that full name, built once per session (a PowerShell
# enum can't have a namespace, and Add-Type would compile C# at import). Re-importing reuses it.
if (-not ('Hearth.RepositoryAction' -as [type])) {
    $assembly = [Reflection.Emit.AssemblyBuilder]::DefineDynamicAssembly(
        [Reflection.AssemblyName]::new('Hearth.Repository.Types'), [Reflection.Emit.AssemblyBuilderAccess]::Run)
    $enum = $assembly.DefineDynamicModule('Hearth.Repository.Types').DefineEnum('Hearth.RepositoryAction', 'Public', [int])
    $value = 0
    foreach ($name in 'None', 'Merge', 'Rebase', 'ApplyMailbox', 'CherryPick', 'Revert', 'Bisect') {
        $null = $enum.DefineLiteral($name, $value++)
    }
    $null = $enum.CreateType()
    Remove-Variable assembly, enum, value, name
}

# The short form of each action, as ToString() shows it
$script:ActionText = @{
    None = ''; Merge = 'merge'; Rebase = 'rebase'; ApplyMailbox = 'am'
    CherryPick = 'cherry-pick'; Revert = 'revert'; Bisect = 'bisect'
}

function New-RepositoryError {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param([string]$Message, [string]$Id, [Management.Automation.ErrorCategory]$Category, $Target,
        [type]$Type = [InvalidOperationException])
    [Management.Automation.ErrorRecord]::new($Type::new($Message), $Id, $Category, $Target)
}

# git's path with the platform's separators
function ConvertFrom-GitPath([string]$Path) {
    [IO.Path]::GetFullPath($Path.Replace('/', [IO.Path]::DirectorySeparatorChar))
}

# Whether $Directory or a folder above it has a .git folder or file (a worktree or submodule has a file)
function Test-GitAbove([string]$Directory) {
    for ($dir = [IO.DirectoryInfo]::new($Directory); $dir; $dir = $dir.Parent) {
        $dotGit = [IO.Path]::Combine($dir.FullName, '.git')
        if ([IO.Directory]::Exists($dotGit) -or [IO.File]::Exists($dotGit)) { return $true }
    }
    $false
}

# Runs git in $Directory and returns its exit code and output. Nothing in the session changes:
# no $LASTEXITCODE, no $Error.
function Invoke-Git([string]$GitPath, [string]$Directory, [string[]]$Arguments) {
    $info = [Diagnostics.ProcessStartInfo]::new($GitPath)
    # a prompt's git must never hold index.lock while your own git command runs
    $info.ArgumentList.Add('--no-optional-locks')
    foreach ($argument in $Arguments) { $info.ArgumentList.Add($argument) }
    $info.WorkingDirectory = $Directory
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $info.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    $process = [Diagnostics.Process]::Start($info)
    try {
        $process.StandardInput.Close()
        # both streams at once, or a full stderr pipe would stall git
        $errorText = $process.StandardError.ReadToEndAsync()
        $output = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        [pscustomobject]@{ ExitCode = $process.ExitCode; Output = $output; Error = $errorText.Result.Trim() }
    } finally {
        $process.Dispose()
    }
}

# The operation in progress, from the files git leaves in its folder
function Get-RepositoryAction([string]$GitDir) {
    $has = { param($name) Test-Path -LiteralPath ([IO.Path]::Combine($GitDir, $name)) }
    # git 2.26+ writes rebase-merge/interactive for every rebase, so -i can't be told apart
    if (& $has 'rebase-merge') { return 'Rebase' }
    if (& $has 'rebase-apply') { return (& $has 'rebase-apply/applying') ? 'ApplyMailbox' : 'Rebase' }
    if (& $has 'MERGE_HEAD') { return 'Merge' }
    if (& $has 'CHERRY_PICK_HEAD') { return 'CherryPick' }
    if (& $has 'REVERT_HEAD') { return 'Revert' }
    if (& $has 'BISECT_LOG') { return 'Bisect' }
    'None'
}

# HEAD's branch: @{ Branch; Detached }. During a rebase HEAD is detached, and the branch is the one
# being rebased.
function Get-RepositoryBranch([string]$GitPath, [string]$Directory, [string]$GitDir) {
    $head = [IO.File]::ReadAllText([IO.Path]::Combine($GitDir, 'HEAD')).Trim()
    if ($head -eq 'ref: refs/heads/.invalid') {
        # the reftable ref store keeps HEAD elsewhere
        $result = Invoke-Git -GitPath $GitPath -Directory $Directory -Arguments 'symbolic-ref', '-q', 'HEAD'
        $head = $result.ExitCode ? '' : "ref: $($result.Output.Trim())"
    }
    if ($head -like 'ref: *') {
        $ref = $head.Substring(5)
        return @{ Branch = ($ref -like 'refs/heads/*') ? $ref.Substring(11) : $ref; Detached = $false }
    }
    foreach ($file in 'rebase-merge/head-name', 'rebase-apply/head-name') {
        $path = [IO.Path]::Combine($GitDir, $file)
        if ([IO.File]::Exists($path)) {
            $name = [IO.File]::ReadAllText($path).Trim() -replace '^refs/heads/'
            if ($name -and $name -ne 'detached HEAD') { return @{ Branch = $name; Detached = $true } }
        }
    }
    @{ Branch = $null; Detached = $true }
}

# Adds the counts and upstream from `git status --porcelain=v2 --branch -z`
function Add-RepositoryStatus([pscustomobject]$Repository, [string]$GitPath, [string]$Directory, [Management.Automation.PSCmdlet]$Cmdlet) {
    $result = Invoke-Git -GitPath $GitPath -Directory $Directory -Arguments 'status', '--porcelain=v2', '--branch', '-z', '--ignore-submodules=dirty'
    if ($result.ExitCode) {
        $Cmdlet.WriteError((New-RepositoryError -Message "git status failed in '$($Repository.Root)': $($result.Error)" -Id 'GitStatusFailed' -Category ReadError -Target $Repository.Root))
        return
    }
    $staged = $unstaged = $untracked = $conflicted = 0
    $upstream = $ahead = $behind = $null
    $records = $result.Output.Split([char]0)
    for ($i = 0; $i -lt $records.Count; $i++) {
        $record = $records[$i]
        switch -Regex ($record) {
            '^# branch\.upstream (.+)$' { $upstream = $Matches[1] }
            '^# branch\.ab \+(\d+) -(\d+)$' { $ahead = [int]$Matches[1]; $behind = [int]$Matches[2] }
            '^[12] (.)(.)' {
                if ($Matches[1] -ne '.') { $staged++ }
                if ($Matches[2] -ne '.') { $unstaged++ }
                # a rename or copy is followed by its original path
                if ($record[0] -eq '2') { $i++ }
            }
            '^u ' { $conflicted++ }
            '^\? ' { $untracked++ }
        }
    }
    $Repository.Staged = $staged
    $Repository.Unstaged = $unstaged
    $Repository.Untracked = $untracked
    $Repository.Conflicted = $conflicted
    $Repository.Upstream = $upstream
    $Repository.Ahead = $ahead
    $Repository.Behind = $behind
}

# The short form: the branch, or the commit's first 7 characters when there is none, then |action
function Get-RepositoryText([pscustomobject]$Repository) {
    $head = $Repository.Branch ?? ($Repository.Commit ? $Repository.Commit.Substring(0, [Math]::Min(7, $Repository.Commit.Length)) : '')
    $action = $script:ActionText["$($Repository.Action)"]
    $action ? "$head|$action" : $head
}

# The Hearth.Repository for $Directory (a full path to an existing folder), or nothing outside one
function Get-RepositoryInfo([string]$Directory, [bool]$Status, [Management.Automation.PSCmdlet]$Cmdlet) {
    if (-not $env:GIT_DIR -and -not (Test-GitAbove $Directory)) { return }
    $git = Get-Command git -CommandType Application -TotalCount 1 -ErrorAction Ignore
    if (-not $git) { return }
    $gitPath = $git.Source

    # Outside a repository git prints nothing; in .git or a bare repository, "false" for
    # --is-inside-work-tree and then fails; on a branch with no commits, all but the commit
    $result = Invoke-Git -GitPath $gitPath -Directory $Directory -Arguments 'rev-parse', '--absolute-git-dir', '--is-inside-work-tree', '--show-toplevel', '--show-prefix', 'HEAD'
    $lines = $result.Output.Split("`n").ForEach({ $_.TrimEnd("`r") })
    if (-not $lines[0] -or $lines.Count -lt 2 -or $lines[1] -ne 'true') { return }
    if ($lines.Count -lt 4) {
        $Cmdlet.WriteError((New-RepositoryError -Message "git failed in '$Directory': $($result.Error)" -Id 'GitFailed' -Category ReadError -Target $Directory))
        return
    }
    $gitDir = ConvertFrom-GitPath $lines[0]
    $root = ConvertFrom-GitPath $lines[2]
    $prefix = $lines[3].TrimEnd('/')
    $commit = ($result.ExitCode -eq 0 -and $lines.Count -ge 5 -and $lines[4] -match '^[0-9a-f]{40,64}$') ? $lines[4] : $null
    $head = Get-RepositoryBranch -GitPath $gitPath -Directory $Directory -GitDir $gitDir

    $repository = [pscustomobject]@{
        PSTypeName   = 'Hearth.Repository'
        Vcs          = 'git'
        Root         = $root
        Name         = Split-Path -Leaf $root
        RelativePath = $prefix ? $prefix.Replace('/', [IO.Path]::DirectorySeparatorChar) : '.'
        GitDir       = $gitDir
        Branch       = $head.Branch
        Detached     = $head.Detached
        Commit       = $commit
        Action       = [Hearth.RepositoryAction](Get-RepositoryAction $gitDir)
        Staged       = $null
        Unstaged     = $null
        Untracked    = $null
        Conflicted   = $null
        Upstream     = $null
        Ahead        = $null
        Behind       = $null
    }
    $repository.psobject.Members.Add([psscriptmethod]::new('ToString', { Get-RepositoryText $this }))
    if ($Status) { Add-RepositoryStatus -Repository $repository -GitPath $gitPath -Directory $Directory -Cmdlet $Cmdlet }
    $repository
}

<#
.SYNOPSIS
    Gets the state of the git repository a folder is in.
.DESCRIPTION
    Returns a Hearth.Repository object: Vcs, Root, Name, RelativePath, GitDir, Branch, Detached,
    Commit and Action (a Hearth.RepositoryAction: None, Merge, Rebase, ApplyMailbox,
    CherryPick, Revert or Bisect). Its ToString() is the short form for a prompt:
    the branch (or the commit's first 7 characters when detached), then |action: main,
    main|rebase.

    Outside a repository, in a .git folder or a bare repository, outside the file system, or when
    git isn't installed, it returns nothing and writes no error, so a prompt block can call it
    anywhere.

    It leaves the session as it was: git runs as a .NET process, so $LASTEXITCODE and $Error don't
    change, and Hearth's status still tells whether your last line ran a program. git isn't
    started outside a repository. Nothing is cached: each call asks git. For a large repository,
    git's own file-system monitor makes it faster: git config core.fsmonitor true.
.PARAMETER LiteralPath
    The folder (or a file in it); the current location by default. Takes the pipeline, also by
    property name (PSPath), so Get-ChildItem -Directory | Get-Repository works.
.PARAMETER Status
    Also counts staged, unstaged, untracked and conflicted files, and gets the upstream branch with
    the commits ahead of and behind it. One more git call (git status). Without it those
    properties are $null. Untracked files follow git's status.showUntrackedFiles setting.
.EXAMPLE
    if ($repo = Get-Repository) { "⎇  $repo" }
.EXAMPLE
    Get-ChildItem ~/src -Directory | Get-Repository -Status | Where-Object { $_.Staged -or $_.Unstaged }
#>
function Get-Repository {
    [CmdletBinding()]
    [OutputType('Hearth.Repository')]
    param(
        [Parameter(Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('PSPath')]
        [string[]]$LiteralPath,
        [switch]$Status
    )
    process {
        if (-not $LiteralPath) {
            $location = $ExecutionContext.SessionState.Path.CurrentLocation
            if ($location.Provider.Name -eq 'FileSystem') { Get-RepositoryInfo -Directory $location.ProviderPath -Status $Status -Cmdlet $PSCmdlet }
            return
        }
        foreach ($path in $LiteralPath) {
            $provider = $null
            $drive = $null
            try {
                $resolved = $PSCmdlet.SessionState.Path.GetUnresolvedProviderPathFromPSPath($path, [ref]$provider, [ref]$drive)
            } catch {
                $PSCmdlet.WriteError((New-RepositoryError -Message $_.Exception.Message -Id 'PathNotResolved' -Category InvalidArgument -Target $path -Type ([ArgumentException])))
                continue
            }
            if ($provider.Name -ne 'FileSystem') { continue }
            if ([IO.File]::Exists($resolved)) { $resolved = [IO.Path]::GetDirectoryName($resolved) }
            elseif (-not [IO.Directory]::Exists($resolved)) {
                $PSCmdlet.WriteError((New-RepositoryError -Message "Cannot find path '$path' because it does not exist." -Id 'PathNotFound' -Category ObjectNotFound -Target $path -Type ([Management.Automation.ItemNotFoundException])))
                continue
            }
            Get-RepositoryInfo -Directory $resolved -Status $Status -Cmdlet $PSCmdlet
        }
    }
}

Export-ModuleMember -Function Get-Repository
