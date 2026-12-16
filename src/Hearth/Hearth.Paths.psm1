# Hearth.Paths
# :: PATH and other PATH-like variables as named groups of entries, in an order you set, with no
# :: duplicates. Spec: docs/specs/Paths.md.
#
# State, per variable
# :: Groups: an ordered list. Two are built in: Added (entries something else put in the
# ::   variable) and Default (the baseline, and Add-PathEntry without -Group).
# :: Known: the keys of what Paths last wrote, or of the baseline before its first write.
#
# Each command that changes a variable
# :: 1. reads the variable and works out a layout (Get-PathLayout): Added becomes the entries no
# ::    other group holds, in the variable's order; entries not Known are new; entries of the
# ::    other groups that are gone are "removed outside" and stay in their groups;
# :: 2. changes the layout, item by item under ShouldProcess;
# :: 3. if anything changed, saves it (Save-PathLayout): one warning per new entry still in
# ::    Added, one per removed entry still held, then writes the variable and updates Known.
# :: -WhatIf stops at 2, so it warns about nothing and changes nothing.

$script:BuiltIn = 'Added', 'Default'

# Variable name -> state. Windows environment names ignore case.
$script:States = [Collections.Generic.Dictionary[string, psobject]]::new(
    $IsWindows ? [StringComparer]::OrdinalIgnoreCase : [StringComparer]::Ordinal)

# The comparison key of an entry: the platform's idea of "the same directory"
function Get-PathKey {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingEmptyCatchBlock', '',
        Justification = 'A path GetFullPath rejects is used as given')]
    param([string]$Entry)
    $path = $IsWindows ? $Entry.Replace('/', '\') : $Entry
    if ([IO.Path]::IsPathFullyQualified($path)) {
        try { $path = [IO.Path]::GetFullPath($path) } catch { }
    }
    $root = [IO.Path]::GetPathRoot($path)
    $trimmed = $path.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    if ($trimmed.Length -lt $root.Length) { $trimmed = $root }
    $IsWindows ? $trimmed.ToLowerInvariant() : $trimmed
}

# The entries of a value, empty ones left out
function Split-PathValue([string]$Value) {
    if (-not $Value) { return }
    $Value.Split([IO.Path]::PathSeparator) | Where-Object { $_ }
}

