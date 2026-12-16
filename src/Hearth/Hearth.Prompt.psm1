# Hearth.Prompt
# :: The prompt as two scriptblocks, left and right, each given a Hearth.PromptContext as $_.
# :: Enable-Prompt installs a prompt function that does the plumbing. Spec: docs/specs/Prompt.md.
#
# What the prompt function does, in order
# :: reads $? (its first statement), runs Invoke-ShellEvent Prompting (which works out the status,
# :: in Hooks), builds the context with that same status, calls the blocks, places the right
# :: prompt, and tells PSReadLine how many lines are above the input. $LASTEXITCODE and $Error are
# :: put back afterwards, so blocks that run git or fail don't change what the user sees.
#
# Pitfalls
# :: The function is set with a module-bound scriptblock, so it reaches this module's private
# ::   functions; Get-Prompt compares that scriptblock to tell whether it is still installed.
# :: The status lives in Hooks. Sibling nested modules can't see each other's private functions,
# ::   so Get-CommandStatus is reached through the Hearth module that holds both.
# :: Blocks run with $ErrorActionPreference Stop, so an error in one is reported once instead of
# ::   being written at every prompt.
# :: Right prompt (from the dotfiles' RPrompt port): at the end of its line, save the cursor and
# ::   colours (ESC 7), move to the column, draw, and restore (ESC 8). With `r`n line ends it goes
# ::   before the `r. Escape sequences take no columns; the console host knows double-width cells.

# CSI (colours, cursor moves), OSC (titles, links) and two-character escape sequences
$script:EscapePattern = '\e(?:\[[0-?]*[ -/]*[@-~]|\][^\a\e]*(?:\a|\e\\)|[@-Z\\-_78])'

# pwsh's own prompt, with the short path
$script:DefaultLeft = { "PS $($_.ShortPath)$('>' * ($_.NestedPromptLevel + 1)) " }

# The active layout
$script:Layout = @{ Name = ''; Description = ''; Left = $null; Right = $null; RightLine = 0; RightIndent = 1 }

# The last error a block threw, and the parts already warned about (warn once)
$script:LastError = $null
$script:Warned = @{}

# The prompt function Hearth installs, the one it replaced, and PSReadLine's line count before
$script:PromptBlock = {
    $succeeded = $?
    Get-PromptText $succeeded
}
$script:Previous = $null
$script:SavedLineCount = $null

# The status of the last line, from Hooks (one object per line, shared with the hooks)
function Get-LastStatus([bool]$Succeeded) {
    $me = $ExecutionContext.SessionState.Module
    $root = (Get-Module).Where({ $_.NestedModules -contains $me }, 'First')
    $hooks = $root ? $root[0].NestedModules.Where({ $_.Name -eq 'Hearth.Hooks' }, 'First') : $null
    if ($hooks) { & $hooks[0] { param($s) Get-CommandStatus $s } $Succeeded }
}

function New-PromptContext {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param([bool]$Succeeded)
    $level = 0
    [pscustomobject]@{
        PSTypeName        = 'Hearth.PromptContext'
        Status            = Get-LastStatus $Succeeded
        Path              = $ExecutionContext.SessionState.Path.CurrentLocation.Path
        ShortPath         = ConvertTo-ShortPath
        UserName          = [Environment]::UserName
        HostName          = [Net.Dns]::GetHostName().Split('.')[0]
        Elevated          = [Environment]::IsPrivilegedProcess
        ShellLevel        = [int]::TryParse("$env:SHLVL", [ref]$level) ? $level : 0
        NestedPromptLevel = [int]$global:NestedPromptLevel
    }
}

# Runs a block with the context; returns its output joined, or $null after a failure
function Invoke-PromptBlock([string]$Part, [scriptblock]$Block, [psobject]$Context) {
    $variables = [Collections.Generic.List[psvariable]]::new()
    $variables.Add([psvariable]::new('_', $Context))
    $variables.Add([psvariable]::new('ErrorActionPreference', 'Stop'))
    try {
        $output = $Block.InvokeWithContext($null, $variables, @($Context))
        -join @(foreach ($item in $output) { "$item" })
    } catch {
        $record = $_
        # InvokeWithContext wraps what the block threw
        if ($record.Exception -is [Management.Automation.MethodInvocationException] -and
            $record.Exception.InnerException -is [Management.Automation.IContainsErrorRecord]) {
            $record = $record.Exception.InnerException.ErrorRecord
        }
        $script:LastError = $record
        if (-not $script:Warned[$Part]) {
            $script:Warned[$Part] = $true
            Write-Warning "Prompt: the $($Part.ToLowerInvariant()) block failed: $($record.Exception.Message)"
        }
        $null
    }
}

