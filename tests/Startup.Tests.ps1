# Hearth.Startup. Unit tests choose the shell kind with -Interactive and -Login, because the test
# process may have PSReadLine loaded (Hooks.Tests does). The detection itself and the shell level,
# which counts once per process, are tested in fresh shells.

BeforeAll {
    $script:Manifest = Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath src, Hearth, Hearth.psd1
    $script:SavedShellLevel = $env:SHLVL

    # Writes a startup folder: Name -> file content
    function New-StartupFolder {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
            Justification = 'Test helper')]
        param([hashtable]$Files)
        $folder = Join-Path $TestDrive ([guid]::NewGuid())
        $null = New-Item -ItemType Directory $folder
        foreach ($name in $Files.Keys) { Set-Content -LiteralPath (Join-Path $folder "$name.ps1") $Files[$name] }
        $folder
    }

    # Every phase file logs its name to $global:StartupLog
    function New-LoggingFolder {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
            Justification = 'Test helper')]
        param([string[]]$Phases = @('All', 'Login', 'Interactive', 'Exit'))
        $files = @{}
        foreach ($phase in $Phases) { $files[$phase] = "`$global:StartupLog.Add('$phase')" }
        New-StartupFolder $files
    }

    # Runs a script in a fresh pwsh with Hearth imported; returns its output lines
    function Invoke-FreshPwsh([string]$Script, [string[]]$Switches = @()) {
        $command = "Import-Module '$script:Manifest'; $Script"
        @($null | & ([Environment]::ProcessPath) @Switches -NoProfile -NonInteractive -Command $command 2>&1 |
                ForEach-Object { "$_" })
    }
}

AfterAll {
    $env:SHLVL = $script:SavedShellLevel
}

Describe 'Hearth startup' -Tag Unit {
    BeforeEach {
        Import-Module $script:Manifest -Force
        $global:StartupLog = [Collections.Generic.List[string]]::new()
    }

    AfterEach {
        Remove-Module Hearth -Force -ErrorAction Ignore
        Remove-Variable StartupLog -Scope Global -ErrorAction Ignore
    }

    Context 'Which files run' {
        It 'runs <Expected> when interactive is <Interactive> and login is <Login>' -ForEach @(
            @{ Interactive = $true; Login = $true; Expected = 'All', 'Login', 'Interactive' }
            @{ Interactive = $false; Login = $true; Expected = 'All', 'Login' }
            @{ Interactive = $false; Login = $false; Expected = @('All') }
        ) {
            Invoke-ShellStartup (New-LoggingFolder) -Interactive $Interactive -Login $Login
            $global:StartupLog | Should -Be $Expected
        }

        It 'counts an interactive shell as a login shell' {
            Invoke-ShellStartup (New-LoggingFolder) -Interactive $true
            $global:StartupLog | Should -Be 'All', 'Login', 'Interactive'
        }

        It 'records each phase with its status' {
            Invoke-ShellStartup (New-LoggingFolder 'All', 'Exit') -Interactive $true
            $records = Get-ShellStartup
            $records.Phase | Should -Be 'All', 'Login', 'Interactive', 'Exit'
            $records.Status | Should -Be 'Ran', 'Missing', 'Missing', 'Registered'
            $records[0].Duration | Should -BeOfType [timespan]
            $records[1].Duration | Should -BeNullOrEmpty
            $records[0].PSObject.TypeNames[0] | Should -Be 'Hearth.StartupFile'
        }

        It 'records the phases a shell kind skips as Skipped' {
            Invoke-ShellStartup (New-LoggingFolder) -Interactive $false -Login $false
            (Get-ShellStartup).Status | Should -Be 'Ran', 'Skipped', 'Skipped', 'Skipped'
            (Get-ShellStartup)[0].Interactive | Should -BeFalse
        }

        It 'runs nothing with -WhatIf, and keeps the last run''s records' {
            $folder = New-LoggingFolder
            Invoke-ShellStartup $folder -Interactive $false -Login $false
            Invoke-ShellStartup $folder -Interactive $true -WhatIf
            $global:StartupLog | Should -Be @('All')
            (Get-ShellStartup).Status | Should -Be 'Ran', 'Skipped', 'Skipped', 'Skipped'
            Get-ShellHook -Event Exiting | Should -BeNullOrEmpty
        }
    }

    Context 'How files run' {
        It 'runs files in the caller''s scope' {
            $folder = New-StartupFolder @{ All = '$fromFile = 1; function Get-FromFile { 2 }' }
            Invoke-ShellStartup $folder -Interactive $false
            $fromFile | Should -Be 1
            Get-FromFile | Should -Be 2
            Remove-Item Function:Get-FromFile
        }

        It 'gives each file its own $PSScriptRoot and $PSCommandPath' {
            $folder = New-StartupFolder @{ All = '"$PSScriptRoot|$(Split-Path -Leaf $PSCommandPath)"' }
            Invoke-ShellStartup $folder -Interactive $false | Should -Be "$folder|All.ps1"
        }

        It 'passes output and errors through in order' {
            $folder = New-StartupFolder @{ All = "'one'; Write-Error 'two'; 'three'" }
            $out = Invoke-ShellStartup $folder -Interactive $false 2>&1
            $out | ForEach-Object { "$_" } | Should -Be 'one', 'two', 'three'
            $out[1] | Should -BeOfType [Management.Automation.ErrorRecord]
        }

        It 'reports a file stopped by an error and still runs the next one' {
            $folder = New-StartupFolder @{
                All         = "`$global:StartupLog.Add('All')`nthrow 'stop'`n`$global:StartupLog.Add('never')"
                Interactive = "`$global:StartupLog.Add('Interactive')"
            }
            $errors = Invoke-ShellStartup $folder -Interactive $true 2>&1
            $global:StartupLog | Should -Be 'All', 'Interactive'
            "$errors" | Should -Be 'All.ps1:2: stop'
            $errors.FullyQualifiedErrorId | Should -Match '^StartupFileFailed'
            $record = Get-ShellStartup | Select-Object -First 1
            $record.Status | Should -Be 'Failed'
            $record.Error.Exception.Message | Should -Be 'stop'
        }
    }

    Context 'Exit' {
        It 'registers Exit.ps1 as the Exiting hook named Exit, once' {
            $folder = New-LoggingFolder
            Invoke-ShellStartup $folder -Interactive $true
            Invoke-ShellStartup $folder -Interactive $true
            @(Get-ShellHook -Event Exiting).Name | Should -Be @('Exit')
        }

        It 'runs Exit.ps1 in the caller''s scope' {
            $folder = New-StartupFolder @{ All = '$fromAll = 5'; Exit = '$global:StartupLog.Add("exit $fromAll")' }
            Invoke-ShellStartup $folder -Interactive $true
            Invoke-ShellEvent Exiting
            $global:StartupLog | Should -Be 'exit 5'
        }

        It 'removes its Exit hook when the file is gone, and leaves a user''s hook of that name' {
            $folder = New-LoggingFolder
            Invoke-ShellStartup $folder -Interactive $true
            Remove-Item (Join-Path $folder Exit.ps1)
            Invoke-ShellStartup $folder -Interactive $true
            Get-ShellHook -Event Exiting | Should -BeNullOrEmpty

            Register-ShellHook Exiting -Name Exit { }
            Invoke-ShellStartup $folder -Interactive $true
            @(Get-ShellHook -Event Exiting).Name | Should -Be @('Exit')
        }

        It 'does not register Exit.ps1 in a shell that is not interactive' {
            Invoke-ShellStartup (New-LoggingFolder) -Interactive $false -Login $true
            Get-ShellHook -Event Exiting | Should -BeNullOrEmpty
        }
    }
}

