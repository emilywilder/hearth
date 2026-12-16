# Hearth.Hooks
# :: Named handlers ("hooks") for shell events: LocationChanged, Prompting, CommandStarting,
# :: HistoryAdding, Exiting. Spec: docs/specs/Hooks.md.
#
# Wiring
# :: An event is wired into the shell when its first hook is registered, never on import:
# :: LocationChanged  $ExecutionContext.InvokeCommand.LocationChangedAction (previous one chained)
# :: Prompting        not wired: the prompt function calls Invoke-ShellEvent Prompting, because
# ::                  wrapping prompt breaks when a later tool redefines it and changes $? before
# ::                  the original prompt can read it
# :: CommandStarting  wraps the function PSConsoleHostReadLine (PSReadLine's)
# :: HistoryAdding    Set-PSReadLineOption -AddToHistoryHandler (previous one counts too)
# :: Exiting          Register-EngineEvent PowerShell.Exiting, a subscriber of its own
# :: Remove-Module puts back the previous handlers whose wiring is still Hearth's.
#
# Status of the last line (Prompting's argument)
# :: Built once per history entry: a redraw or an empty Enter adds no entry and keeps the status,
# :: with IsNew false. A program ran on the line when $LASTEXITCODE holds another box than the
# :: last prompt saw; restoring it after hooks assigns the same box, so hooks don't count.
#
# Pitfalls (from the earlier zsh port)
# :: PSReadLine's PSConsoleHostReadLine reads $? first thing, so the wrapper's first statement
# ::   must be the call to it.
# :: atuin replaces PSConsoleHostReadLine without chaining: hooks registered before it won't run.
# ::   Get-ShellEvent reports that as Replaced.
# :: At PowerShell.Exiting the runspace is closing: modules that aren't loaded yet can't load. Use
# ::   $ExecutionContext.InvokeCommand.GetCommand, not Get-Item Function:, which lives in
# ::   Management. The subscriber's action runs in a module of its own and sees nothing from here,
# ::   so a module-bound scriptblock is put into its session state.

# -Event is the public parameter name. The automatic $Event only exists inside event actions.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidAssignmentToAutomaticVariable', 'Event')]
param()

$script:EventNames = 'LocationChanged', 'Prompting', 'CommandStarting', 'HistoryAdding', 'Exiting'

# Event -> its hooks, in run order
$script:Hooks = @{}
foreach ($name in $script:EventNames) { $script:Hooks[$name] = [Collections.Generic.List[psobject]]::new() }

# Event -> @{ Previous; Installed } for the wiring in place
$script:Wiring = @{}

# Whether the prompt has called Invoke-ShellEvent Prompting
$script:PromptingCalled = $false

# The status of the last command line (Hearth.CommandStatus) and the history id it was built for
$script:LastStatus = $null
$script:LastStatusId = $null

# What the last prompt saw, to tell what a line added: the $LASTEXITCODE box (each program run
# stores a new one) and the newest record in $Error. Taken at import, so older ones don't count.
$script:SeenExitCode = $ExecutionContext.SessionState.PSVariable.GetValue('global:LASTEXITCODE')
$script:SeenError = $global:Error.Count ? $global:Error[0] : $null

# Paths ignore case on Windows and macOS, not on Linux
$script:PathComparison = $IsLinux ? [StringComparison]::Ordinal : [StringComparison]::OrdinalIgnoreCase

# PSReadLine's answers, from the strictest
$script:HistoryRank = @{ SkipAdding = 0; MemoryOnly = 1; MemoryAndFile = 2 }

# A HistoryAdding answer as an AddToHistoryOption name; $null when there is none
function ConvertTo-HistoryAnswer($Value) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [bool]) { return $Value ? 'MemoryAndFile' : 'SkipAdding' }
    $name = "$Value"
    if ($script:HistoryRank.ContainsKey($name)) { return $name }
    throw [ArgumentException]::new("not a history answer: '$name' (use SkipAdding, MemoryOnly, MemoryAndFile or a bool)")
}

# The stricter of two answers
function Select-StricterAnswer([string]$First, [string]$Second) {
    if (-not $Second) { return $First }
    $script:HistoryRank[$Second] -lt $script:HistoryRank[$First] ? $Second : $First
}

# Notes what this prompt sees, so the next line's status counts only what that line adds
function Set-StatusMark {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param()
    $script:SeenExitCode = $ExecutionContext.SessionState.PSVariable.GetValue('global:LASTEXITCODE')
    $script:SeenError = $global:Error.Count ? $global:Error[0] : $null
}

