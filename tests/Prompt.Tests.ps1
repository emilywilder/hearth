# Hearth.Prompt. The prompt function is called directly; the window width comes from the host,
# so right prompt placement is tested through Join-PromptText with a given width.

BeforeAll {
    $script:Manifest = Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath src, Hearth, Hearth.psd1
    Import-Module PSReadLine
    $script:SavedPrompt = (Get-Item Function:prompt).ScriptBlock
    $script:SavedLineCount = (Get-PSReadLineOption).ExtraPromptLineCount

    # Runs a script block inside Hearth.Prompt, for its private functions
    function Invoke-InPrompt([scriptblock]$Script, [object[]]$Arguments) {
        $module = (Get-Module Hearth).NestedModules.Where({ $_.Name -eq 'Hearth.Prompt' }, 'First')[0]
        & $module $Script @Arguments
    }

    function Show-Escape([string]$Text) { $Text -replace "`e", '<E>' }
}

AfterAll {
    Set-Item Function:global:prompt -Value $script:SavedPrompt
    Set-PSReadLineOption -ExtraPromptLineCount $script:SavedLineCount
}

Describe 'Hearth prompt' -Tag Unit {
    BeforeEach {
        function global:prompt { 'before> ' }
        Import-Module $script:Manifest -Force
    }

    AfterEach {
        Remove-Module Hearth -Force -ErrorAction Ignore
        Remove-Variable SeenStatus -Scope Global -ErrorAction Ignore
    }

    Context 'Enable-Prompt, Disable-Prompt and Get-Prompt' {
        It 'changes nothing on import' {
            prompt | Should -Be 'before> '
            (Get-Prompt).Installed | Should -BeFalse
        }

        It "draws pwsh's own prompt with the short path by default" {
            Enable-Prompt
            prompt | Should -Be "PS $(ConvertTo-ShortPath)> "
        }

        It 'puts back the previous prompt on Disable' {
            Enable-Prompt -Left { 'hearth> ' }
            prompt | Should -Be 'hearth> '
            Disable-Prompt
            prompt | Should -Be 'before> '
        }

        It "leaves another tool's prompt alone, and Enable puts Hearth's back" {
            Enable-Prompt -Left { 'hearth> ' }
            function global:prompt { 'other> ' }
            (Get-Prompt).Installed | Should -BeFalse
            Disable-Prompt
            prompt | Should -Be 'other> '
            Enable-Prompt
            prompt | Should -Be 'hearth> '
        }

        It 'puts back the previous prompt on Remove-Module' {
            Enable-Prompt -Left { 'hearth> ' }
            Remove-Module Hearth
            prompt | Should -Be 'before> '
        }

        It 'changes only the parameters given' {
            Enable-Prompt -Left { 'L> ' } -Right { 'R' } -Name one -RightIndent 2
            Enable-Prompt -Name two
            $layout = Get-Prompt
            "$($layout.Left)" | Should -Be " 'L> ' "
            "$($layout.Right)" | Should -Be " 'R' "
            $layout.RightIndent | Should -Be 2
            $layout.Name | Should -Be 'two'
            $layout.PSTypeNames | Should -Contain 'Hearth.PromptLayout'
        }

        It 'removes the right prompt with an empty block' {
            Enable-Prompt -Right { 'R' }
            Enable-Prompt -Right {}
            (Get-Prompt).Right | Should -BeNullOrEmpty
        }

        It 'switches layouts through the pipeline' {
            Enable-Prompt -Left { 'full> ' } -Right { 'R' } -RightLine -1 -Name full
            $full = Get-Prompt
            Enable-Prompt -Left { '> ' } -Right {} -RightLine 0 -Name minimal
            prompt | Should -Be '> '
            $full | Enable-Prompt
            $layout = Get-Prompt
            $layout.Name | Should -Be 'full'
            $layout.RightLine | Should -Be -1
            "$($layout.Right)" | Should -Be " 'R' "
        }

        It 'tells PSReadLine how many lines are above the input, and puts the count back on Disable' {
            Set-PSReadLineOption -ExtraPromptLineCount 0
            Enable-Prompt -Left { "one`ntwo`n> " }
            $null = prompt
            (Get-PSReadLineOption).ExtraPromptLineCount | Should -Be 2
            Disable-Prompt
            (Get-PSReadLineOption).ExtraPromptLineCount | Should -Be 0
        }
    }

    Context 'Running the blocks' {
        It 'gives a block the context as $_ and as its first argument' {
            Enable-Prompt -Left { param($c) "$($_.PSTypeNames[0])|$($c.ShortPath)> " }
            prompt | Should -Be "Hearth.PromptContext|$(ConvertTo-ShortPath)> "
        }

        It 'joins what a block outputs with no separator' {
            Enable-Prompt -Left { 'a'; 1; 'b> ' }
            prompt | Should -Be 'a1b> '
        }

        It 'gives the blocks the same status the Prompting hooks got' {
            Register-ShellHook Prompting -Name Capture { $global:SeenStatus = $_.Status }
            Enable-Prompt -Left { if ([object]::ReferenceEquals($_.Status, $global:SeenStatus)) { 'same> ' } else { 'other> ' } }
            prompt | Should -Be 'same> '
        }

        It 'passes $? to the status' {
            Enable-Prompt -Left { "$($_.Status.StatementSucceeded)> " }
            Add-History -InputObject ([pscustomobject]@{ CommandLine = 'fail'; ExecutionStatus = 'Completed'; StartExecutionTime = [datetime]::Now; EndExecutionTime = [datetime]::Now })
            Get-Item -LiteralPath (Join-Path $TestDrive nosuch) 2>$null; $text = prompt
            $text | Should -Be 'False> '
        }

        It 'keeps $LASTEXITCODE and $Error as the last command left them' {
            Enable-Prompt -Left { & ([Environment]::ProcessPath) -NoProfile -Command 'exit 9'; Write-Error 'x' -ErrorAction SilentlyContinue; '> ' }
            $global:LASTEXITCODE = 3
            $global:Error.Clear()
            $null = prompt
            $global:LASTEXITCODE | Should -Be 3
            $global:Error.Count | Should -Be 0
        }

        It 'draws the default left prompt when the left block fails, and warns once' {
            Enable-Prompt -Left { throw 'broken' }
            $first = @(prompt 3>&1)
            "$($first[0])" | Should -Be 'Prompt: the left block failed: broken'
            $first[1] | Should -Be "PS $(ConvertTo-ShortPath)> "
            @(prompt 3>&1).Count | Should -Be 1
            (Get-Prompt).LastError.Exception.Message | Should -Be 'broken'
        }

        It 'warns again after Enable with a new block' {
            Enable-Prompt -Left { throw 'broken' }
            $null = prompt 3>$null
            Enable-Prompt -Left { throw 'still broken' }
            "$(@(prompt 3>&1)[0])" | Should -Be 'Prompt: the left block failed: still broken'
        }

        It 'counts an error a block writes as a failure' {
            Enable-Prompt -Left { Write-Error 'oops'; 'L> ' }
            prompt 3>$null | Should -Be "PS $(ConvertTo-ShortPath)> "
        }

        It 'draws no right prompt when the right block fails' {
            Enable-Prompt -Left { 'L> ' } -Right { throw 'broken' }
            prompt 3>$null | Should -Be 'L> '
        }
    }

    Context 'Placing the right prompt' {
        It 'goes at the right edge of the first line by default' {
            Enable-Prompt
            $layout = Get-Prompt
            $text = Invoke-InPrompt { param($i) Join-PromptText "ab`n> " 'R' $i.RightLine $i.RightIndent 20 } $layout
            Show-Escape $text | Should -Be "ab<E>7<E>[19G<E>[0mR<E>[0m<E>8`n> "
        }

        It 'goes on line <Line> of three' -ForEach @(
            @{ Line = -1; Expected = "a`nb`nc<E>7<E>[20G<E>[0mR<E>[0m<E>8" }
            @{ Line = 1; Expected = "a`nb<E>7<E>[20G<E>[0mR<E>[0m<E>8`nc" }
            @{ Line = 3; Expected = "a`nb`nc" }
        ) {
            Show-Escape (Invoke-InPrompt { param($l) Join-PromptText "a`nb`nc" 'R' $l 0 20 } $Line) | Should -Be $Expected
        }

        It 'is left out without a column to spare' {
            # width 20, indent 1: R in column 19, so column 18 must stay blank
            Invoke-InPrompt { Join-PromptText ('x' * 18) 'R' 0 1 20 } | Should -Be ('x' * 18)
            Invoke-InPrompt { Join-PromptText ('x' * 17) 'R' 0 1 20 } | Should -Not -Be ('x' * 17)
        }

        It 'takes no columns for escape sequences, and turns line breaks into spaces' {
            $right = "$($PSStyle.Foreground.Red)a`nb$($PSStyle.Reset)"
            Show-Escape (Invoke-InPrompt { param($r) Join-PromptText '> ' $r 0 0 10 } $right) |
                Should -Be "> <E>7<E>[8G<E>[0m<E>[31ma b<E>[0m<E>[0m<E>8"
        }

        It 'goes before the carriage return of a CRLF line end' {
            Show-Escape (Invoke-InPrompt { Join-PromptText "a`r`n> " 'R' 0 0 10 } ) |
                Should -Be "a<E>7<E>[10G<E>[0mR<E>[0m<E>8`r`n> "
        }

        It 'is left out when the window width is unknown' {
            Invoke-InPrompt { Join-PromptText '> ' 'R' 0 0 0 } | Should -Be '> '
        }
    }

    Context 'Get-PromptContext' {
        It 'returns the context' {
            $context = Get-PromptContext
            $context.PSTypeNames | Should -Contain 'Hearth.PromptContext'
            $context.Path | Should -Be $PWD.Path
            $context.ShortPath | Should -Be (ConvertTo-ShortPath)
            $context.UserName | Should -Be ([Environment]::UserName)
            $context.HostName | Should -Not -Match '\.'
            $context.Elevated | Should -BeOfType [bool]
            $context.NestedPromptLevel | Should -Be 0
            $context.Status.PSTypeNames | Should -Contain 'Hearth.CommandStatus'
        }

        It 'reads the shell level from SHLVL, 0 when unset' {
            $saved = $env:SHLVL
            try {
                $env:SHLVL = '3'
                (Get-PromptContext).ShellLevel | Should -Be 3
                $env:SHLVL = $null
                (Get-PromptContext).ShellLevel | Should -Be 0
            } finally { $env:SHLVL = $saved }
        }
    }

    Context 'Format-PromptText' {
        It 'styles with <Name>' -ForEach @(
            @{ Name = 'a colour name'; Params = @{ Foreground = 'Green' }; Expected = '<E>[32mx<E>[0m' }
            @{ Name = 'a number'; Params = @{ Foreground = '202' }; Expected = '<E>[38;5;202mx<E>[0m' }
            @{ Name = '#RRGGBB'; Params = @{ Background = '#102030' }; Expected = '<E>[48;2;16;32;48mx<E>[0m' }
            @{ Name = 'switches'; Params = @{ Bold = $true; Italic = $true; Underline = $true; Reverse = $true }; Expected = '<E>[1m<E>[3m<E>[4m<E>[7mx<E>[0m' }
        ) {
            Show-Escape (Format-PromptText x @Params) | Should -Be $Expected
        }

        It 'gives an empty string for empty or null text' {
            Format-PromptText '' -Foreground Red | Should -BeExactly ''
            Format-PromptText $null -Bold | Should -BeExactly ''
        }

        It 'takes the text from the pipeline' {
            'a', 'b' | Format-PromptText -Bold | ForEach-Object { Show-Escape $_ } | Should -Be '<E>[1ma<E>[0m', '<E>[1mb<E>[0m'
        }

        It 'refuses an unknown colour: <Color>' -ForEach @(
            @{ Color = 'Nope' }, @{ Color = '256' }, @{ Color = '#12345' }
        ) {
            { Format-PromptText x -Foreground $Color -ErrorAction Stop } | Should -Throw -ErrorId 'PromptColorNotFound*'
        }
    }
}