# The comma keeps the pipeline from unrolling the (empty) set into nothing
function New-KeySet {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param()
    , [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
}

function New-PathGroupState {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param([string]$Name, $Entries)
    $list = [Collections.Generic.List[string]]::new()
    foreach ($entry in $Entries) { $list.Add($entry) }
    [pscustomobject]@{ Name = $Name; Entries = $list }
}

# The state of a variable; the first call takes the baseline
function Get-PathState([string]$Variable) {
    $state = $null
    if ($script:States.TryGetValue($Variable, [ref]$state)) { return $state }
    $known = New-KeySet
    $baseline = foreach ($entry in Split-PathValue ([Environment]::GetEnvironmentVariable($Variable))) {
        if ($known.Add((Get-PathKey $entry))) { $entry }
    }
    $groups = [Collections.Generic.List[psobject]]::new()
    $groups.Add((New-PathGroupState Added @()))
    $groups.Add((New-PathGroupState Default $baseline))
    $state = [pscustomobject]@{ Name = $Variable; Groups = $groups; Known = $known }
    $script:States[$Variable] = $state
    $state
}

# The layout as the variable stands now: a copy of the groups with Added worked out, the new
# entries and the entries removed outside Paths. Changes nothing.
function Get-PathLayout($State) {
    $current = @(Split-PathValue ([Environment]::GetEnvironmentVariable($State.Name)))
    $currentKeys = New-KeySet
    foreach ($entry in $current) { $null = $currentKeys.Add((Get-PathKey $entry)) }

    $held = New-KeySet
    $removed = [Collections.Generic.List[string]]::new()
    foreach ($group in $State.Groups) {
        if ($group.Name -eq 'Added') { continue }
        foreach ($entry in $group.Entries) {
            $key = Get-PathKey $entry
            $null = $held.Add($key)
            if (-not $currentKeys.Contains($key)) { $removed.Add($entry) }
        }
    }

    $added = [Collections.Generic.List[string]]::new()
    $new = [Collections.Generic.List[string]]::new()
    $addedKeys = New-KeySet
    foreach ($entry in $current) {
        $key = Get-PathKey $entry
        if ($held.Contains($key) -or -not $addedKeys.Add($key)) { continue }
        $added.Add($entry)
        if (-not $State.Known.Contains($key)) { $new.Add($entry) }
    }

    $groups = [Collections.Generic.List[psobject]]::new()
    foreach ($group in $State.Groups) {
        $groups.Add((New-PathGroupState $group.Name ($group.Name -eq 'Added' ? $added : $group.Entries)))
    }
    [pscustomobject]@{ State = $State; Groups = $groups; Current = $current; New = $new; Removed = $removed }
}

function Find-PathGroup($Layout, [string]$Name) {
    for ($i = 0; $i -lt $Layout.Groups.Count; $i++) {
        if ($Layout.Groups[$i].Name -eq $Name) { return $i }
    }
    -1
}

# The group that holds an entry, by key, or $null
function Find-PathEntryGroup($Layout, [string]$Key) {
    foreach ($group in $Layout.Groups) {
        foreach ($entry in $group.Entries) { if ((Get-PathKey $entry) -ceq $Key) { return $group } }
    }
}

# Takes an entry out of every group; returns whether it was in one
function Remove-PathKey {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param($Layout, [string]$Key)
    $found = $false
    foreach ($group in $Layout.Groups) {
        for ($i = $group.Entries.Count - 1; $i -ge 0; $i--) {
            if ((Get-PathKey $group.Entries[$i]) -ceq $Key) { $group.Entries.RemoveAt($i); $found = $true }
        }
    }
    $found
}

# Where a group goes: before or after another, or before Default
function Get-PathGroupIndex($Layout, [string]$Before, [string]$After) {
    $anchor = $After ? $After : ($Before ? $Before : 'Default')
    $index = Find-PathGroup $Layout $anchor
    if ($index -lt 0) { throw [Management.Automation.ItemNotFoundException]::new("$($Layout.State.Name): no group named '$anchor'") }
    $After ? $index + 1 : $index
}

# The group named $Name, made in the default place if it doesn't exist
function Get-OrAddPathGroup($Layout, [string]$Name) {
    $index = Find-PathGroup $Layout $Name
    if ($index -ge 0) { return $Layout.Groups[$index] }
    $group = New-PathGroupState $Name @()
    $Layout.Groups.Insert((Get-PathGroupIndex -Layout $Layout -Before '' -After ''), $group)
    $group
}

# Warns about what changed outside Paths, then writes the variable
function Save-PathLayout($Layout, [Management.Automation.PSCmdlet]$Cmdlet) {
    $state = $Layout.State
    $name = $state.Name
    $hint = $name -eq 'PATH' ? '' : " -Variable $name"
    $addedGroup = $Layout.Groups[(Find-PathGroup $Layout 'Added')]
    foreach ($entry in $Layout.New) {
        if ($addedGroup.Entries -contains $entry) {
            $Cmdlet.WriteWarning("${name}: '$entry' was added outside Paths; give it a group: Move-PathEntry '$entry' -Group <name>$hint")
        }
    }
    foreach ($entry in $Layout.Removed) {
        $holder = Find-PathEntryGroup $Layout (Get-PathKey $entry)
        if ($holder -and $holder.Name -ne 'Added') {
            $Cmdlet.WriteWarning("${name}: '$entry' was removed outside Paths and is put back; to drop it: Remove-PathEntry '$entry'$hint")
        }
    }

    $known = New-KeySet
    $entries = foreach ($group in $Layout.Groups) {
        foreach ($entry in $group.Entries) { if ($known.Add((Get-PathKey $entry))) { $entry } }
    }
    $value = @($entries) -join [IO.Path]::PathSeparator
    if ($value -cne [Environment]::GetEnvironmentVariable($name)) {
        [Environment]::SetEnvironmentVariable($name, $value)
    }
    $state.Groups = $Layout.Groups
    $state.Known = $known
}

# Resolves a path argument to a full file system path; writes an error and returns $null if it
# can't be
function Resolve-PathArgument([string]$Path, [Management.Automation.PSCmdlet]$Cmdlet) {
    # No throw inside the try: a caught throw still lands in the caller's -ErrorVariable
    $provider = $null
    $drive = $null
    $message = $null
    try {
        $resolved = $Cmdlet.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
        if ($provider.Name -ne 'FileSystem') { $message = "'$Path' is not a file system path" }
    } catch {
        $message = $_.Exception.Message
    }
    if ($message) {
        $Cmdlet.WriteError([Management.Automation.ErrorRecord]::new(
                [ArgumentException]::new($message), 'PathNotResolved', 'InvalidArgument', $Path))
        return
    }
    $resolved
}

function Get-PathEntryStatus([string]$Entry) {
    if ([IO.Directory]::Exists($Entry)) { 'Present' } elseif ([IO.File]::Exists($Entry)) { 'NotDirectory' } else { 'Missing' }
}

# Hearth.PathEntry objects for the variable as it stands
function Get-PathEntryObject($Layout) {
    $groupOf = @{}
    foreach ($group in $Layout.Groups) {
        foreach ($entry in $group.Entries) { $groupOf[(Get-PathKey $entry)] = $group.Name }
    }
    $seen = New-KeySet
    $index = 0
    foreach ($entry in $Layout.Current) {
        $key = Get-PathKey $entry
        [pscustomobject]@{
            PSTypeName = 'Hearth.PathEntry'
            Variable   = $Layout.State.Name
            Group      = $groupOf[$key]
            Index      = $index++
            Path       = $entry
            Status     = $seen.Add($key) ? (Get-PathEntryStatus $entry) : 'Duplicate'
        }
    }
}

# The entries of the saved variable whose keys are in $Keys, for -PassThru
function Write-PathEntryResult([string]$Variable, $Keys) {
    Get-PathEntryObject (Get-PathLayout (Get-PathState $Variable)) |
        Where-Object { $Keys.Contains((Get-PathKey $_.Path)) }
}

# Stops the command (not the caller's script, as throw would)
function Stop-PathCommand {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param([Management.Automation.PSCmdlet]$Cmdlet, [Exception]$Exception, [string]$Id,
        [Management.Automation.ErrorCategory]$Category, $Target)
    $Cmdlet.ThrowTerminatingError([Management.Automation.ErrorRecord]::new($Exception, $Id, $Category, $Target))
}

function Assert-UserGroupName([Management.Automation.PSCmdlet]$Cmdlet, [string]$Name, [string]$Verb) {
    if ($Name -eq 'Added') {
        Stop-PathCommand -Cmdlet $Cmdlet -Exception ([ArgumentException]::new("$Verb ${Name}: Added holds what other tools put in the variable; use Move-PathEntry -Group Added")) -Id 'BuiltInPathGroup' -Category InvalidArgument -Target $Name
    }
}

# Checks the -Before/-After group of $Name
function Assert-PathGroupAnchor([Management.Automation.PSCmdlet]$Cmdlet, $Layout, [string]$Name, [string]$Anchor) {
    if (-not $Anchor) { return }
    if ($Anchor -eq $Name) {
        Stop-PathCommand -Cmdlet $Cmdlet -Exception ([ArgumentException]::new("${Name}: a group can't be placed next to itself")) -Id 'PathGroupSelf' -Category InvalidArgument -Target $Name
    }
    if ((Find-PathGroup $Layout $Anchor) -lt 0) {
        Stop-PathCommand -Cmdlet $Cmdlet -Exception ([Management.Automation.ItemNotFoundException]::new("$($Layout.State.Name): no group named '$Anchor'")) -Id 'PathGroupNotFound' -Category ObjectNotFound -Target $Anchor
    }
}

<#
.SYNOPSIS
    Lists the entries of PATH, or another PATH-like variable, with their group and status.
.DESCRIPTION
    Returns one Hearth.PathEntry per entry of the variable as it stands, in order: Variable,
    Group, Index (from 0), Path and Status (Present, Missing, NotDirectory, or Duplicate for a
    later copy of an earlier entry). Entries that something other than Paths put in the variable
    are in the group Added; what the variable held when Paths first saw it is in Default.
    Changes nothing.
.PARAMETER Group
    Only entries of these groups. Wildcards are allowed.
.PARAMETER Variable
    The environment variable. Default PATH.
.EXAMPLE
    Get-PathEntry
.EXAMPLE
    Get-PathEntry | Where-Object Status -eq Missing
.EXAMPLE
    Get-PathEntry -Variable PSModulePath
#>
function Get-PathEntry {
    [CmdletBinding()]
    [OutputType('Hearth.PathEntry')]
    param(
        [Parameter(Position = 0)][SupportsWildcards()][string[]]$Group = '*',
        [ValidatePattern('^[^=]+$')][string]$Variable = 'PATH'
    )
    Get-PathEntryObject (Get-PathLayout (Get-PathState $Variable)) |
        Where-Object { $name = $_.Group; $Group.Where({ $name -like $_ }, 'First').Count }
}

<#
.SYNOPSIS
    Adds directories to PATH, or another PATH-like variable, in a group.
.DESCRIPTION
    Puts the entries at the end of the group, or at its start with -First, in the order given.
    A group that doesn't exist is made, before Default. Without -Group the entries go to Default,
    which comes after your groups: at its end they come after the inherited system directories,
    with -First before them. An entry already in the variable moves to the new place. Paths are
    resolved (~, relative paths, PowerShell drives); a directory that doesn't exist is added with
    a warning.
.PARAMETER Path
    The directories.
.PARAMETER Group
    The group. Default: Default.
.PARAMETER First
    Put the entries at the start of the group instead of the end.
.PARAMETER Variable
    The environment variable. Default PATH.
.PARAMETER PassThru
    Return the added entries.
.EXAMPLE
    Add-PathEntry ./target/release -Group Dev
.EXAMPLE
    Add-PathEntry ~/src/hearth/src -Group Dev -Variable PSModulePath
#>
function Add-PathEntry {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('Hearth.PathEntry')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Path,
        [ValidateNotNullOrEmpty()][string]$Group = 'Default',
        [switch]$First,
        [ValidatePattern('^[^=]+$')][string]$Variable = 'PATH',
        [switch]$PassThru
    )
    process {
        Assert-UserGroupName -Cmdlet $PSCmdlet -Name $Group -Verb 'Add-PathEntry -Group'
        $layout = Get-PathLayout (Get-PathState $Variable)
        $target = $null
        $at = 0
        $changed = New-KeySet
        foreach ($item in $Path) {
            $entry = Resolve-PathArgument $item $PSCmdlet
            if (-not $entry) { continue }
            if (-not $PSCmdlet.ShouldProcess($Variable, "Add '$entry' to group $Group")) { continue }
            if (-not $target) { $target = Get-OrAddPathGroup $layout $Group }
            $key = Get-PathKey $entry
            $null = Remove-PathKey $layout $key
            if ($First) { $target.Entries.Insert($at++, $entry) } else { $target.Entries.Add($entry) }
            $null = $changed.Add($key)
            if (-not [IO.Directory]::Exists($entry)) { $PSCmdlet.WriteWarning("${Variable}: '$entry' doesn't exist; added anyway") }
        }
        if ($changed.Count) {
            Save-PathLayout $layout $PSCmdlet
            if ($PassThru) { Write-PathEntryResult $Variable $changed }
        }
    }
}