# The columns $Text takes on screen
function Measure-PromptWidth {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingEmptyCatchBlock', '',
        Justification = 'A host without a RawUI throws; the line below is the fallback')]
    param([string]$Text)
    $plain = $Text -replace $script:EscapePattern
    try { return $Host.UI.RawUI.LengthInBufferCells($plain) } catch { }
    [Globalization.StringInfo]::new($plain).LengthInTextElements
}

# Columns in the window, or 0 when there is none (redirected output, some hosts)
function Get-WindowWidth {
    try { [int]$Host.UI.RawUI.WindowSize.Width } catch { 0 }
}

# The left prompt with the right one placed at the right edge of line $Line, or the left prompt
# alone when the right one is empty, the line doesn't exist or it doesn't fit
function Join-PromptText([string]$Left, [string]$Right, [int]$Line, [int]$Indent, [int]$Width) {
    $Right = $Right -replace '\r?\n', ' '
    $rightWidth = Measure-PromptWidth $Right
    if (-not $rightWidth -or $Width -le 0) { return $Left }
    $lines = $Left -split '\n'
    $index = $Line -lt 0 ? $lines.Count + $Line : $Line
    if ($index -lt 0 -or $index -ge $lines.Count) { return $Left }
    $text = $lines[$index]
    $lineEnd = $text.EndsWith("`r") ? "`r" : ''
    $text = $text.Substring(0, $text.Length - $lineEnd.Length)
    # 1-based column where it starts, so that it ends $Indent columns from the edge
    $column = $Width - $Indent - $rightWidth + 1
    # leave it out when it doesn't fit beside the line with a column to spare
    if ($column -le (Measure-PromptWidth $text) + 1) { return $Left }
    $lines[$index] = "$text`e7`e[${column}G`e[0m$Right`e[0m`e8$lineEnd"
    $lines -join "`n"
}

# PSReadLine redraws a prompt of several lines wrong unless it knows the lines above the input
function Set-PromptLineCount {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: -WhatIf belongs on the exported commands')]
    param([int]$Count)
    if (-not (Get-Module PSReadLine)) { return }
    if ((Get-PSReadLineOption).ExtraPromptLineCount -ne $Count) { Set-PSReadLineOption -ExtraPromptLineCount $Count }
}