# The status of the last command line. A line is new when history has a newer entry than the one
# the last status was built for; otherwise the last status is returned, and with -Advance (a new
# prompt: a redraw or an empty Enter) it is no longer IsNew. Spec: docs/specs/Prompt.md.
function Get-CommandStatus([bool]$Succeeded = $true, [switch]$Advance) {
    $history = Get-History -Count 1
    $id = $history ? $history.Id : 0
    if ($script:LastStatus -and $id -eq $script:LastStatusId) {
        if ($Advance) {
            Set-StatusMark
            if ($script:LastStatus.IsNew) {
                $script:LastStatus = $script:LastStatus.psobject.Copy()
                $script:LastStatus.IsNew = $false
            }
        }
        return $script:LastStatus
    }

    $box = $ExecutionContext.SessionState.PSVariable.GetValue('global:LASTEXITCODE')
    $exitCode = ($null -ne $box -and -not [object]::ReferenceEquals($box, $script:SeenExitCode)) ? ($box -as [int]) : $null
    $errors = @(foreach ($record in $global:Error) {
            if ([object]::ReferenceEquals($record, $script:SeenError)) { break }
            $record
        })
    $ok = $Succeeded -and -not $exitCode
    $code = $ok ? 0 : ($exitCode ? $exitCode : 1)
    $status = [pscustomobject]@{
        PSTypeName         = 'Hearth.CommandStatus'
        Succeeded          = $ok
        Code               = $code
        Text               = ($IsWindows -and $code -lt 0) ? ('0x{0:X8}' -f $code) : "$code"
        ExitCode           = $exitCode
        StatementSucceeded = $Succeeded
        Errors             = $errors
        Line               = $history ? $history.CommandLine : $null
        StartTime          = $history ? $history.StartExecutionTime : $null
        EndTime            = $history ? $history.EndExecutionTime : $null
        Duration           = $history ? $history.EndExecutionTime - $history.StartExecutionTime : $null
        IsNew              = $true
    }
    $status.psobject.Members.Add([psscriptmethod]::new('ToString', { $this.Text }))
    $script:LastStatus = $status
    $script:LastStatusId = $id
    Set-StatusMark
    $status
}

function New-EventArgs {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'Named after .NET EventArgs')]
    param([string]$Event, [hashtable]$Properties)
    $Properties['PSTypeName'] = "Hearth.${Event}EventArgs"
    [pscustomobject]$Properties
}

# Runs one hook; returns its output, or throws
function Invoke-Hook([psobject]$Hook, [object]$Argument) {
    if ($Hook.Action) {
        $variables = [Collections.Generic.List[psvariable]]::new()
        $variables.Add([psvariable]::new('_', $Argument))
        $Hook.Action.InvokeWithContext($null, $variables, @($Argument))
    } else {
        $command = $ExecutionContext.InvokeCommand.GetCommand($Hook.CommandName, 'Function, Filter, ExternalScript, Cmdlet, Alias')
        if (-not $command) { throw [Management.Automation.CommandNotFoundException]::new("command not found: $($Hook.CommandName)") }
        if ($null -eq $Argument) { & $command } else { & $command $Argument }
    }
}

# Runs an event's hooks with the argument; for HistoryAdding returns the strictest answer
# Only engine APIs and Core commands here: at Exiting, Utility and Management may not load
function Invoke-HookList([string]$Event, [object]$Argument) {
    $variables = $ExecutionContext.SessionState.PSVariable
    $lastExit = $variables.Get('global:LASTEXITCODE')
    $hadExit = [bool]$lastExit
    $exitCode = $lastExit.Value
    $errors = @($global:Error)
    $answer = 'MemoryAndFile'
    try {
        # copied, so that a hook can register or unregister hooks while they run
        foreach ($hook in @($script:Hooks[$Event])) {
            try {
                $output = @(Invoke-Hook $hook $Argument)
                if ($Event -eq 'HistoryAdding') {
                    $given = $output.Count ? (ConvertTo-HistoryAnswer $output[-1]) : $null
                    $answer = Select-StricterAnswer $answer $given
                } elseif ($output.Count) {
                    $output | Out-Host
                }
            } catch {
                $record = $_
                # InvokeWithContext wraps what the hook threw
                if ($record.Exception -is [Management.Automation.MethodInvocationException] -and
                    $record.Exception.InnerException -is [Management.Automation.IContainsErrorRecord]) {
                    $record = $record.Exception.InnerException.ErrorRecord
                }
                $hook.Errors++
                $hook.LastError = $record
                $message = "$Event hook '$($hook.Name)' failed: $($record.Exception.Message)"
                if ($Event -eq 'Exiting') { $Host.UI.WriteWarningLine($message) } else { Write-Warning $message }
            }
        }
    } finally {
        if ($hadExit) { $global:LASTEXITCODE = $exitCode }
        elseif ($variables.Get('global:LASTEXITCODE')) { $variables.Remove('global:LASTEXITCODE') }
        $changed = $global:Error.Count -ne $errors.Count -or
            ($errors.Count -and -not [object]::ReferenceEquals($global:Error[0], $errors[0]))
        if ($changed) {
            $global:Error.Clear()
            if ($errors.Count) { $global:Error.AddRange($errors) }
        }
    }
    if ($Event -eq 'HistoryAdding') { $answer }
}

