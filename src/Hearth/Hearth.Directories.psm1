# Hearth.Directories
# :: The directory stack, named directories (short names that are also PowerShell drives) and the
# :: short form of a path. Spec: docs/specs/DirectoryStack.md.
#
# Directory stack
# :: A Prompting hook (Hooks) records the file system directory each prompt is in: most recent
# :: first, each directory once, at most $script:StackSize. Reading puts the current location on
# :: top and drops directories that no longer exist, so entry 0 is always where you are.
#
# Named directories
# :: Each name is a global FileSystem drive with the directory as its root, so `cd src:\x`, tab
# :: completion and Resolve-Path work. The module remembers which drives it made: only those can
# :: be changed or removed, and Remove-Module removes them. Drive names ignore case.
#
# Short form
# :: ~ for $HOME and name: for a named directory, whichever gives the shortest result, and only if
# :: that is shorter than the path. A named directory itself is name:\ (with the separator):
# :: `cd name:` would go to the drive's current directory, which can be anywhere under it.
#
# Pitfalls
# :: Refusals are written with WriteError, never throw: throw in an advanced function ends the
# ::   caller's script, not only the command.
# :: Sibling nested modules can't see each other's private functions, so Get-DirectoryKey repeats
# ::   the rules of Get-PathKey in Hearth.Paths.psm1.

# Name -> full path of the directory
$script:NamedDirectories = [Collections.Generic.SortedDictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)

# The recorded directories (normal paths), most recent first
$script:Stack = [Collections.Generic.List[string]]::new()
$script:StackSize = 20
$script:StackHookName = 'DirectoryStack'
$script:StackHook = { Add-StackEntry (Get-CurrentDirectory) }

# A path as the platform writes it: / as \ on Windows, . and .. resolved, no trailing separator
# except on a root. Same rules as Get-PathKey in Hearth.Paths.psm1, without the case folding.
function Get-NormalPath {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingEmptyCatchBlock', '',
        Justification = 'A path GetFullPath rejects is used as given')]
    param([string]$Path)
    $path = $IsWindows ? $Path.Replace('/', '\') : $Path
    try { $path = [IO.Path]::GetFullPath($path) } catch { }
    $root = [IO.Path]::GetPathRoot($path)
    $trimmed = $path.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    if ($trimmed.Length -lt $root.Length) { $trimmed = $root }
    $trimmed
}

# The comparison key of a normal path: case ignored on Windows, kept elsewhere
function Get-DirectoryKey([string]$NormalPath) {
    $IsWindows ? $NormalPath.ToLowerInvariant() : $NormalPath
}

# The part of $Path after $Directory ('' when they are the same, starting with the separator
# otherwise), or $null when $Path isn't under $Directory. Both are normal paths.
function Get-PathRest([string]$Path, [string]$Directory) {
    $pathKey = Get-DirectoryKey $Path
    $dirKey = Get-DirectoryKey $Directory
    if ($pathKey -ceq $dirKey) { return '' }
    $sep = [IO.Path]::DirectorySeparatorChar
    $prefix = $dirKey.EndsWith($sep) ? $dirKey : "$dirKey$sep"
    if (-not $pathKey.StartsWith($prefix, [StringComparison]::Ordinal)) { return $null }
    $sep + $Path.Substring($prefix.Length)
}

function New-DirectoryError {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param([string]$Message, [string]$Id, [Management.Automation.ErrorCategory]$Category, $Target,
        [type]$Type = [ArgumentException])
    [Management.Automation.ErrorRecord]::new($Type::new($Message), $Id, $Category, $Target)
}

# A path argument as a full file system path, the way a cmdlet resolves it (~, relative, drives),
# or $null after writing an error
function Resolve-DirectoryArgument([string]$Path, [Management.Automation.PSCmdlet]$Cmdlet) {
    $provider = $null
    $drive = $null
    try {
        $resolved = $Cmdlet.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
    } catch {
        $Cmdlet.WriteError((New-DirectoryError -Message $_.Exception.Message -Id 'PathNotResolved' -Category InvalidArgument -Target $Path))
        return
    }
    if ($provider.Name -ne 'FileSystem') {
        $Cmdlet.WriteError((New-DirectoryError -Message "'$Path' is not a file system path" -Id 'PathNotResolved' -Category InvalidArgument -Target $Path))
        return
    }
    Get-NormalPath $resolved
}