<#
.SYNOPSIS
    Removes entries from PATH, or another PATH-like variable.
.DESCRIPTION
    Takes the entries out of whatever group holds them; they stay out. An entry that isn't
    there is an error that doesn't stop the others. -Duplicate removes only the later copies of
    repeated entries, which a variable holds only before Paths first writes it.
.PARAMETER Path
    The entries. Paths are resolved as in Add-PathEntry.
.PARAMETER Duplicate
    Remove the later copies of repeated entries.
.PARAMETER Variable
    The environment variable. Default PATH.
.EXAMPLE
    Get-PathEntry | Where-Object Status -eq Missing | Remove-PathEntry
.EXAMPLE
    Remove-PathEntry -Duplicate -Variable __MISE_ORIG_PATH
#>
function Remove-PathEntry {
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Path')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName, ParameterSetName = 'Path')][string[]]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Duplicate')][switch]$Duplicate,
        [Parameter(ValueFromPipelineByPropertyName)][ValidatePattern('^[^=]+$')][string]$Variable = 'PATH'
    )
    process {
        $layout = Get-PathLayout (Get-PathState $Variable)
        $changed = $false
        if ($Duplicate) {
            $copies = @(Get-PathEntryObject $layout | Where-Object Status -eq Duplicate)
            if ($copies -and $PSCmdlet.ShouldProcess($Variable, "Remove $($copies.Count) repeated entries: $($copies.Path -join ', ')")) {
                $changed = $true
            }
        }
        foreach ($item in $Path) {
            $entry = Resolve-PathArgument $item $PSCmdlet
            if (-not $entry) { continue }
            $key = Get-PathKey $entry
            if (-not (Find-PathEntryGroup $layout $key)) {
                $PSCmdlet.WriteError([Management.Automation.ErrorRecord]::new(
                        [Management.Automation.ItemNotFoundException]::new("${Variable}: no entry '$entry'"),
                        'PathEntryNotFound', 'ObjectNotFound', $entry))
                continue
            }
            if ($PSCmdlet.ShouldProcess($Variable, "Remove '$entry'")) {
                $null = Remove-PathKey $layout $key
                $changed = $true
            }
        }
        if ($changed) { Save-PathLayout $layout $PSCmdlet }
    }
}