# Wires an event into the shell, once. Returns nothing; Get-ShellEvent reports the outcome.
function Connect-ShellEvent([string]$Event) {
    if ($Event -eq 'Prompting' -or $script:Wiring.ContainsKey($Event)) { return }
    if ($Event -in 'CommandStarting', 'HistoryAdding' -and -not (Get-Module PSReadLine)) { return }

    switch ($Event) {
        'LocationChanged' {
            $previous = $ExecutionContext.InvokeCommand.LocationChangedAction
            $installed = [EventHandler[Management.Automation.LocationChangedEventArgs]]{
                param($source, $Change)
                $before = $script:Wiring.LocationChanged.Previous
                if ($before) {
                    try { $before.Invoke($source, $Change) } catch { Write-Warning "LocationChanged: previous handler failed: $_" }
                }
                # PathInfo has no value equality: compare the paths as the file system does
                if (-not $Change.OldPath.Path.Equals($Change.NewPath.Path, $script:PathComparison)) {
                    Invoke-HookList LocationChanged (New-EventArgs LocationChanged @{ OldPath = $Change.OldPath; NewPath = $Change.NewPath })
                }
            }
            $ExecutionContext.InvokeCommand.LocationChangedAction = $installed
        }
        'CommandStarting' {
            $previous = (Get-Item -LiteralPath Function:\PSConsoleHostReadLine -ErrorAction Ignore).ScriptBlock
            if (-not $previous) { return }
            # The call must be the first statement: PSReadLine's version reads $? first thing
            $installed = {
                $line = & $script:Wiring.CommandStarting.Previous
                if ("$line".Trim()) { Invoke-HookList CommandStarting (New-EventArgs CommandStarting @{ Line = "$line" }) }
                $line
            }
            Set-Item -LiteralPath Function:\global:PSConsoleHostReadLine -Value $installed
        }
        'HistoryAdding' {
            $previous = (Get-PSReadLineOption).AddToHistoryHandler
            $installed = [Func[string, object]]{
                param($Line)
                $answer = 'MemoryAndFile'
                $before = $script:Wiring.HistoryAdding.Previous
                if ($before) {
                    try { $answer = Select-StricterAnswer $answer (ConvertTo-HistoryAnswer $before.Invoke($Line)) }
                    catch { Write-Warning "HistoryAdding: previous handler failed: $_" }
                }
                $answer = Select-StricterAnswer $answer (Invoke-HookList HistoryAdding (New-EventArgs HistoryAdding @{ Line = $Line }))
                [Microsoft.PowerShell.AddToHistoryOption]$answer
            }
            Set-PSReadLineOption -AddToHistoryHandler $installed
        }
        'Exiting' {
            $previous = $null
            $installed = Register-EngineEvent -SourceIdentifier PowerShell.Exiting -Action { & $invoke }
            $installed.Module.SessionState.PSVariable.Set('invoke', { Invoke-HookList Exiting $null })
        }
    }
    $script:Wiring[$Event] = @{ Previous = $previous; Installed = $installed }
}

# Whether Hearth's handler for the event is still the current one
function Test-ShellEventWired([string]$Event) {
    $installed = $script:Wiring[$Event].Installed
    if (-not $installed) { return $false }
    $current = switch ($Event) {
        'LocationChanged' { $ExecutionContext.InvokeCommand.LocationChangedAction }
        'CommandStarting' { (Get-Item -LiteralPath Function:\PSConsoleHostReadLine -ErrorAction Ignore).ScriptBlock }
        'HistoryAdding' { if (Get-Module PSReadLine) { (Get-PSReadLineOption).AddToHistoryHandler } }
        'Exiting' {
            @(Get-EventSubscriber -SourceIdentifier PowerShell.Exiting -ErrorAction Ignore).Action |
                Where-Object { [object]::ReferenceEquals($_, $installed) } | Select-Object -First 1
        }
    }
    [object]::ReferenceEquals($current, $installed)
}