# Removes the drive. A current location on it would be left on a drive that is gone (or, when
# the name is repointed, on another directory), so it moves to the same directory's full path.
function Remove-NamedDrive {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param([string]$Name)
    $location = Get-Location
    if ($location.Drive -and $location.Drive.Name -eq $Name) { Set-Location -LiteralPath $location.ProviderPath }
    Remove-PSDrive -Name $Name -Scope Global -Force -ErrorAction Ignore
}

# The current location as a normal path, or $null outside the file system. The provider path, so
# src:\hearth and the full path are the same directory.
function Get-CurrentDirectory {
    $location = $ExecutionContext.SessionState.Path.CurrentLocation
    if ($location.Provider.Name -eq 'FileSystem') { Get-NormalPath $location.ProviderPath }
}

function Get-StackIndex([string]$Path) {
    $key = Get-DirectoryKey $Path
    for ($i = 0; $i -lt $script:Stack.Count; $i++) {
        if ((Get-DirectoryKey $script:Stack[$i]) -ceq $key) { return $i }
    }
    -1
}

function Limit-Stack {
    if ($script:Stack.Count -gt $script:StackSize) {
        $script:Stack.RemoveRange($script:StackSize, $script:Stack.Count - $script:StackSize)
    }
}

# Puts a directory on top, moving it there when it is already in the stack
function Add-StackEntry([string]$Path) {
    if (-not $Path) { return }
    $index = Get-StackIndex $Path
    if ($index -eq 0) { return }
    if ($index -gt 0) { $script:Stack.RemoveAt($index) }
    $script:Stack.Insert(0, $Path)
    Limit-Stack
}

# The entries as Get-DirectoryStack lists them: the current location on top, then the recorded
# directories that still exist (missing ones are dropped for good)
function Get-StackEntry {
    $script:Stack.RemoveAll({ param($p) -not [IO.Directory]::Exists($p) }) > $null
    $current = Get-CurrentDirectory
    $paths = [Collections.Generic.List[string]]::new($script:Stack)
    if ($current) {
        $key = Get-DirectoryKey $current
        $paths.RemoveAll({ param($p) (Get-DirectoryKey $p) -ceq $key }) > $null
        $paths.Insert(0, $current)
    }
    $count = [Math]::Min($paths.Count, $script:StackSize)
    for ($i = 0; $i -lt $count; $i++) {
        [pscustomobject]@{
            PSTypeName = 'Hearth.DirectoryStackEntry'
            Index      = $i
            Path       = $paths[$i]
            ShortPath  = ConvertTo-ShortPath -Path $paths[$i]
        }
    }
}

# Whether the prompt function looks like it runs the Prompting event: it ran already, or it is
# Hearth's, or its text calls Invoke-ShellEvent. At startup it hasn't run yet.
function Test-PromptRecording {
    $me = $ExecutionContext.SessionState.Module
    $root = (Get-Module).Where({ $_.NestedModules -contains $me }, 'First')
    $hooks = $root ? $root[0].NestedModules.Where({ $_.Name -eq 'Hearth.Hooks' }, 'First') : $null
    if ($hooks -and (& $hooks[0] { $script:PromptingCalled })) { return $true }
    $prompt = $ExecutionContext.InvokeCommand.GetCommand('prompt', 'Function')
    if (-not $prompt) { return $false }
    $prompt.ScriptBlock.Module.Name -like 'Hearth*' -or $prompt.Definition -match '\bInvoke-ShellEvent\b'
}

<#
.SYNOPSIS
    Lists named directories.
.DESCRIPTION
    Returns one Hearth.NamedDirectory (Name, Path) per named directory, sorted by name. Each is
    also a PowerShell drive of that name.
.PARAMETER Name
    Only these names. Wildcards are allowed; a name without wildcards that doesn't exist is an
    error.