# The prompt: what the installed prompt function returns
function Get-PromptText([bool]$Succeeded) {
    $variables = $ExecutionContext.SessionState.PSVariable
    $lastExit = $variables.Get('global:LASTEXITCODE')
    $hadExit = [bool]$lastExit
    $exitCode = $hadExit ? $lastExit.Value : $null
    $errors = @($global:Error)
    try {
        Invoke-ShellEvent Prompting -Succeeded $Succeeded
        $context = New-PromptContext $Succeeded
        $left = $null
        if ($script:Layout.Left) { $left = Invoke-PromptBlock -Part Left -Block $script:Layout.Left -Context $context }
        if ($null -eq $left) { $left = Invoke-PromptBlock -Part Default -Block $script:DefaultLeft -Context $context }
        $right = $script:Layout.Right ? (Invoke-PromptBlock -Part Right -Block $script:Layout.Right -Context $context) : ''
        Set-PromptLineCount ([regex]::Matches($left, "`n").Count)
        Join-PromptText -Left $left -Right $right -Line $script:Layout.RightLine -Indent $script:Layout.RightIndent -Width (Get-WindowWidth)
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
}

# The scriptblock of the current prompt function, or $null
function Get-CurrentPrompt {
    $ExecutionContext.InvokeCommand.GetCommand('prompt', 'Function').ScriptBlock
}

function Test-PromptInstalled {
    [object]::ReferenceEquals((Get-CurrentPrompt), $script:PromptBlock)
}

# Puts back the prompt Enable replaced, and PSReadLine's line count
function Restore-Prompt {
    if ($script:Previous) { Set-Item -LiteralPath Function:\global:prompt -Value $script:Previous }
    else { Remove-Item -LiteralPath Function:\global:prompt -ErrorAction Ignore }
    if ($null -ne $script:SavedLineCount -and (Get-Module PSReadLine)) {
        Set-PSReadLineOption -ExtraPromptLineCount $script:SavedLineCount
    }
    $script:Previous = $null
    $script:SavedLineCount = $null
}

<#
.SYNOPSIS
    Installs Hearth's prompt: a left and a right part, each a scriptblock.
.DESCRIPTION
    Each block gets a Hearth.PromptContext as $_ and as its first argument: Status (the last
    line's Hearth.CommandStatus), Path, ShortPath, UserName, HostName, Elevated, ShellLevel and
    NestedPromptLevel. What a block outputs is joined with no separator. Use Format-PromptText for
    colours. A block should use only $_ and commands, not variables from your profile.

    The right part is drawn at the right edge of one line of the left part, and left out when it
    doesn't fit. On a line above the input it stays put; on the input line, typing and inline
    suggestions can write over it.

    The prompt runs the Prompting hooks, puts $LASTEXITCODE and $Error back after the blocks, and
    tells PSReadLine how many lines the prompt has. A block that throws or writes an error is
    reported once as a warning and kept in Get-Prompt's LastError; a broken left block gives the
    default prompt, a broken right block none.

    Calling Enable-Prompt again changes only the parameters given, and puts Hearth's prompt back
    if another tool has replaced it. Every parameter also takes the pipeline by property name, so
    a layout from Get-Prompt can be piped in.
.PARAMETER Left
    The left prompt, which ends where you type. Default: pwsh's own, PS <short path>> .
.PARAMETER Right
    The right prompt. Default: none; -Right {} removes it.
.PARAMETER RightLine
    The line of the left prompt the right one goes on, counted like an array index: 0 (the
    default) is the first line, -1 the last.
.PARAMETER RightIndent
    Columns left free at the right edge, 1 by default.
.PARAMETER Name
    A name for the layout.
.PARAMETER Description
    A description of the layout.
.EXAMPLE
    Enable-Prompt -Right { if (-not $_.Status.Succeeded) { Format-PromptText "↳ $($_.Status)" -Foreground Red } }
.EXAMPLE
    Enable-Prompt -Left { Format-PromptText $_.ShortPath -Foreground Green; "`n> " }
.EXAMPLE
    $full = Get-Prompt
    Enable-Prompt -Left { '> ' } -Right {}
    $full | Enable-Prompt
#>
function Enable-Prompt {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0, ValueFromPipelineByPropertyName)][scriptblock]$Left,
        [Parameter(Position = 1, ValueFromPipelineByPropertyName)][scriptblock]$Right,
        [Parameter(ValueFromPipelineByPropertyName)][int]$RightLine,
        [Parameter(ValueFromPipelineByPropertyName)][ValidateRange(0, [int]::MaxValue)][int]$RightIndent,
        [Parameter(ValueFromPipelineByPropertyName)][AllowEmptyString()][string]$Name,
        [Parameter(ValueFromPipelineByPropertyName)][AllowEmptyString()][string]$Description
    )
    process {
        foreach ($key in 'Left', 'Right') {
            if (-not $PSBoundParameters.ContainsKey($key)) { continue }
            $block = $PSBoundParameters[$key]
            # an empty block is no block; the default left one is kept as none
            if ($block -and -not "$block".Trim()) { $block = $null }
            if ($key -eq 'Left' -and [object]::ReferenceEquals($block, $script:DefaultLeft)) { $block = $null }
            $script:Layout[$key] = $block
            $script:Warned.Remove($key)
            if ($key -eq 'Left') { $script:Warned.Remove('Default') }
        }
        foreach ($key in 'RightLine', 'RightIndent', 'Name', 'Description') {
            if ($PSBoundParameters.ContainsKey($key)) { $script:Layout[$key] = $PSBoundParameters[$key] }
        }
    }
    end {
        if (Test-PromptInstalled) { return }
        $script:Previous = Get-CurrentPrompt
        if ($null -eq $script:SavedLineCount -and (Get-Module PSReadLine)) {
            $script:SavedLineCount = (Get-PSReadLineOption).ExtraPromptLineCount
        }
        Set-Item -LiteralPath Function:\global:prompt -Value $script:PromptBlock
    }
}

<#
.SYNOPSIS
    Puts back the prompt that was there before Enable-Prompt.
.DESCRIPTION
    Does nothing when the prompt is no longer Hearth's (another tool or your profile has defined
    one since): that one stays. The layout is kept, so Enable-Prompt alone brings it back.
.EXAMPLE
    Disable-Prompt
#>
function Disable-Prompt {
    [CmdletBinding()]
    param()
    if (Test-PromptInstalled) { Restore-Prompt }
}

<#
.SYNOPSIS
    Returns the prompt's layout, and whether it is installed.