<#
.SYNOPSIS
    Registers a named handler (a hook) for a shell event.
.DESCRIPTION
    Hooks run in the order they were registered, each isolated from the others: one that throws
    is reported as a warning, counted in its Errors and LastError, and the rest still run.
    $LASTEXITCODE and $Error are the same after the hooks as before.

    Registering a name that the event already has replaces that hook in place, so a profile can
    run again without adding duplicates.

    The first hook for an event wires the event into the shell (see Get-ShellEvent). Prompting is
    never wired: the prompt function calls Invoke-ShellEvent Prompting itself.

    Events and what a hook gets as $_ and as its first argument:
      LocationChanged  OldPath, NewPath (PathInfo); after any location change to another path
      Prompting        Status: the last command line's Hearth.CommandStatus (Succeeded, Code,
                       ExitCode of a program run on that line, Errors, Line, Duration, IsNew, ...)
      CommandStarting  Line; after a non-empty line is accepted, before it runs (needs PSReadLine)
      HistoryAdding    Line; the hook returns SkipAdding, MemoryOnly, MemoryAndFile or a bool
                       ($false = SkipAdding), and the strictest answer wins (needs PSReadLine)
      Exiting          nothing; the runspace is closing, so modules that aren't loaded yet can't
                       load: use .NET calls and commands already loaded
.PARAMETER Event
    The event: LocationChanged, Prompting, CommandStarting, HistoryAdding or Exiting.
.PARAMETER Action
    The handler. It runs in the scope it was created in; use $global: to change session variables.
.PARAMETER CommandName
    A function, script or cmdlet to run, looked up at each call, so redefining it takes effect. It
    gets the event's argument as its first argument.
.PARAMETER Name
    The hook's name, unique per event. Required with -Action; defaults to -CommandName.
.PARAMETER PassThru
    Returns the hook.
.EXAMPLE
    Register-ShellHook LocationChanged -Name Title { $Host.UI.RawUI.WindowTitle = $_.NewPath }
.EXAMPLE
    Register-ShellHook HistoryAdding -Name NoSpace { if ($_.Line.StartsWith(' ')) { 'SkipAdding' } }
.EXAMPLE
    function Update-Title($e) { $Host.UI.RawUI.WindowTitle = $e.NewPath }
    Register-ShellHook LocationChanged -CommandName Update-Title
#>
function Register-ShellHook {
    [CmdletBinding(DefaultParameterSetName = 'Action')]
    [OutputType('Hearth.ShellHook')]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateSet('LocationChanged', 'Prompting', 'CommandStarting', 'HistoryAdding', 'Exiting')]
        [string]$Event,

        [Parameter(Mandatory, Position = 1, ParameterSetName = 'Action')]
        [scriptblock]$Action,

        [Parameter(Mandatory, ParameterSetName = 'Command')]
        [ValidateNotNullOrEmpty()]
        [string]$CommandName,

        [Parameter(Mandatory, ParameterSetName = 'Action')]
        [Parameter(ParameterSetName = 'Command')]
        [ValidateNotNullOrEmpty()]
        [string]$Name,

        [switch]$PassThru
    )

    if (-not $Name) { $Name = $CommandName }
    $hooks = $script:Hooks[$Event]
    $existing = $hooks.Where({ $_.Name -eq $Name }, 'First')
    if ($existing) {
        $hook = $existing[0]
        $hook.Action = $Action
        $hook.CommandName = $CommandName ? $CommandName : $null
        $hook.Errors = 0
        $hook.LastError = $null
    } else {
        $hook = [pscustomobject]@{
            PSTypeName  = 'Hearth.ShellHook'
            Event       = $Event
            Order       = 0
            Name        = $Name
            Action      = $Action
            CommandName = $CommandName ? $CommandName : $null
            Errors      = 0
            LastError   = $null
        }
        $hooks.Add($hook)
    }
    Connect-ShellEvent $Event
    if ($PassThru) { $hook.Order = $hooks.IndexOf($hook) + 1; $hook }
}

<#
.SYNOPSIS
    Removes hooks registered with Register-ShellHook.
