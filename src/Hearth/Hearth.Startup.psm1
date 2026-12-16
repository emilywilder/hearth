# Hearth.Startup
# :: A startup folder whose files run only in the shells they are for: All.ps1 (every shell),
# :: Login.ps1 (login shells), Interactive.ps1 (interactive shells), Exit.ps1 (at exit).
# :: Spec: docs/specs/Startup.md.
#
# How files run
# :: In the scope Invoke-ShellStartup was called from, through the caller's SessionState: from a
# ::   profile that is the global scope, so what a file defines stays in the session.
# :: The file's own ExternalScript scriptblock is dot-sourced, so $PSScriptRoot and error
# ::   positions are the file's.
# :: The try/catch sits inside the scriptblock that runs in the caller's scope, so an error that
# ::   stops a file keeps the output so far, and the next file still runs.
#
# Pitfalls (from the earlier zsh port)
# :: Exit.ps1 runs at PowerShell.Exiting (Hooks), when modules that aren't loaded can't load, so
# ::   registering it loads Management and Utility first, and the exit action uses engine APIs.

$script:Phases = 'All', 'Login', 'Interactive', 'Exit'

# The last run's records, for Get-ShellStartup
$script:LastRun = @()

# The action of the Exit hook this module registered, to tell it from a user's hook of that name
$script:ExitAction = $null

# Process-wide marker that this process has counted itself in SHLVL: child processes don't
# inherit it, and a second run of the profile sees it
$script:ShellLevelMarker = 'Hearth.ShellLevel'

# Runs a file's scriptblock, $args[0], in the scope it is invoked in (the caller's, through
# InvokeScript). Output and errors go one by one to $args[1], which writes them from
# Invoke-ShellStartup: InvokeScript would otherwise collect the output until the file ends and
# print errors past any redirection. An error that stops the file is added to $args[2].
# $args, not a param block, so no variable is left in the caller's scope.
$script:RunFile = [scriptblock]::Create(
    'try { . $args[0] 2>&1 | ForEach-Object $args[1] } catch { $args[2].Add($_) }')

<#
.SYNOPSIS
    Tells whether the shell is interactive.
.DESCRIPTION
    True when PSReadLine is loaded. The console host loads it for an interactive shell, and not
    for -Command, -File or -NonInteractive, except with -NoExit.
.EXAMPLE
    if (Test-InteractiveShell) { Set-PSReadLineOption -EditMode Emacs }
#>
function Test-InteractiveShell {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    [bool](Get-Module PSReadLine)
}

<#
.SYNOPSIS
    Tells whether the shell is a login shell.
.DESCRIPTION
    pwsh has no notion of a login shell beyond its -Login switch, which terminals rarely pass. A
    shell is a login shell when it is interactive (Test-InteractiveShell) or pwsh was started
    with -Login (-l).
.EXAMPLE
    if (Test-LoginShell) { Start-SshAgent }
#>
function Test-LoginShell {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    if (Test-InteractiveShell) { return $true }
    [bool]([Environment]::GetCommandLineArgs() | Select-Object -Skip 1 | Where-Object { $_ -match '^(-{1,2}|/)(l|login)$' })
}

# $env:SHLVL as a number: missing, negative or non-numeric is 0
function Get-ShellLevel {
    $level = 0
    $null = [int]::TryParse($env:SHLVL, [ref]$level)
    [Math]::Max($level, 0)
}

# Adds one to $env:SHLVL, once per process. Returns the level.
function Update-ShellLevel {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param()
    if (-not [AppContext]::GetData($script:ShellLevelMarker)) {
        $env:SHLVL = (Get-ShellLevel) + 1
        [AppContext]::SetData($script:ShellLevelMarker, $true)
    }
    Get-ShellLevel
}

function New-StartupFile {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param([string]$Phase, [string]$Path, [string]$Status, [hashtable]$Run)
    [pscustomobject]@{
        PSTypeName  = 'Hearth.StartupFile'
        Phase       = $Phase
        Path        = $Path
        Status      = $Status
        Duration    = $null
        Error       = $null
        Interactive = $Run.Interactive
        Login       = $Run.Login
        ShellLevel  = $Run.ShellLevel
    }
}

# The error that reports a file stopped by $Record: the shown position would be the caller's, so
# the message starts with the file and line
function New-StartupError {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param([Management.Automation.ErrorRecord]$Record, [string]$Path)
    $at = [IO.Path]::GetFileName($Path)
    if ($Record.InvocationInfo -and $Record.InvocationInfo.ScriptName -eq $Path) {
        $at += ":$($Record.InvocationInfo.ScriptLineNumber)"
    }
    [Management.Automation.ErrorRecord]::new(
        [Management.Automation.RuntimeException]::new("${at}: $($Record.Exception.Message)", $Record.Exception),
        'StartupFileFailed', $Record.CategoryInfo.Category, $Path)
}

# Registers Exit.ps1 as the Exiting hook named Exit. It runs in the caller's scope, read at exit,
# so changes to the file after startup count.
function Register-ExitFile([string]$Path, [Management.Automation.SessionState]$State) {
    foreach ($name in 'Microsoft.PowerShell.Management', 'Microsoft.PowerShell.Utility') {
        if (-not (Get-Module $name)) { Import-Module $name -Global }
    }
    $action = {
        # Engine APIs only: at exit, modules that aren't loaded can't load
        $command = $ExecutionContext.InvokeCommand.GetCommand($Path, 'ExternalScript')
        if ($command) { $null = $State.InvokeCommand.InvokeScript($State, $command.ScriptBlock, @()) }
    }.GetNewClosure()
    $script:ExitAction = $action
    Register-ShellHook -Event Exiting -Name Exit -Action $action
}