<#
.SYNOPSIS
    Moves entries of PATH, or another PATH-like variable, to another group.
.DESCRIPTION
    Puts the entries at the end of the group, or at its start with -First. A group that doesn't
    exist is made, before Default. Moving an entry to Default accepts one that another tool
    added as one of the shell's own; moving one to Added gives it back to that tool.
.PARAMETER Path
    The entries. Paths are resolved as in Add-PathEntry.
.PARAMETER Group
    The group to move them to.
.PARAMETER First
    Put the entries at the start of the group instead of the end.
.PARAMETER Variable
    The environment variable. Default PATH.
.PARAMETER PassThru
    Return the moved entries.
.EXAMPLE
    Move-PathEntry ~/miniconda3/bin -Group Conda
#>
function Move-PathEntry {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('Hearth.PathEntry')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)][string[]]$Path,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Group,
        [switch]$First,
        [Parameter(ValueFromPipelineByPropertyName)][ValidatePattern('^[^=]+$')][string]$Variable = 'PATH',
        [switch]$PassThru
    )
    process {
        $layout = Get-PathLayout (Get-PathState $Variable)
        $target = $null
        $at = 0
        $changed = New-KeySet
        foreach ($item in $Path) {
            $entry = Resolve-PathArgument $item $PSCmdlet
            if (-not $entry) { continue }
            $key = Get-PathKey $entry
            $holder = Find-PathEntryGroup $layout $key
            if (-not $holder) {
                $PSCmdlet.WriteError([Management.Automation.ErrorRecord]::new(
                        [Management.Automation.ItemNotFoundException]::new("${Variable}: no entry '$entry'"),
                        'PathEntryNotFound', 'ObjectNotFound', $entry))
                continue
            }
            if (-not $PSCmdlet.ShouldProcess($Variable, "Move '$entry' to group $Group")) { continue }
            if (-not $target) { $target = Get-OrAddPathGroup $layout $Group }
            # keep the entry as written in the variable
            $written = $holder.Entries | Where-Object { (Get-PathKey $_) -ceq $key } | Select-Object -First 1
            $null = Remove-PathKey $layout $key
            if ($First) { $target.Entries.Insert($at++, $written) } else { $target.Entries.Add($written) }
            $null = $changed.Add($key)
        }
        if ($changed.Count) {
            Save-PathLayout $layout $PSCmdlet
            if ($PassThru) { Write-PathEntryResult $Variable $changed }
        }
    }
}