.DESCRIPTION
    A Hearth.PromptLayout: Name, Description, Left, Right, RightLine, RightIndent, as Enable-Prompt
    set them (Left is the default block when none was given), plus Installed (whether the prompt
    function is still Hearth's) and LastError (the last error a block threw). Pipe it to
    Enable-Prompt to switch back to it.
.EXAMPLE
    Get-Prompt
.EXAMPLE
    $saved = Get-Prompt; Enable-Prompt -Left { '> ' }; $saved | Enable-Prompt
#>
function Get-Prompt {
    [CmdletBinding()]
    [OutputType('Hearth.PromptLayout')]
    param()
    [pscustomobject]@{
        PSTypeName  = 'Hearth.PromptLayout'
        Name        = $script:Layout.Name
        Description = $script:Layout.Description
        Left        = $script:Layout.Left ?? $script:DefaultLeft
        Right       = $script:Layout.Right
        RightLine   = $script:Layout.RightLine
        RightIndent = $script:Layout.RightIndent
        Installed   = Test-PromptInstalled
        LastError   = $script:LastError
    }
}

<#
.SYNOPSIS
    Returns what a prompt block gets as $_: the status of the last line, the path and more.
.DESCRIPTION
    A Hearth.PromptContext: Status (Hearth.CommandStatus), Path, ShortPath, UserName, HostName,
    Elevated, ShellLevel and NestedPromptLevel. For your own prompt function, and for trying a
    block out: & $block (Get-PromptContext). Status is the one the last Prompting event worked out.
.PARAMETER Succeeded
    $?, read in the prompt's first statement. Without it, a line whose last statement failed counts
    as succeeded unless a program on it failed.
.EXAMPLE
    function prompt {
        $succeeded = $?
        Invoke-ShellEvent Prompting -Succeeded $succeeded
        $ctx = Get-PromptContext -Succeeded $succeeded
        "$($ctx.ShortPath)> "
    }
#>
function Get-PromptContext {
    [CmdletBinding()]
    [OutputType('Hearth.PromptContext')]
    param([bool]$Succeeded = $true)
    New-PromptContext $Succeeded
}

# A colour as an escape sequence, or $null when it isn't one
function ConvertTo-ColorSequence([string]$Color, [bool]$Background) {
    $palette = $Background ? $PSStyle.Background : $PSStyle.Foreground
    $number = 0
    if ($Color -match '^#([0-9A-Fa-f]{6})$') {
        return $palette.FromRgb([Convert]::ToInt32($Matches[1], 16))
    }
    if ([int]::TryParse($Color, [ref]$number)) {
        if ($number -lt 0 -or $number -gt 255) { return $null }
        return "`e[$($Background ? 48 : 38);5;${number}m"
    }
    $property = $palette.psobject.Properties.Where({ $_.Name -eq $Color -and $_.Value -is [string] }, 'First')
    if ($property) { $property[0].Value }
}

<#
.SYNOPSIS
    Returns text with the escape sequences for a style before it and a reset after it.
.DESCRIPTION
    For prompt blocks, and anywhere else. Empty or $null text gives an empty string, with no
    sequences. An unknown colour is an error.
.PARAMETER Text
    The text.
.PARAMETER Foreground
    The text colour: a name from $PSStyle.Foreground (Green, BrightBlack), a number from 0 to 255,
    or #RRGGBB.
.PARAMETER Background
    The background colour, in the same forms.
.PARAMETER Bold
    Bold text.
.PARAMETER Italic
    Italic text. Not every terminal shows it.
.PARAMETER Underline
    Underlined text.
.PARAMETER Reverse
    Swaps the text and background colours.
.EXAMPLE
    Format-PromptText $_.ShortPath -Foreground Green -Bold
.EXAMPLE
    Format-PromptText 'warning' -Foreground '#ffaa00' -Underline
#>
function Format-PromptText {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline)][AllowNull()][AllowEmptyString()][string]$Text,
        [string]$Foreground,
        [string]$Background,
        [switch]$Bold,
        [switch]$Italic,
        [switch]$Underline,
        [switch]$Reverse
    )
    process {
        $style = [Text.StringBuilder]::new()
        foreach ($pair in @(@($Foreground, $false), @($Background, $true))) {
            if (-not $pair[0]) { continue }
            $sequence = ConvertTo-ColorSequence $pair[0] $pair[1]
            if ($null -eq $sequence) {
                $exception = [ArgumentException]::new("'$($pair[0])' is not a colour: use a name from `$PSStyle.Foreground, a number from 0 to 255 or #RRGGBB")
                # statement-terminating, like a bad parameter: a block calling this fails, as the
                # block's ErrorActionPreference doesn't reach a module function's WriteError
                $PSCmdlet.ThrowTerminatingError([Management.Automation.ErrorRecord]::new($exception, 'PromptColorNotFound', 'InvalidArgument', $pair[0]))
            }
            [void]$style.Append($sequence)
        }
        if (-not $Text) { return '' }
        if ($Bold) { [void]$style.Append($PSStyle.Bold) }
        if ($Italic) { [void]$style.Append($PSStyle.Italic) }
        if ($Underline) { [void]$style.Append($PSStyle.Underline) }
        if ($Reverse) { [void]$style.Append($PSStyle.Reverse) }
        "$style$Text$($PSStyle.Reset)"
    }
}

# Remove-Module: put back the previous prompt, if Hearth's is still the current one
$ExecutionContext.SessionState.Module.OnRemove = {
    if (Test-PromptInstalled) { Restore-Prompt }
}

Export-ModuleMember -Function Enable-Prompt, Disable-Prompt, Get-Prompt, Get-PromptContext, Format-PromptText