# Removes the Exit hook if this module registered it
function Unregister-ExitFile {
    if (-not $script:ExitAction) { return }
    Get-ShellHook -Name Exit -Event Exiting |
        Where-Object { [object]::ReferenceEquals($_.Action, $script:ExitAction) } |
        Unregister-ShellHook -Confirm:$false
    $script:ExitAction = $null
}

<#
.SYNOPSIS
    Runs a startup folder's files for this kind of shell: All.ps1, Login.ps1, Interactive.ps1,
    and registers Exit.ps1 to run at exit.
.DESCRIPTION
    Call it once, from the profile. It first adds one to $env:SHLVL (once per process), then runs
    All.ps1 in every shell, Login.ps1 in login shells and Interactive.ps1 in interactive shells,
    in that order. Each file runs in the caller's scope, as if dot-sourced there, with its own
    $PSScriptRoot. A missing file is skipped. An error that stops a file is written, and the next
    file still runs. In an interactive shell, Exit.ps1 is registered as the Exiting hook named
    Exit (see Register-ShellHook). Get-ShellStartup shows what ran and how long it took.
.PARAMETER Path
    The startup folder.
.PARAMETER Interactive
    Overrides Test-InteractiveShell.
.PARAMETER Login
    Overrides Test-LoginShell.
.EXAMPLE
    Invoke-ShellStartup (Join-Path $PSScriptRoot Startup)
.EXAMPLE
    Invoke-ShellStartup ~/.config/powershell/Startup -Interactive $false -WhatIf

    Lists the files a -Command shell would run.
#>
function Invoke-ShellStartup {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0)]
        [string]$Path,
        [bool]$Interactive,
        [bool]$Login
    )

    $folder = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not $PSBoundParameters.ContainsKey('Interactive')) { $Interactive = Test-InteractiveShell }
    if (-not $PSBoundParameters.ContainsKey('Login')) { $Login = $Interactive -or (Test-LoginShell) }

    $level = Get-ShellLevel
    if ($PSCmdlet.ShouldProcess('$env:SHLVL', 'Add one for this shell process')) { $level = Update-ShellLevel }
    $run = @{ Interactive = $Interactive; Login = $Login; ShellLevel = $level }

    $wanted = @{ All = $true; Login = $Login; Interactive = $Interactive; Exit = $Interactive }
    $state = $PSCmdlet.SessionState
    $cmdlet = $PSCmdlet
    $sink = {
        if ($_ -is [Management.Automation.ErrorRecord]) { $cmdlet.WriteError($_) } else { $cmdlet.WriteObject($_) }
    }.GetNewClosure()
    $records = [Collections.Generic.List[psobject]]::new()
    foreach ($phase in $script:Phases) {
        $file = [IO.Path]::Combine($folder, "$phase.ps1")
        $record = New-StartupFile -Phase $phase -Path $file -Status 'Skipped' -Run $run
        if ($wanted[$phase] -and -not [IO.File]::Exists($file)) { $record.Status = 'Missing' }

        if ($phase -eq 'Exit') {
            if ($record.Status -eq 'Skipped' -and $wanted.Exit) {
                if ($PSCmdlet.ShouldProcess($file, 'Run at exit')) {
                    Register-ExitFile $file $state
                    $record.Status = 'Registered'
                }
            } elseif ($PSCmdlet.ShouldProcess('Exiting hook Exit', 'Remove')) {
                Unregister-ExitFile
            }
        } elseif ($record.Status -eq 'Skipped' -and $wanted[$phase] -and $PSCmdlet.ShouldProcess($file, 'Run')) {
            $code = $ExecutionContext.InvokeCommand.GetCommand($file, 'ExternalScript').ScriptBlock
            $failure = [Collections.Generic.List[object]]::new()
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $null = $state.InvokeCommand.InvokeScript($state, $script:RunFile, @($code, $sink, $failure))
            $clock.Stop()
            $record.Duration = $clock.Elapsed
            $record.Status = 'Ran'
            if ($failure.Count) {
                $record.Status = 'Failed'
                $record.Error = $failure[0]
                $PSCmdlet.WriteError((New-StartupError $failure[0] $file))
            }
        }
        $records.Add($record)
    }
    # -WhatIf ran nothing, so it leaves the last real run's records
    if (-not $WhatIfPreference) { $script:LastRun = $records.ToArray() }
}

<#
.SYNOPSIS
    Shows the last Invoke-ShellStartup run: each file's phase, status and duration.
.DESCRIPTION
    Returns one Hearth.StartupFile per phase, in run order, with Phase (All, Login, Interactive,
    Exit), Path, Status (Ran, Failed, Missing, Skipped, Registered), Duration, Error, and the
    run's Interactive, Login and ShellLevel.
.EXAMPLE
    Get-ShellStartup
.EXAMPLE
    Get-ShellStartup | Where-Object Status -eq Failed | Select-Object -ExpandProperty Error
#>
function Get-ShellStartup {
    [CmdletBinding()]
    [OutputType('Hearth.StartupFile')]
    param()
    foreach ($file in $script:LastRun) { $file }
}

Export-ModuleMember -Function Invoke-ShellStartup, Get-ShellStartup, Test-InteractiveShell, Test-LoginShell