<#
.SYNOPSIS
    Lists the groups of PATH, or another PATH-like variable, in order.
.DESCRIPTION
    Returns one Hearth.PathGroup per group: Variable, Name, Index, Count and Path (the entries).
    Added and Default are always there. Changes nothing.
.PARAMETER Name
    Only these groups. Wildcards are allowed.
.PARAMETER Variable
    The environment variable. Default PATH.
.EXAMPLE
    Get-PathGroup
#>
function Get-PathGroup {
    [CmdletBinding()]
    [OutputType('Hearth.PathGroup')]
    param(
        [Parameter(Position = 0)][SupportsWildcards()][string[]]$Name = '*',
        [ValidatePattern('^[^=]+$')][string]$Variable = 'PATH'
    )
    $layout = Get-PathLayout (Get-PathState $Variable)
    for ($i = 0; $i -lt $layout.Groups.Count; $i++) {
        $group = $layout.Groups[$i]
        if (-not $Name.Where({ $group.Name -like $_ }, 'First').Count) { continue }
        [pscustomobject]@{
            PSTypeName = 'Hearth.PathGroup'
            Variable   = $Variable
            Name       = $group.Name
            Index      = $i
            Count      = $group.Entries.Count
            Path       = [string[]]$group.Entries.ToArray()
        }
    }
}