.EXAMPLE
    Get-NamedDirectory
.EXAMPLE
    & code (Get-NamedDirectory src).Path
#>
function Get-NamedDirectory {
    [CmdletBinding()]
    [OutputType('Hearth.NamedDirectory')]
    param(
        [Parameter(Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)][SupportsWildcards()][string[]]$Name = '*'
    )
    process {
        foreach ($pattern in $Name) {
            $wild = [WildcardPattern]::ContainsWildcardCharacters($pattern)
            $found = $false
            # a copy: a piped Remove-NamedDirectory changes the collection while this one runs
            foreach ($entry in @($script:NamedDirectories.GetEnumerator())) {
                if ($entry.Key -notlike $pattern) { continue }
                $found = $true
                [pscustomobject]@{ PSTypeName = 'Hearth.NamedDirectory'; Name = $entry.Key; Path = $entry.Value }
            }
            if (-not $found -and -not $wild) {
                $PSCmdlet.WriteError((New-DirectoryError -Message "No named directory '$pattern'" -Id 'NamedDirectoryNotFound' -Category ObjectNotFound -Target $pattern -Type ([Management.Automation.ItemNotFoundException])))
            }
        }
    }
}

<#
.SYNOPSIS
    Gives a directory a short name, which is also a PowerShell drive.
.DESCRIPTION
    The command for a startup file: running it again changes nothing, and giving a name another
    directory moves it. Afterwards `cd name:\sub` works, and ConvertTo-ShortPath (and so the
    prompt) shows paths under the directory as name:\sub. The directory must exist. A name that
    is already a drive not made by this command (C, Env, HKCU) is refused. Native programs don't
    know drives: give them (Get-NamedDirectory name).Path.
.PARAMETER Name
    Letters, digits, _ and -, not starting with a digit or -.
.PARAMETER Path
    The directory. Resolved like a cmdlet's path (~, relative paths, drives).
.EXAMPLE
    Set-NamedDirectory src ~/src
    Set-Location src:\hearth
#>
function Set-NamedDirectory {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string]$Name,
        [Parameter(Mandatory, Position = 1, ValueFromPipelineByPropertyName)][string]$Path
    )
    process {
        if ($Name -notmatch '^[A-Za-z_][A-Za-z0-9_-]*$') {
            $PSCmdlet.WriteError((New-DirectoryError -Message "'$Name' can't be a name: use letters, digits, _ and -, not starting with a digit or -" -Id 'NamedDirectoryBadName' -Category InvalidArgument -Target $Name))
            return
        }
        $full = Resolve-DirectoryArgument $Path $PSCmdlet
        if ($null -eq $full) { return }
        if (-not [IO.Directory]::Exists($full)) {
            $PSCmdlet.WriteError((New-DirectoryError -Message "'$Path' is not a directory" -Id 'NamedDirectoryNotDirectory' -Category InvalidArgument -Target $Path))
            return
        }
        $ours = $script:NamedDirectories.ContainsKey($Name)
        $drive = Get-PSDrive -Name $Name -Scope Global -ErrorAction Ignore
        if ($drive -and -not $ours) {
            $PSCmdlet.WriteError((New-DirectoryError -Message "'$Name' is already a drive" -Id 'NamedDirectoryDriveExists' -Category ResourceExists -Target $Name -Type ([InvalidOperationException])))
            return
        }
        if ($ours -and $drive -and (Get-DirectoryKey $script:NamedDirectories[$Name]) -ceq (Get-DirectoryKey $full)) { return }
        if (-not $PSCmdlet.ShouldProcess("$Name -> $full", 'Set named directory')) { return }
        if ($drive) { Remove-NamedDrive $Name }
        $null = New-PSDrive -Name $Name -PSProvider FileSystem -Root $full -Scope Global
        $script:NamedDirectories[$Name] = $full
    }
}

<#
.SYNOPSIS
    Removes named directories and their drives.
.DESCRIPTION
    An unknown name is an error that doesn't stop the others.
.PARAMETER Name
    The names.
.EXAMPLE
    Remove-NamedDirectory src