.DESCRIPTION
    The event's wiring stays in place, and does nothing while the event has no hooks.
.PARAMETER Name
    The hooks' names; wildcards are allowed. A name that matches no hook is an error.
.PARAMETER Event
    Only hooks of these events.
.PARAMETER InputObject
    Hooks, as Get-ShellHook returns them.
.EXAMPLE
    Unregister-ShellHook Title
.EXAMPLE
    Get-ShellHook -Event LocationChanged | Unregister-ShellHook
#>
function Unregister-ShellHook {
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Name')]
    param(
        [Parameter(Mandatory, Position = 0, ParameterSetName = 'Name')]
        [SupportsWildcards()]
        [string[]]$Name,

        [Parameter(ParameterSetName = 'Name')]
        [ValidateSet('LocationChanged', 'Prompting', 'CommandStarting', 'HistoryAdding', 'Exiting')]
        [string[]]$Event = $script:EventNames,

        [Parameter(Mandatory, ValueFromPipeline, ParameterSetName = 'InputObject')]
        [PSTypeName('Hearth.ShellHook')]
        [psobject[]]$InputObject
    )

    process {
        $targets = if ($PSCmdlet.ParameterSetName -eq 'InputObject') {
            $InputObject
        } else {
            foreach ($pattern in $Name) {
                $found = @(foreach ($e in $Event) { $script:Hooks[$e].Where({ $_.Name -like $pattern }) })
                if (-not $found) {
                    $exception = [Management.Automation.ItemNotFoundException]::new("No shell hook named '$pattern'.")
                    $PSCmdlet.WriteError([Management.Automation.ErrorRecord]::new($exception, 'ShellHookNotFound', 'ObjectNotFound', $pattern))
                }
                $found
            }
        }
        foreach ($hook in $targets) {
            if ($PSCmdlet.ShouldProcess("$($hook.Event) hook '$($hook.Name)'", 'Unregister')) {
                [void]$script:Hooks[$hook.Event].Remove($hook)
            }
        }
    }
}

<#
.SYNOPSIS
    Lists the registered hooks, in run order.
.DESCRIPTION
    One Hearth.ShellHook object per hook: its event, its place in the run order, its name, and
    what it runs (a scriptblock, or the name of a command). Errors counts how often the hook has
    failed since it was registered, and LastError holds the last failure. A failing hook doesn't
    stop the others. To see whether an event is still wired to pwsh, use Get-ShellEvent.
.PARAMETER Name
    Only hooks with these names; wildcards are allowed.
.PARAMETER Event
    Only hooks of these events.
.EXAMPLE
    Get-ShellHook
.EXAMPLE
    Get-ShellHook -Event Prompting | Where-Object Errors
#>
function Get-ShellHook {
    [CmdletBinding()]
    [OutputType('Hearth.ShellHook')]
    param(
        [Parameter(Position = 0)]
        [SupportsWildcards()]
        [string[]]$Name = '*',

        [ValidateSet('LocationChanged', 'Prompting', 'CommandStarting', 'HistoryAdding', 'Exiting')]
        [string[]]$Event = $script:EventNames
    )

    foreach ($e in $script:EventNames) {
        if ($e -notin $Event) { continue }
        # a copy: the pipeline may unregister hooks while this streams them
        $hooks = @($script:Hooks[$e])
        for ($i = 0; $i -lt $hooks.Count; $i++) {
            $hook = $hooks[$i]
            $hook.Order = $i + 1
            if ($Name.Where({ $hook.Name -like $_ }, 'First')) { $hook }
        }
    }
}

<#
.SYNOPSIS
    Shows, for each shell event, whether it is wired and how many hooks it has.
.DESCRIPTION
    Status is one of:
      Wired        Hearth's handler is the current one
      Replaced     another tool replaced it since, so the hooks don't run; load that tool before
                   registering the first hook
      Unwired      no hook registered yet
      Unavailable  the event needs PSReadLine, which isn't loaded
      Manual       Prompting: the prompt function must call Invoke-ShellEvent Prompting
.PARAMETER Event
    Only these events.
.EXAMPLE
    Get-ShellEvent
