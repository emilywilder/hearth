# Hearth.Paths. Unit tests work on a throwaway variable, so PATH is left alone; the module is
# imported again for each test, which starts its state afresh. A child shell is tested on PATH.

BeforeAll {
    $script:Manifest = Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath src, Hearth, Hearth.psd1
    $script:Separator = [IO.Path]::PathSeparator

    # A directory in the test drive, made unless -Missing
    function Get-TestDir([string]$Name, [switch]$Missing) {
        $path = Join-Path $TestDrive $Name
        if (-not $Missing) { $null = New-Item -ItemType Directory -Force $path }
        $path
    }

    function Set-TestValue {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
            Justification = 'Test helper')]
        param([string[]]$Entries)
        $env:HEARTH_TEST_PATH = $Entries -join $script:Separator
    }
    function Get-TestValue { @($env:HEARTH_TEST_PATH -split [regex]::Escape($script:Separator) | Where-Object { $_ }) }
}

Describe 'Hearth paths' -Tag Unit {
    BeforeEach {
        Import-Module $script:Manifest -Force
        $PSDefaultParameterValues = @{ '*-Path*:Variable' = 'HEARTH_TEST_PATH' }
        $a = Get-TestDir a; $b = Get-TestDir b; $sys1 = Get-TestDir sys1; $sys2 = Get-TestDir sys2
        $tool = Get-TestDir tool
        Set-TestValue $sys1, $sys2
    }

    AfterEach {
        Remove-Module Hearth -Force -ErrorAction Ignore
        Remove-Item Env:HEARTH_TEST_PATH -ErrorAction Ignore
    }

    Context 'Reading' {
        It 'puts what the variable holds in Default, and marks repeats' {
            Set-TestValue $sys1, $sys2, $sys1, '', (Join-Path $TestDrive missing)
            $entries = Get-PathEntry
            $entries.Group | Should -Be 'Default', 'Default', 'Default', 'Default'
            $entries.Status | Should -Be 'Present', 'Present', 'Duplicate', 'Missing'
            $entries.Index | Should -Be 0, 1, 2, 3
        }

        It 'counts a trailing separator as the same entry' {
            Set-TestValue $sys1, ($sys1 + [IO.Path]::DirectorySeparatorChar)
            (Get-PathEntry).Status | Should -Be 'Present', 'Duplicate'
        }

        It 'counts entries that differ by case as the same only on Windows' {
            Set-TestValue $sys1, $sys1.ToUpperInvariant()
            if ($IsWindows) { (Get-PathEntry)[1].Status | Should -Be 'Duplicate' }
            else { (Get-PathEntry)[1].Status | Should -Not -Be 'Duplicate' }
        }

        It 'shows the built-in groups, Added first and Default last' {
            (Get-PathGroup).Name | Should -Be 'Added', 'Default'
        }

        It 'changes nothing' {
            Set-TestValue $sys1, $sys1
            $null = Get-PathEntry; $null = Get-PathGroup
            Get-TestValue | Should -Be $sys1, $sys1
        }
    }

    Context 'Groups' {
        It 'makes a group before Default and claims its entries' {
            Set-PathGroup User $a, $sys2
            Get-TestValue | Should -Be $a, $sys2, $sys1
            (Get-PathGroup).Name | Should -Be 'Added', 'User', 'Default'
        }

        It 'changes nothing when run again, and warns about nothing' {
            Set-PathGroup User $a, $b
            $before = $env:HEARTH_TEST_PATH
            Set-PathGroup User $a, $b -WarningVariable warnings
            $env:HEARTH_TEST_PATH | Should -BeExactly $before
            $warnings | Should -BeNullOrEmpty
        }

        It 'replaces the entries, and drops the ones left out' {
            Set-PathGroup User $a, $b
            Set-PathGroup User $b
            Get-TestValue | Should -Be $b, $sys1, $sys2
        }

        It 'keeps the entries without -Path, and places the group with <Where>' -ForEach @(
            @{ Where = 'Before'; Expected = 'Added', 'Dev', 'User', 'Default' }
            @{ Where = 'After'; Expected = 'Added', 'User', 'Default', 'Dev' }
        ) {
            Set-PathGroup User $a
            Set-PathGroup Dev $b
            $anchor = $Where -eq 'Before' ? 'User' : 'Default'
            $splat = @{ $Where = $anchor }
            Set-PathGroup Dev @splat
            (Get-PathGroup).Name | Should -Be $Expected
            (Get-PathGroup Dev).Path | Should -Be $b
        }

        It 'moves a group, built-ins included' {
            Set-PathGroup User $a
            Move-PathGroup Default -Before User
            Get-TestValue | Should -Be $sys1, $sys2, $a
        }

        It 'removes a group with its entries' {
            Set-PathGroup User $a, $b
            Remove-PathGroup User
            Get-TestValue | Should -Be $sys1, $sys2
        }

        It 'refuses <Command>' -ForEach @(
            @{ Command = 'Remove-PathGroup Default'; Script = { Remove-PathGroup Default -ErrorAction Stop } }
            @{ Command = 'Remove-PathGroup Added'; Script = { Remove-PathGroup Added -ErrorAction Stop } }
            @{ Command = 'Set-PathGroup Added'; Script = { Set-PathGroup Added $a } }
            @{ Command = 'Add-PathEntry -Group Added'; Script = { Add-PathEntry $a -Group Added } }
            @{ Command = 'an unknown -Before'; Script = { Set-PathGroup User $a -Before Nope } }
            @{ Command = 'Move-PathGroup of an unknown group'; Script = { Move-PathGroup Nope -Before Default } }
            @{ Command = 'a group placed next to itself'; Script = { Set-PathGroup User $a -After User } }
        ) {
            { & $Script } | Should -Throw
            Get-TestValue | Should -Be $sys1, $sys2
        }
    }

    Context 'Entries' {
        It 'reports one error for a path outside the file system, and adds the others' {
            Add-PathEntry Env:/, $a -ErrorVariable err -ErrorAction SilentlyContinue
            $err | Should -HaveCount 1
            $err[0].FullyQualifiedErrorId | Should -BeLike 'PathNotResolved,*'
            Get-TestValue | Should -Be $sys1, $sys2, $a
        }

        It 'adds to the end of Default without -Group' {
            Add-PathEntry $a
            Get-TestValue | Should -Be $sys1, $sys2, $a
        }

        It 'adds to the start of a group with -First, in the order given' {
            Set-PathGroup User $a
            Add-PathEntry $b, $tool -Group User -First
            (Get-PathGroup User).Path | Should -Be $b, $tool, $a
        }

        It 'moves an entry that is already there instead of repeating it' {
            Add-PathEntry $sys2 -Group User
            Get-TestValue | Should -Be $sys2, $sys1
        }

        It 'resolves ~ and relative paths' {
            Push-Location $TestDrive
            try { Add-PathEntry ./a, '~' -Group User } finally { Pop-Location }
            (Get-PathGroup User).Path | Should -Be $a, $HOME
        }

        It 'warns about a missing directory in Add-PathEntry only, and adds it anyway' {
            $missing = Get-TestDir nothere -Missing
            Add-PathEntry $missing -Group Dev -WarningVariable addWarnings -WarningAction SilentlyContinue
            Set-PathGroup User $missing -WarningVariable setWarnings
            $addWarnings | Should -HaveCount 1
            "$addWarnings" | Should -BeLike "*nothere' doesn't exist*"
            $setWarnings | Should -BeNullOrEmpty
            (Get-PathEntry User).Status | Should -Be 'Missing'
        }

        It 'removes entries, and an unknown one is an error that does not stop the others' {
            Remove-PathEntry (Get-TestDir nothere -Missing), $sys1 -ErrorVariable errors -ErrorAction SilentlyContinue
            $errors | Should -HaveCount 1
            $errors[0].FullyQualifiedErrorId | Should -BeLike 'PathEntryNotFound*'
            Get-TestValue | Should -Be $sys2
        }

        It 'removes the entries piped from Get-PathEntry' {
            Set-TestValue $sys1, (Get-TestDir gone -Missing), $sys2
            Get-PathEntry | Where-Object Status -eq Missing | Remove-PathEntry
            Get-TestValue | Should -Be $sys1, $sys2
        }

        It 'removes only the later copies with -Duplicate' {
            Set-TestValue $sys1, $sys2, $sys1
            Remove-PathEntry -Duplicate
            Get-TestValue | Should -Be $sys1, $sys2
        }

        It 'moves an entry to another group, keeping how it is written' {
            $written = $sys1 + [IO.Path]::DirectorySeparatorChar
            Set-TestValue $written, $sys2
            Move-PathEntry $sys1 -Group User
            (Get-PathGroup User).Path | Should -Be $written
        }

        It 'returns the changed entries with -PassThru' {
            $result = Add-PathEntry $a -Group User -PassThru
            $result.PSObject.TypeNames | Should -Contain 'Hearth.PathEntry'
            $result.Path | Should -Be $a
            $result.Group | Should -Be 'User'
        }
    }

    Context 'Changes made outside Paths' {
        It 'puts an entry another tool added in Added, first, with one warning' {
            Set-PathGroup User $a
            Set-TestValue (@($tool) + (Get-TestValue))
            (Get-PathEntry)[0].Group | Should -Be 'Added'
            Add-PathEntry $b -Group User -WarningVariable first -WarningAction SilentlyContinue
            Add-PathEntry $b -Group User -WarningVariable second -WarningAction SilentlyContinue
            Get-TestValue | Should -Be $tool, $a, $b, $sys1, $sys2
            $first | Should -HaveCount 1
            "$first" | Should -BeLike "*was added outside Paths*Move-PathEntry*-Variable HEARTH_TEST_PATH*"
            $second | Should -BeNullOrEmpty
        }

        It 'drops an added entry silently when the tool removes it' {
            Set-PathGroup User $a
            Set-TestValue (@($tool) + (Get-TestValue))
            Add-PathEntry $b -Group User -WarningAction SilentlyContinue
            Set-TestValue (Get-TestValue | Where-Object { $_ -ne $tool })
            Add-PathEntry $b -Group User -WarningVariable warnings
            $warnings | Should -BeNullOrEmpty
            Get-TestValue | Should -Not -Contain $tool
        }

        It 'puts back an entry of a group that another tool removed, with a warning' {
            Set-PathGroup User $a, $b
            Set-TestValue (Get-TestValue | Where-Object { $_ -ne $a })
            Add-PathEntry $tool -Group Dev -WarningVariable warnings -WarningAction SilentlyContinue
            Get-TestValue | Should -Contain $a
            "$warnings" | Should -BeLike '*was removed outside Paths and is put back*'
        }

        It 'does not put back an entry removed with Remove-PathEntry' {
            Set-PathGroup User $a, $b
            Remove-PathEntry $a
            Add-PathEntry $tool -Group Dev -WarningVariable warnings -WarningAction SilentlyContinue
            Get-TestValue | Should -Not -Contain $a
            $warnings | Should -BeNullOrEmpty
        }

        It 'stops warning once the entry has a group' {
            Set-TestValue (@($tool) + (Get-TestValue))
            $null = Get-PathEntry
            Set-TestValue (@($b) + (Get-TestValue))
            Move-PathEntry $b -Group Tools -WarningVariable warnings
            $warnings | Should -BeNullOrEmpty
            (Get-PathGroup Tools).Path | Should -Be $b
        }
    }

    Context '-WhatIf' {
        It 'changes nothing and warns about nothing' {
            Set-PathGroup User $a
            Set-TestValue (@($tool) + (Get-TestValue))
            $before = $env:HEARTH_TEST_PATH
            Add-PathEntry $b -Group Dev -WhatIf -WarningVariable warnings
            Set-PathGroup User $b -WhatIf
            Remove-PathGroup User -WhatIf
            Move-PathGroup Default -Before User -WhatIf
            Remove-PathEntry $a -WhatIf
            $env:HEARTH_TEST_PATH | Should -BeExactly $before
            $warnings | Should -BeNullOrEmpty
            (Get-PathGroup).Name | Should -Be 'Added', 'User', 'Default'
        }
    }
}

