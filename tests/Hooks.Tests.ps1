# Hearth.Hooks. PSReadLine is loaded here, but ReadLine itself needs a console, so the tests define
# PSConsoleHostReadLine as a stub that returns a line.

BeforeAll {
    $script:Manifest = Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath src, Hearth, Hearth.psd1
    Import-Module PSReadLine
    $script:SavedHistoryHandler = (Get-PSReadLineOption).AddToHistoryHandler
    $script:SavedLocationAction = $ExecutionContext.InvokeCommand.LocationChangedAction

    # Runs a script in a fresh pwsh with Hearth imported; returns its output lines
    function Invoke-FreshPwsh([string]$Script) {
        $command = "Import-Module '$script:Manifest'; $Script"
        @($null | & ([Environment]::ProcessPath) -NoProfile -NonInteractive -Command $command 2>&1 | ForEach-Object { "$_" })
    }
}

AfterAll {
    Set-PSReadLineOption -AddToHistoryHandler $script:SavedHistoryHandler
    $ExecutionContext.InvokeCommand.LocationChangedAction = $script:SavedLocationAction
    Remove-Item Function:PSConsoleHostReadLine -ErrorAction Ignore
}

Describe 'Hearth hooks' -Tag Unit {
    BeforeEach {
        function global:PSConsoleHostReadLine { 'git status' }
        Import-Module $script:Manifest -Force
        $global:HookLog = [Collections.Generic.List[string]]::new()
    }

    AfterEach {
        Remove-Module Hearth -Force -ErrorAction Ignore
        Remove-Variable HookLog, SeenStatus -Scope Global -ErrorAction Ignore
    }

    Context 'Register-ShellHook' {
        It 'requires a name with -Action' {
            (Get-Command Register-ShellHook).Parameters.Name.ParameterSets['Action'].IsMandatory | Should -BeTrue
        }

        It 'names a -CommandName hook after the command' {
            Register-ShellHook Prompting -CommandName Get-Date -PassThru | ForEach-Object Name | Should -Be 'Get-Date'
        }

        It 'returns the hook with -PassThru, and nothing without' {
            Register-ShellHook Prompting -Name A { } | Should -BeNullOrEmpty
            $hook = Register-ShellHook Prompting -Name B { } -PassThru
            $hook.PSTypeNames | Should -Contain 'Hearth.ShellHook'
            $hook.Order | Should -Be 2
        }

        It 'replaces a hook of the same name in place, with its error count reset' {
            Register-ShellHook Prompting -Name A { throw 'x' }
            Register-ShellHook Prompting -Name B { }
            Invoke-ShellEvent Prompting 3>$null
            Register-ShellHook Prompting -Name A { 'new' }
            $hooks = @(Get-ShellHook -Event Prompting)
            $hooks.Name | Should -Be 'A', 'B'
            "$($hooks[0].Action)" | Should -Be " 'new' "
            $hooks[0].Errors | Should -Be 0
        }

        It 'keeps the same name apart in different events' {
            Register-ShellHook Prompting -Name A { }
            Register-ShellHook Exiting -Name A { }
            @(Get-ShellHook A).Count | Should -Be 2
        }
    }

    Context 'Get-ShellHook and Unregister-ShellHook' {
        BeforeEach {
            Register-ShellHook Prompting -Name One { }
            Register-ShellHook Prompting -Name Two { }
            Register-ShellHook Exiting -Name Three { }
        }

        It 'lists hooks in event and run order' {
            (Get-ShellHook).Name | Should -Be 'One', 'Two', 'Three'
            (Get-ShellHook).Order | Should -Be 1, 2, 1
        }

        It 'filters by name with wildcards, and by event' {
            (Get-ShellHook T*).Name | Should -Be 'Two', 'Three'
            (Get-ShellHook -Event Exiting).Name | Should -Be 'Three'
        }

        It 'removes by name, with wildcards and an event filter' {
            Unregister-ShellHook T* -Event Prompting
            (Get-ShellHook).Name | Should -Be 'One', 'Three'
        }

        It 'removes what comes through the pipeline' {
            Get-ShellHook -Event Prompting | Unregister-ShellHook
            (Get-ShellHook).Name | Should -Be 'Three'
        }

        It 'reports a name that matches nothing' {
            Unregister-ShellHook Nope -ErrorVariable failed -ErrorAction SilentlyContinue
            $failed[0].FullyQualifiedErrorId | Should -BeLike 'ShellHookNotFound*'
        }

        It 'removes nothing with -WhatIf' {
            Unregister-ShellHook * -WhatIf
            @(Get-ShellHook).Count | Should -Be 3
        }
    }

    Context 'Running hooks' {
        It 'gives an -Action hook the argument as $_ and as its first argument' {
            Register-ShellHook Prompting -Name A { param($e) $global:HookLog.Add("$($_.Line)|$($e.Line)") }
            Invoke-ShellEvent Prompting -ArgumentObject ([pscustomobject]@{ Line = 'x' })
            $global:HookLog | Should -Be 'x|x'
        }

        It 'gives a -CommandName hook the argument, looking the command up at each call' {
            function global:Test-HearthHook($e) { $global:HookLog.Add("first $($e.Line)") }
            Register-ShellHook Prompting -CommandName Test-HearthHook
            Invoke-ShellEvent Prompting -ArgumentObject ([pscustomobject]@{ Line = 'x' })
            function global:Test-HearthHook($e) { $global:HookLog.Add("second $($e.Line)") }
            Invoke-ShellEvent Prompting -ArgumentObject ([pscustomobject]@{ Line = 'y' })
            $global:HookLog | Should -Be 'first x', 'second y'
            Remove-Item Function:Test-HearthHook
        }

        It 'runs the others when one fails, and records the failure' {
            Register-ShellHook Prompting -Name Bad { throw 'kaboom' }
            Register-ShellHook Prompting -Name Good { $global:HookLog.Add('good') }
            Invoke-ShellEvent Prompting -WarningVariable warned 3>$null
            $global:HookLog | Should -Be 'good'
            "$warned" | Should -Be "Prompting hook 'Bad' failed: kaboom"
            $bad = Get-ShellHook Bad
            $bad.Errors | Should -Be 1
            $bad.LastError.Exception.Message | Should -Be 'kaboom'
        }

        It 'fails a -CommandName hook whose command is missing' {
            Register-ShellHook Prompting -CommandName Get-NoSuchHearthThing
            Invoke-ShellEvent Prompting 3>$null
            (Get-ShellHook Get-NoSuchHearthThing).Errors | Should -Be 1
        }

        It 'keeps $LASTEXITCODE when a hook runs a native command' {
            Register-ShellHook Prompting -Name Native { & ([Environment]::ProcessPath) -NoProfile -Command 'exit 9' }
            $global:LASTEXITCODE = 3
            Invoke-ShellEvent Prompting
            $global:LASTEXITCODE | Should -Be 3
        }

        It 'leaves $LASTEXITCODE unset when it was unset' {
            Register-ShellHook Prompting -Name Native { & ([Environment]::ProcessPath) -NoProfile -Command 'exit 9' }
            Remove-Variable LASTEXITCODE -Scope Global -ErrorAction Ignore
            Invoke-ShellEvent Prompting
            Get-Variable LASTEXITCODE -Scope Global -ErrorAction Ignore | Should -BeNullOrEmpty
        }

        It 'keeps $Error as it was' {
            Register-ShellHook Prompting -Name Bad { Write-Error 'in hook'; throw 'kaboom' }
            $global:Error.Clear()
            Write-Error 'before' -ErrorAction SilentlyContinue
            $first = $global:Error[0]
            Invoke-ShellEvent Prompting 2>$null 3>$null
            $global:Error.Count | Should -Be 1
            [object]::ReferenceEquals($global:Error[0], $first) | Should -BeTrue
        }

    }

    Context 'Prompting status' {
        BeforeAll {
            # A line as the host would leave it: optionally a program's exit code (a new box in
            # $LASTEXITCODE), then a history entry. Returns the status the hooks get.
            function Invoke-Line([string]$Line, $ExitCode, [bool]$Succeeded = $true, [int]$Seconds = 1) {
                if ($null -ne $ExitCode) { $global:LASTEXITCODE = [int]$ExitCode }
                if ($Line) {
                    $end = [datetime]::Now
                    Add-History -InputObject ([pscustomobject]@{
                            CommandLine = $Line; ExecutionStatus = 'Completed'
                            StartExecutionTime = $end.AddSeconds(-$Seconds); EndExecutionTime = $end
                        })
                }
                $global:SeenStatus = $null
                Invoke-ShellEvent Prompting -Succeeded $Succeeded
                $global:SeenStatus
            }
        }

        BeforeEach {
            Register-ShellHook Prompting -Name Capture { $global:SeenStatus = $_.Status }
            Invoke-Line 'start' | Out-Null
        }

        It 'passes a Hearth.CommandStatus as Status' {
            $global:LASTEXITCODE = 0
            $status = Invoke-Line 'ls'
            $status.PSTypeNames | Should -Contain 'Hearth.CommandStatus'
            $status.Line | Should -Be 'ls'
            $status.IsNew | Should -BeTrue
            $status.Duration.TotalSeconds | Should -BeGreaterOrEqual 0.9
        }

        It 'fails a line whose program failed, though $? was true' {
            $status = Invoke-Line 'build' -ExitCode 1
            $status.Succeeded | Should -BeFalse
            $status.Code | Should -Be 1
            $status.ExitCode | Should -Be 1
            $status.StatementSucceeded | Should -BeTrue
        }

        It 'ignores an exit code left by an earlier line' {
            Invoke-Line 'git status' -ExitCode 128 -Succeeded $false | Out-Null
            $status = Invoke-Line 'Get-ChildItem'
            $status.Succeeded | Should -BeTrue
            $status.Code | Should -Be 0
            $status.ExitCode | Should -BeNullOrEmpty
        }

        It 'gives code 1 when $? was false and no program ran' {
            $status = Invoke-Line 'Get-Item nosuch' -Succeeded $false
            $status.Succeeded | Should -BeFalse
            $status.Code | Should -Be 1
            "$status" | Should -Be '1'
        }

        It 'shows the errors a line added without failing it' {
            Write-Error 'silenced' -ErrorAction SilentlyContinue
            $status = Invoke-Line 'Get-Item nosuch -ErrorAction SilentlyContinue'
            $status.Succeeded | Should -BeTrue
            @($status.Errors).Count | Should -Be 1
            $status.Errors[0].Exception.Message | Should -Be 'silenced'
            (Invoke-Line 'next').Errors | Should -BeNullOrEmpty
        }

        It 'keeps the status, no longer new, when no line was added' {
            $first = Invoke-Line 'cmd /c exit 3' -ExitCode 3
            $again = Invoke-Line ''
            $again.Line | Should -Be 'cmd /c exit 3'
            $again.Code | Should -Be 3
            $again.IsNew | Should -BeFalse
            $first.IsNew | Should -BeTrue
        }

        It 'does not count a program a hook ran' {
            Register-ShellHook Prompting -Name Native { & ([Environment]::ProcessPath) -NoProfile -Command 'exit 9' }
            Invoke-Line 'one' | Out-Null
            (Invoke-Line 'two').ExitCode | Should -BeNullOrEmpty
        }

        It 'writes Windows status codes in hex' -Skip:(-not $IsWindows) {
            $status = Invoke-Line 'interrupted' -ExitCode -1073741510
            $status.Text | Should -Be '0xC000013A'
            "$status" | Should -Be '0xC000013A'
        }
    }

    Context 'HistoryAdding answers' {
        It 'takes the strictest answer: <Answers> is <Expected>' -ForEach @(
            @{ Answers = @(); Expected = 'MemoryAndFile' }
            @{ Answers = @('MemoryOnly'); Expected = 'MemoryOnly' }
            @{ Answers = @('MemoryOnly', 'SkipAdding'); Expected = 'SkipAdding' }
            @{ Answers = @($true); Expected = 'MemoryAndFile' }
            @{ Answers = @($false, 'MemoryOnly'); Expected = 'SkipAdding' }
        ) {
            $i = 0
            foreach ($answer in $Answers) {
                Register-ShellHook HistoryAdding -Name "H$((++$i))" { $answer }.GetNewClosure()
            }
            "$(Invoke-ShellEvent HistoryAdding -ArgumentObject ([pscustomobject]@{ Line = 'x' }))" | Should -Be $Expected
        }

        It 'fails a hook whose output is not an answer' {
            Register-ShellHook HistoryAdding -Name Chatty { 'hello' }
            "$(Invoke-ShellEvent HistoryAdding -ArgumentObject ([pscustomobject]@{ Line = 'x' }) 3>$null)" | Should -Be 'MemoryAndFile'
            (Get-ShellHook Chatty).Errors | Should -Be 1
        }

        It "answers PSReadLine together with its previous handler, which keeps secrets out of the file" {
            Register-ShellHook HistoryAdding -Name Skip { if ($_.Line -like 'skip*') { 'SkipAdding' } }
            $handler = (Get-PSReadLineOption).AddToHistoryHandler
            "$($handler.Invoke('skip me'))" | Should -Be 'SkipAdding'
            "$($handler.Invoke('ls'))" | Should -Be 'MemoryAndFile'
            "$($handler.Invoke('$password = 1'))" | Should -Be 'MemoryOnly'
        }
    }

    Context 'Wiring' {
        It 'wires nothing on import' {
            (Get-ShellEvent | Where-Object Event -ne Prompting).Status | Should -Be 'Unwired', 'Unwired', 'Unwired', 'Unwired'
        }

        It 'runs LocationChanged when the path changes, not when it stays' {
            $start = $PWD
            Register-ShellHook LocationChanged -Name Log { $global:HookLog.Add("$($_.OldPath)>$($_.NewPath)") }
            try {
                Set-Location $TestDrive
                Set-Location $TestDrive
            } finally { Set-Location $start }
            $global:HookLog | Should -Be "$start>$TestDrive", "$TestDrive>$start"
        }

        It 'chains to the previous LocationChangedAction and puts it back on Remove-Module' {
            $previous = [EventHandler[Management.Automation.LocationChangedEventArgs]]{ $global:HookLog.Add('previous') }
            $ExecutionContext.InvokeCommand.LocationChangedAction = $previous
            Register-ShellHook LocationChanged -Name Log { $global:HookLog.Add('hook') }
            Push-Location $TestDrive; Pop-Location
            $global:HookLog | Should -Be 'previous', 'hook', 'previous', 'hook'
            Remove-Module Hearth
            [object]::ReferenceEquals($ExecutionContext.InvokeCommand.LocationChangedAction, $previous) | Should -BeTrue
            $ExecutionContext.InvokeCommand.LocationChangedAction = $script:SavedLocationAction
        }

        It 'runs CommandStarting before the line is returned, and not for blank lines' {
            Register-ShellHook CommandStarting -Name Log { $global:HookLog.Add($_.Line) }
            PSConsoleHostReadLine | Should -Be 'git status'
            function global:PSConsoleHostReadLine { '   ' }
            # Hearth's wrapper calls the function it replaced, so swap the stub through Remove-Module
            Remove-Module Hearth; Import-Module $script:Manifest -Force
            Register-ShellHook CommandStarting -Name Log { $global:HookLog.Add($_.Line) }
            $null = PSConsoleHostReadLine
            $global:HookLog | Should -Be 'git status'
        }

        It 'reports Replaced when another tool redefines PSConsoleHostReadLine, and leaves it on Remove-Module' {
            Register-ShellHook CommandStarting -Name Log { }
            (Get-ShellEvent CommandStarting).Status | Should -Be 'Wired'
            function global:PSConsoleHostReadLine { 'other tool' }
            (Get-ShellEvent CommandStarting).Status | Should -Be 'Replaced'
            Remove-Module Hearth
            PSConsoleHostReadLine | Should -Be 'other tool'
        }

        It 'puts the previous history handler back on Remove-Module' {
            Register-ShellHook HistoryAdding -Name A { }
            Remove-Module Hearth
            [object]::ReferenceEquals((Get-PSReadLineOption).AddToHistoryHandler, $script:SavedHistoryHandler) | Should -BeTrue
        }

        It 'reports Prompting as Manual until the prompt calls it' {
            (Get-ShellEvent Prompting).Detail | Should -BeLike 'Not called yet*'
            Invoke-ShellEvent Prompting
            (Get-ShellEvent Prompting).Detail | Should -BeLike 'Called*'
        }
    }
}