Describe 'Hearth startup in a fresh shell' -Tag Integration {
    It 'detects <Name>' -ForEach @(
        @{ Name = 'a -Command shell'; Switches = @(); Expected = 'False|False' }
        @{ Name = '-Login as a login shell'; Switches = @('-Login'); Expected = 'False|True' }
        @{ Name = '-l as a login shell'; Switches = @('-l'); Expected = 'False|True' }
    ) {
        Invoke-FreshPwsh '"$(Test-InteractiveShell)|$(Test-LoginShell)"' $Switches | Should -Be $Expected
    }

    It 'adds one to SHLVL once per process, and a child shell adds its own' {
        $folder = New-StartupFolder @{ All = '"all sees $env:SHLVL"' }
        # The child's command, quoted for a single-quoted string in the parent's script
        $child = "Import-Module '$script:Manifest'; Invoke-ShellStartup '$folder' | Out-Null; `$env:SHLVL".Replace("'", "''")
        $lines = Invoke-FreshPwsh @"
`$env:SHLVL = 'nonsense'
Invoke-ShellStartup '$folder'
Invoke-ShellStartup '$folder' | Out-Null
"level `$env:SHLVL"
"child " + (& ([Environment]::ProcessPath) -NoProfile -NonInteractive -Command '$child')
"@
        $lines | Should -Be 'all sees 1', 'level 1', 'child 2'
    }

    It 'runs Exit.ps1 when the shell exits' {
        $folder = New-StartupFolder @{ Exit = '[Console]::WriteLine("exit ran")' }
        $lines = Invoke-FreshPwsh "Invoke-ShellStartup '$folder' -Interactive `$true; 'end'"
        $lines | Should -Be 'end', 'exit ran'
    }
}
