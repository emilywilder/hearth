# Hearth.Directories
# :: Named directories (short names that are also PowerShell drives) and the short form of a path.
# :: The directory stack joins this module later (plan 1.6). Spec: docs/specs/DirectoryStack.md.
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

# A path as the platform writes it: / as \ on Windows, . and .. resolved, no trailing separator
# except on a root. Same rules as Get-PathKey in Hearth.Paths.psm1, without the case folding.
function Get-NormalPath([string]$Path) {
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

function New-DirectoryError([string]$Message, [string]$Id, [Management.Automation.ErrorCategory]$Category, $Target,
    [type]$Type = [ArgumentException]) {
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
        $Cmdlet.WriteError((New-DirectoryError $_.Exception.Message 'PathNotResolved' InvalidArgument $Path))
        return
    }
    if ($provider.Name -ne 'FileSystem') {
        $Cmdlet.WriteError((New-DirectoryError "'$Path' is not a file system path" 'PathNotResolved' InvalidArgument $Path))
        return
    }
    Get-NormalPath $resolved
}

# Removes the drive. A current location on it would be left on a drive that is gone (or, when
# the name is repointed, on another directory), so it moves to the same directory's full path.
function Remove-NamedDrive([string]$Name) {
    $location = Get-Location
    if ($location.Drive -and $location.Drive.Name -eq $Name) { Set-Location -LiteralPath $location.ProviderPath }
    Remove-PSDrive -Name $Name -Scope Global -Force -ErrorAction Ignore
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
                $PSCmdlet.WriteError((New-DirectoryError "No named directory '$pattern'" 'NamedDirectoryNotFound' ObjectNotFound $pattern ([Management.Automation.ItemNotFoundException])))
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
            $PSCmdlet.WriteError((New-DirectoryError "'$Name' can't be a name: use letters, digits, _ and -, not starting with a digit or -" 'NamedDirectoryBadName' InvalidArgument $Name))
            return
        }
        $full = Resolve-DirectoryArgument $Path $PSCmdlet
        if ($null -eq $full) { return }
        if (-not [IO.Directory]::Exists($full)) {
            $PSCmdlet.WriteError((New-DirectoryError "'$Path' is not a directory" 'NamedDirectoryNotDirectory' InvalidArgument $Path))
            return
        }
        $ours = $script:NamedDirectories.ContainsKey($Name)
        $drive = Get-PSDrive -Name $Name -Scope Global -ErrorAction Ignore
        if ($drive -and -not $ours) {
            $PSCmdlet.WriteError((New-DirectoryError "'$Name' is already a drive" 'NamedDirectoryDriveExists' ResourceExists $Name ([InvalidOperationException])))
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
                $PSCmdlet.WriteError((New-DirectoryError "No named directory '$item'" 'NamedDirectoryNotFound' ObjectNotFound $item ([Management.Automation.ItemNotFoundException])))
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

# Remove-Module: the drives this module made go with it
$ExecutionContext.SessionState.Module.OnRemove = {
    foreach ($name in @($script:NamedDirectories.Keys)) { Remove-NamedDrive $name }
}

Export-ModuleMember -Function Get-NamedDirectory, Set-NamedDirectory, Remove-NamedDirectory, ConvertTo-ShortPath