#>
function Get-ShellEvent {
    [CmdletBinding()]
    [OutputType('Hearth.ShellEventStatus')]
    param(
        [Parameter(Position = 0)]
        [ValidateSet('LocationChanged', 'Prompting', 'CommandStarting', 'HistoryAdding', 'Exiting')]
        [string[]]$Event = $script:EventNames
    )

    foreach ($e in $script:EventNames) {
        if ($e -notin $Event) { continue }
        $count = $script:Hooks[$e].Count
        $status, $detail = switch ($e) {
            'Prompting' {
                'Manual'
                $script:PromptingCalled ? 'Called by the prompt function.' : 'Not called yet: the prompt function must call Invoke-ShellEvent Prompting.'
            }
            default {
                if ($script:Wiring.ContainsKey($e)) {
                    if (Test-ShellEventWired $e) { 'Wired'; '' }
                    else {
                        'Replaced'
                        switch ($e) {
                            'LocationChanged' { 'LocationChangedAction was replaced by another tool.' }
                            'CommandStarting' { 'PSConsoleHostReadLine was replaced by another tool (e.g. atuin); load it before registering the first hook.' }
                            'HistoryAdding' { 'The PSReadLine AddToHistoryHandler was replaced by another tool.' }
                            'Exiting' { "Hearth's PowerShell.Exiting subscriber was unregistered." }
                        }
                    }
                } elseif ($count -and $e -in 'CommandStarting', 'HistoryAdding') {
                    'Unavailable'; 'Needs PSReadLine, which is not loaded.'
                } else {
                    'Unwired'; ''
                }
            }
        }
        [pscustomobject]@{
            PSTypeName = 'Hearth.ShellEventStatus'
            Event      = $e
            Status     = $status
            HookCount  = $count
            Detail     = $detail
        }
    }
}

<#
.SYNOPSIS
    Runs the hooks of a shell event.
.DESCRIPTION
    The prompt function calls this for Prompting, passing $? read in its first statement. Prompting
    works out the status of the last command line from $?, $LASTEXITCODE, $Error and history, and
    passes it to the hooks as Status. The other events run on their own once wired; calling them
    here is for tests and scripts.
    For HistoryAdding it returns the strictest answer of the hooks.
.PARAMETER Event
    The event.
.PARAMETER Succeeded
    Prompting: $? as the prompt read it, whether the line's last statement succeeded.
.PARAMETER ArgumentObject
    The argument the hooks get, instead of the one the event builds.
.EXAMPLE
    function prompt {
        $succeeded = $?
        Invoke-ShellEvent Prompting -Succeeded $succeeded
        "$PWD> "
    }
#>
function Invoke-ShellEvent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateSet('LocationChanged', 'Prompting', 'CommandStarting', 'HistoryAdding', 'Exiting')]
        [string]$Event,

        [bool]$Succeeded = $true,

        [object]$ArgumentObject
    )

    if ($Event -eq 'Prompting') {
        $script:PromptingCalled = $true
        if (-not $PSBoundParameters.ContainsKey('ArgumentObject')) {
            $ArgumentObject = New-EventArgs Prompting @{ Status = Get-CommandStatus $Succeeded -Advance }
        }
    }
    $result = Invoke-HookList $Event $ArgumentObject
    if ($Event -eq 'HistoryAdding') {
        # PSReadLine's enum when it is loaded, else its name
        $type = 'Microsoft.PowerShell.AddToHistoryOption' -as [type]
        $type ? [enum]::Parse($type, $result) : $result
    }
}

# Remove-Module: put back the previous handlers whose wiring is still Hearth's. Wiring another tool
# replaced since stays, as that tool may chain to it.
$ExecutionContext.SessionState.Module.OnRemove = {
    foreach ($e in @($script:Wiring.Keys)) {
        if (-not (Test-ShellEventWired $e)) { continue }
        $wiring = $script:Wiring[$e]
        switch ($e) {
            'LocationChanged' { $ExecutionContext.InvokeCommand.LocationChangedAction = $wiring.Previous }
            'CommandStarting' { Set-Item -LiteralPath Function:\global:PSConsoleHostReadLine -Value $wiring.Previous }
            'HistoryAdding' { Set-PSReadLineOption -AddToHistoryHandler $wiring.Previous }
            'Exiting' {
                Get-EventSubscriber -SourceIdentifier PowerShell.Exiting -ErrorAction Ignore |
                    Where-Object { [object]::ReferenceEquals($_.Action, $wiring.Installed) } |
                    Unregister-Event
                Remove-Job -Job $wiring.Installed -Force -ErrorAction Ignore
            }
        }
    }
}

Export-ModuleMember -Function Register-ShellHook, Unregister-ShellHook, Get-ShellHook, Get-ShellEvent, Invoke-ShellEvent