.EXAMPLE
    Get-NamedDirectory | Remove-NamedDirectory
#>
function Remove-NamedDirectory {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Name
    )
    process {
        foreach ($item in $Name) {
            if (-not $script:NamedDirectories.ContainsKey($item)) {
                $PSCmdlet.WriteError((New-DirectoryError -Message "No named directory '$item'" -Id 'NamedDirectoryNotFound' -Category ObjectNotFound -Target $item -Type ([Management.Automation.ItemNotFoundException])))
                continue
            }
            if (-not $PSCmdlet.ShouldProcess($item, 'Remove named directory')) { continue }
            Remove-NamedDrive $item
            $null = $script:NamedDirectories.Remove($item)
        }
    }
}

<#
.SYNOPSIS
    Shortens paths with ~ for $HOME and name: for named directories.
.DESCRIPTION
    Of $HOME and the named directories a path is under, the one that gives the shortest result
    is used, and only if the result is shorter than the path: C:\Users\me\src\hearth becomes
    src:\hearth, /home/me/notes becomes ~/notes. The result is a path pwsh understands. Paths
    that aren't full file system paths (HKCU:\Software, relative paths) come back as given.
.PARAMETER Path
    The paths. Default: the current location.
.EXAMPLE
    ConvertTo-ShortPath
.EXAMPLE
    Get-ChildItem ~/src -Directory | ConvertTo-ShortPath
#>
function ConvertTo-ShortPath {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)][Alias('FullName')][string[]]$Path
    )
    process {
        if (-not $PSBoundParameters.ContainsKey('Path')) {
            $location = $PSCmdlet.SessionState.Path.CurrentLocation
            $Path = $location.Provider.Name -eq 'FileSystem' ? $location.ProviderPath : $location.Path
        }
        foreach ($item in $Path) {
            if (-not $item -or -not [IO.Path]::IsPathFullyQualified($item)) { $item; continue }
            $normal = Get-NormalPath $item
            $best = $normal
            $sep = [IO.Path]::DirectorySeparatorChar
            $candidates = @(
                if ($HOME) { , @('~', (Get-NormalPath $HOME)) }
                foreach ($entry in $script:NamedDirectories.GetEnumerator()) { , @("$($entry.Key):", $entry.Value) }
            )
            foreach ($candidate in $candidates) {
                $rest = Get-PathRest $normal $candidate[1]
                if ($null -eq $rest) { continue }
                $short = $candidate[0] -eq '~' ? "~$rest" : ($rest ? "$($candidate[0])$rest" : "$($candidate[0])$sep")
                if ($short.Length -lt $best.Length) { $best = $short }
            }
            $best
        }
    }
}

<#
.SYNOPSIS
    Starts recording the directory stack.
.DESCRIPTION
    Registers a Prompting hook named DirectoryStack (see Register-ShellHook) that records the
    directory each prompt is in, and records the current location. The command for a startup
    file: running it again only changes -Size. The prompt function must call
    Invoke-ShellEvent Prompting; the Hearth prompt (Enable-Prompt) does. When the current prompt
    function doesn't look like it does, this warns.
.PARAMETER Size
    The most entries kept; the oldest go first. Default 20.
.EXAMPLE
    Enable-DirectoryStack
#>
function Enable-DirectoryStack {
    [CmdletBinding()]
    param(
        [ValidateRange(1, [int]::MaxValue)][int]$Size = 20
    )
    $script:StackSize = $Size
    Limit-Stack
    Register-ShellHook Prompting -Name $script:StackHookName -Action $script:StackHook
    Add-StackEntry (Get-CurrentDirectory)
    if (-not (Test-PromptRecording)) {
        $PSCmdlet.WriteWarning('The directory stack records at each prompt: the prompt function must call Invoke-ShellEvent Prompting (Enable-Prompt sets up one that does).')
    }
}

<#
.SYNOPSIS
    Stops recording the directory stack.
.DESCRIPTION
    The entries stay, and Get-DirectoryStack and Switch-Location still work.
.EXAMPLE
    Disable-DirectoryStack