<#
.SYNOPSIS
    Makes a group of PATH, or another PATH-like variable, or replaces its entries.
.DESCRIPTION
    The command for a startup file: the group holds exactly -Path afterwards, and running it
    again changes nothing. Entries other groups held move to this one. Without -Path the entries
    stay as they are. A new group goes before Default unless -Before or -After places it; an
    existing group keeps its place unless they are given. Missing directories are kept without a
    warning. Set-PathGroup Default replaces the inherited entries too.
.PARAMETER Name
    The group.
.PARAMETER Path
    The entries, first to last. Paths are resolved as in Add-PathEntry.
.PARAMETER Before
    Place the group before this one.
.PARAMETER After
    Place the group after this one.
.PARAMETER Variable
    The environment variable. Default PATH.
.PARAMETER PassThru
    Return the group's entries.
.EXAMPLE
    Set-PathGroup User '~/bin', '~/.local/bin'
.EXAMPLE
    Set-PathGroup Dev ./target/release -Before User
#>
function Set-PathGroup {
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Default')]
    [OutputType('Hearth.PathEntry')]
    param(
        [Parameter(Mandatory, Position = 0)][ValidateNotNullOrEmpty()][string]$Name,
        [Parameter(Position = 1)][AllowEmptyCollection()][string[]]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Before')][string]$Before,
        [Parameter(Mandatory, ParameterSetName = 'After')][string]$After,
        [ValidatePattern('^[^=]+$')][string]$Variable = 'PATH',
        [switch]$PassThru
    )
    Assert-UserGroupName -Cmdlet $PSCmdlet -Name $Name -Verb 'Set-PathGroup'
    $layout = Get-PathLayout (Get-PathState $Variable)
    Assert-PathGroupAnchor -Cmdlet $PSCmdlet -Layout $layout -Name $Name -Anchor ($Before ? $Before : $After)
    $index = Find-PathGroup $layout $Name
    $group = $index -ge 0 ? $layout.Groups[$index] : (New-PathGroupState $Name @())

    $entries = $null
    if ($PSBoundParameters.ContainsKey('Path')) {
        $entries = [Collections.Generic.List[string]]::new()
        $keys = New-KeySet
        foreach ($item in $Path) {
            $entry = Resolve-PathArgument $item $PSCmdlet
            if ($entry -and $keys.Add((Get-PathKey $entry))) { $entries.Add($entry) }
        }
    }

    $place = $Before -or $After
    $action = $index -lt 0 ? 'Make group' : 'Set group'
    if (-not $PSCmdlet.ShouldProcess($Variable, "$action $Name" + ($entries ? ": $($entries -join ', ')" : ''))) { return }

    if ($index -ge 0 -and $place) { $layout.Groups.RemoveAt($index) }
    if ($index -lt 0 -or $place) { $layout.Groups.Insert((Get-PathGroupIndex -Layout $layout -Before $Before -After $After), $group) }
    if ($null -ne $entries) {
        $group.Entries.Clear()
        foreach ($entry in $entries) {
            $null = Remove-PathKey $layout (Get-PathKey $entry)
            $group.Entries.Add($entry)
        }
    }
    Save-PathLayout $layout $PSCmdlet
    if ($PassThru) {
        $keys = New-KeySet
        foreach ($entry in $group.Entries) { $null = $keys.Add((Get-PathKey $entry)) }
        Write-PathEntryResult $Variable $keys
    }
}