Describe 'Hearth paths in a child shell' -Tag Integration {
    # In-process, Pester's own try/catch would catch the error as an exception
    It 'stops only the refused command, not the script that called it' {
        $script = Join-Path $TestDrive refused.ps1
        Set-Content $script "Import-Module '$script:Manifest'; Set-PathGroup Added ~ 2>`$null; 'after'"
        & ([Environment]::ProcessPath) -NoProfile -NonInteractive -File $script | Should -Be 'after'
    }

    It 'gives the child the same PATH when its startup sets the same groups' {
        # The same startup line in both shells; the parent runs the child after it
        $setup = "Import-Module '$script:Manifest'; Set-PathGroup User '$(Join-Path $TestDrive a)', '$(Join-Path $TestDrive b)'"
        $child = Join-Path $TestDrive child.ps1
        Set-Content $child "$setup; `$env:PATH"
        $parent = Join-Path $TestDrive parent.ps1
        Set-Content $parent "$setup; `$env:PATH; & ([Environment]::ProcessPath) -NoProfile -NonInteractive -File '$child'"
        $lines = @(& ([Environment]::ProcessPath) -NoProfile -NonInteractive -File $parent)
        $lines | Should -HaveCount 2
        $lines[1] | Should -BeExactly $lines[0]
        $lines[0] | Should -BeLike "$(Join-Path $TestDrive a)$([IO.Path]::PathSeparator)*"
    }
}