#>
function Disable-DirectoryStack {
    [CmdletBinding()]
    param()
    Unregister-ShellHook $script:StackHookName -Event Prompting -ErrorAction Ignore
}

<#
.SYNOPSIS
    Lists the directory stack, most recent first.
.DESCRIPTION
    Returns one Hearth.DirectoryStackEntry (Index, Path, ShortPath) per entry. Entry 0 is the
    current location, entry 1 where you were before it. Directories that no longer exist are
    dropped. Works while recording is off too.
.PARAMETER Index
    Only these entries. An index past the end is an error that doesn't stop the others.
.EXAMPLE
    Get-DirectoryStack
.EXAMPLE
    Get-DirectoryStack | Where-Object Path -like '*hearth*' | Select-Object -First 1 | Set-Location
#>
function Get-DirectoryStack {
    [CmdletBinding()]
    [OutputType('Hearth.DirectoryStackEntry')]
    param(
        [Parameter(Position = 0)][ValidateRange(0, [int]::MaxValue)][int[]]$Index
    )
    $entries = @(Get-StackEntry)
    if (-not $PSBoundParameters.ContainsKey('Index')) { return $entries }
    foreach ($i in $Index) {
        if ($i -lt $entries.Count) { $entries[$i]; continue }
        $PSCmdlet.WriteError((New-DirectoryError -Message "No directory stack entry $i (the stack has $($entries.Count))" -Id 'DirectoryStackIndexNotFound' -Category ObjectNotFound -Target $i -Type ([Management.Automation.ItemNotFoundException])))
    }
}

<#
.SYNOPSIS
    Goes to an entry of the directory stack.
.DESCRIPTION
    Goes there with Set-Location, so LocationChanged hooks run. At the next prompt the entry moves
    to the top and the directory you left becomes entry 1, so Switch-Location twice goes back and
    forth, like cd -. Switch-Location 0 stays where you are.
.PARAMETER Index
    The entry, as Get-DirectoryStack numbers it. Default 1, where you were before.
.EXAMPLE
    Switch-Location
.EXAMPLE
    Get-DirectoryStack 3 | Switch-Location
#>
function Switch-Location {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0, ValueFromPipelineByPropertyName)][ValidateRange(0, [int]::MaxValue)][int]$Index = 1
    )
    process {
        $entries = @(Get-StackEntry)
        if ($Index -ge $entries.Count) {
            $PSCmdlet.WriteError((New-DirectoryError -Message "No directory stack entry $Index (the stack has $($entries.Count))" -Id 'DirectoryStackIndexNotFound' -Category ObjectNotFound -Target $Index -Type ([Management.Automation.ItemNotFoundException])))
            return
        }
        if ($Index -eq 0) { return }
        Set-Location -LiteralPath $entries[$Index].Path
    }
}

<#
.SYNOPSIS
    Empties the directory stack, except for the current location.
.DESCRIPTION
    Afterwards the stack holds one entry, the current location, at index 0. If recording is on, it
    goes on as before. Named directories are not touched.
.EXAMPLE
    Clear-DirectoryStack
#>
function Clear-DirectoryStack {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param()
    if (-not $PSCmdlet.ShouldProcess('directory stack', 'Clear')) { return }
    $script:Stack.Clear()
    Add-StackEntry (Get-CurrentDirectory)
}

# Remove-Module: the hook and the drives this module made go with it. Hooks may be removed first.
$ExecutionContext.SessionState.Module.OnRemove = {
    if ($ExecutionContext.InvokeCommand.GetCommand('Unregister-ShellHook', 'Function')) {
        Unregister-ShellHook $script:StackHookName -Event Prompting -ErrorAction Ignore
    }
    foreach ($name in @($script:NamedDirectories.Keys)) { Remove-NamedDrive $name }
}

Export-ModuleMember -Function Enable-DirectoryStack, Disable-DirectoryStack, Get-DirectoryStack, Switch-Location,
    Clear-DirectoryStack, Get-NamedDirectory, Set-NamedDirectory, Remove-NamedDirectory, ConvertTo-ShortPath