<#
.SYNOPSIS
    Moves a group of PATH, or another PATH-like variable, before or after another.
.DESCRIPTION
    Changes the group's place, and so where its entries come in the variable. Added and Default
    can be moved too.
.PARAMETER Name
    The group.
.PARAMETER Before
    Place it before this group.
.PARAMETER After
    Place it after this group.
.PARAMETER Variable
    The environment variable. Default PATH.
.PARAMETER PassThru
    Return the group's entries.
.EXAMPLE
    Move-PathGroup Added -After Default
#>
function Move-PathGroup {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType('Hearth.PathEntry')]
    param(
        [Parameter(Mandatory, Position = 0)][ValidateNotNullOrEmpty()][string]$Name,
        [Parameter(Mandatory, ParameterSetName = 'Before')][string]$Before,
        [Parameter(Mandatory, ParameterSetName = 'After')][string]$After,
        [ValidatePattern('^[^=]+$')][string]$Variable = 'PATH',
        [switch]$PassThru
    )
    $layout = Get-PathLayout (Get-PathState $Variable)
    $index = Find-PathGroup $layout $Name
    if ($index -lt 0) {
        Stop-PathCommand -Cmdlet $PSCmdlet -Exception ([Management.Automation.ItemNotFoundException]::new("${Variable}: no group named '$Name'")) -Id 'PathGroupNotFound' -Category ObjectNotFound -Target $Name
    }
    Assert-PathGroupAnchor -Cmdlet $PSCmdlet -Layout $layout -Name $Name -Anchor ($Before ? $Before : $After)
    $where = $Before ? "before $Before" : "after $After"
    if (-not $PSCmdlet.ShouldProcess($Variable, "Move group $Name $where")) { return }
    $group = $layout.Groups[$index]
    $layout.Groups.RemoveAt($index)
    $layout.Groups.Insert((Get-PathGroupIndex -Layout $layout -Before $Before -After $After), $group)
    Save-PathLayout $layout $PSCmdlet
    if ($PassThru) {
        $keys = New-KeySet
        foreach ($entry in $group.Entries) { $null = $keys.Add((Get-PathKey $entry)) }
        Write-PathEntryResult $Variable $keys
    }
}

<#
.SYNOPSIS
    Removes groups of PATH, or another PATH-like variable, with their entries.
.DESCRIPTION
    The group and its entries leave the variable. Added and Default can't be removed; an
    unknown name is an error that doesn't stop the others.
.PARAMETER Name
    The groups.
.PARAMETER Variable
    The environment variable. Default PATH.
.EXAMPLE
    Remove-PathGroup Dev
#>
function Remove-PathGroup {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipelineByPropertyName)][string[]]$Name,
        [Parameter(ValueFromPipelineByPropertyName)][ValidatePattern('^[^=]+$')][string]$Variable = 'PATH'
    )
    process {
        $layout = Get-PathLayout (Get-PathState $Variable)
        $changed = $false
        foreach ($item in $Name) {
            if ($item -in $script:BuiltIn) {
                $PSCmdlet.WriteError([Management.Automation.ErrorRecord]::new(
                        [InvalidOperationException]::new("${Variable}: $item is built in and can't be removed"),
                        'BuiltInPathGroup', 'InvalidOperation', $item))
                continue
            }
            $index = Find-PathGroup $layout $item
            if ($index -lt 0) {
                $PSCmdlet.WriteError([Management.Automation.ErrorRecord]::new(
                        [Management.Automation.ItemNotFoundException]::new("${Variable}: no group named '$item'"),
                        'PathGroupNotFound', 'ObjectNotFound', $item))
                continue
            }
            if ($PSCmdlet.ShouldProcess($Variable, "Remove group $item and its $($layout.Groups[$index].Entries.Count) entries")) {
                $layout.Groups.RemoveAt($index)
                $changed = $true
            }
        }
        if ($changed) { Save-PathLayout $layout $PSCmdlet }
    }
}

Export-ModuleMember -Function Get-PathEntry, Add-PathEntry, Remove-PathEntry, Move-PathEntry,
    Get-PathGroup, Set-PathGroup, Move-PathGroup, Remove-PathGroup