Describe 'Hearth hooks in a fresh shell' -Tag Integration {
    It 'runs Exiting hooks when the shell exits, each isolated' {
        $lines = Invoke-FreshPwsh @'
Register-ShellHook Exiting -Name Fail { throw 'nope' }
Register-ShellHook Exiting -Name Bye { [Console]::WriteLine('bye') }
'end'
'@
        $lines | Should -Contain 'end'
        $lines | Should -Contain 'bye'
        $lines -match "Exiting hook 'Fail' failed: nope" | Should -Not -BeNullOrEmpty
        $lines.IndexOf('end') | Should -BeLessThan $lines.IndexOf('bye')
    }

    It 'registers one PowerShell.Exiting subscriber however many hooks there are' {
        $lines = Invoke-FreshPwsh @'
Register-ShellHook Exiting -Name A { }
Register-ShellHook Exiting -Name B { }
@(Get-EventSubscriber -SourceIdentifier PowerShell.Exiting).Count
'@
        $lines | Should -Be '1'
    }

    It 'reports PSReadLine events as Unavailable without PSReadLine' {
        $lines = Invoke-FreshPwsh @'
Remove-Module PSReadLine -ErrorAction Ignore
Register-ShellHook HistoryAdding -Name A { }
(Get-ShellEvent HistoryAdding).Status
'@
        $lines | Should -Be 'Unavailable'
    }
}
