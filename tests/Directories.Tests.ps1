# Hearth.Directories: named directories and short paths. The module is imported again for each
# test; removing it removes the drives it made.

BeforeAll {
    $script:Manifest = Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath src, Hearth, Hearth.psd1
    $script:Sep = [IO.Path]::DirectorySeparatorChar

    function Get-TestDir([string]$Name) {
        $path = Join-Path $TestDrive $Name
        $null = New-Item -ItemType Directory -Force $path
        (Resolve-Path -LiteralPath $path).ProviderPath
    }
}

Describe 'Hearth named directories' -Tag Unit {
    BeforeEach {
        Import-Module $script:Manifest -Force
        $start = Get-Location
        $proj = Get-TestDir proj
        $src = Get-TestDir proj/hearth/src
        $other = Get-TestDir other
    }

    AfterEach {
        Set-Location $start
        Remove-Module Hearth -Force -ErrorAction Ignore
        Remove-PSDrive hearthtest, ht2 -Scope Global -Force -ErrorAction Ignore
    }

    Context 'Set-NamedDirectory' {
        It 'makes a drive you can change to' {
            Set-NamedDirectory hearthtest $proj
            Set-Location hearthtest:/hearth
            (Get-Location).ProviderPath | Should -Be (Join-Path $proj hearth)
            (Get-NamedDirectory hearthtest).Path | Should -Be $proj
        }

        It 'resolves relative paths and ~' {
            Set-Location $TestDrive
            Set-NamedDirectory hearthtest ./proj
            (Get-NamedDirectory hearthtest).Path | Should -Be $proj
            Set-NamedDirectory ht2 ~
            (Get-NamedDirectory ht2).Path | Should -Be ([IO.Path]::TrimEndingDirectorySeparator($HOME))
        }

        It 'changes nothing when run again' {
            Set-NamedDirectory hearthtest $proj
            $drive = Get-PSDrive hearthtest
            Set-NamedDirectory hearthtest $proj
            [object]::ReferenceEquals((Get-PSDrive hearthtest), $drive) | Should -BeTrue
        }

        It 'points a name at another directory' {
            Set-NamedDirectory hearthtest $proj
            Set-NamedDirectory hearthtest $other
            (Get-PSDrive hearthtest).Root | Should -Be $other
            (Get-NamedDirectory hearthtest).Path | Should -Be $other
        }

        It 'moves a location on the drive to the real path when the name is repointed' {
            Set-NamedDirectory hearthtest $proj
            Set-Location hearthtest:/hearth
            Set-NamedDirectory hearthtest $other
            (Get-Location).Path | Should -Be (Join-Path $proj hearth)
        }

        It 'refuses <Case>, and goes on' -TestCases @(
            @{ Case = 'a missing directory'; Name = 'hearthtest'; Target = 'missing'; Id = 'NamedDirectoryNotDirectory' }
            @{ Case = 'a file'; Name = 'hearthtest'; Target = 'afile'; Id = 'NamedDirectoryNotDirectory' }
            @{ Case = 'a name that starts with a digit'; Name = '1x'; Target = 'proj'; Id = 'NamedDirectoryBadName' }
            @{ Case = 'a name with a colon'; Name = 'a:b'; Target = 'proj'; Id = 'NamedDirectoryBadName' }
            @{ Case = 'a drive it didn''t make'; Name = 'Env'; Target = 'proj'; Id = 'NamedDirectoryDriveExists' }
        ) {
            $null = New-Item -ItemType File -Force (Join-Path $TestDrive afile)
            Set-NamedDirectory $Name (Join-Path $TestDrive $Target) -ErrorVariable err -ErrorAction SilentlyContinue
            $err.FullyQualifiedErrorId | Should -BeLike "$Id,*"
            Get-NamedDirectory | Should -BeNullOrEmpty
        }

        It 'refuses a path outside the file system' {
            Set-NamedDirectory hearthtest Env:/ -ErrorVariable err -ErrorAction SilentlyContinue
            $err.FullyQualifiedErrorId | Should -BeLike 'PathNotResolved,*'
        }

        It 'changes nothing with -WhatIf' {
            Set-NamedDirectory hearthtest $proj -WhatIf
            Get-PSDrive hearthtest -ErrorAction Ignore | Should -BeNullOrEmpty
        }
    }

    Context 'Get-NamedDirectory and Remove-NamedDirectory' {
        BeforeEach {
            Set-NamedDirectory hearthtest $proj
            Set-NamedDirectory ht2 $other
        }

        It 'lists by name, with wildcards' {
            $all = Get-NamedDirectory
            $all.Name | Should -Be 'hearthtest', 'ht2'
            $all[0].PSTypeNames | Should -Contain 'Hearth.NamedDirectory'
            (Get-NamedDirectory h*t*).Name | Should -Be 'hearthtest', 'ht2'
            (Get-NamedDirectory hearth*).Name | Should -Be 'hearthtest'
            Get-NamedDirectory x* | Should -BeNullOrEmpty
        }

        It 'reports an unknown name' {
            Get-NamedDirectory nosuch -ErrorVariable err -ErrorAction SilentlyContinue
            $err.FullyQualifiedErrorId | Should -BeLike 'NamedDirectoryNotFound,*'
        }

        It 'removes names and drives, and goes on past an unknown one' {
            Remove-NamedDirectory nosuch, hearthtest -ErrorVariable err -ErrorAction SilentlyContinue
            $err | Should -HaveCount 1
            Get-PSDrive hearthtest -ErrorAction Ignore | Should -BeNullOrEmpty
            (Get-NamedDirectory).Name | Should -Be 'ht2'
        }

        It 'removes from the pipeline' {
            Get-NamedDirectory | Remove-NamedDirectory
            Get-NamedDirectory | Should -BeNullOrEmpty
        }

        It 'moves a location on the drive to the real path' {
            Set-Location hearthtest:/hearth
            Remove-NamedDirectory hearthtest
            (Get-Location).Path | Should -Be (Join-Path $proj hearth)
        }

        It 'changes nothing with -WhatIf' {
            Remove-NamedDirectory hearthtest -WhatIf
            Get-PSDrive hearthtest | Should -Not -BeNullOrEmpty
        }

        It 'removes its drives with the module' {
            Remove-Module Hearth
            Get-PSDrive hearthtest, ht2 -ErrorAction Ignore | Should -BeNullOrEmpty
        }
    }

    Context 'ConvertTo-ShortPath' {
        It 'shows $HOME as ~' {
            ConvertTo-ShortPath $HOME | Should -Be '~'
            ConvertTo-ShortPath (Join-Path -Path $HOME -ChildPath x -AdditionalChildPath y) | Should -Be "~${Sep}x${Sep}y"
        }

        It 'shows a named directory as name:' {
            Set-NamedDirectory hearthtest $proj
            ConvertTo-ShortPath $proj | Should -Be "hearthtest:$Sep"
            ConvertTo-ShortPath $src | Should -Be "hearthtest:${Sep}hearth${Sep}src"
        }

        It 'takes the shortest of the names' {
            Set-NamedDirectory hearthtest $proj
            Set-NamedDirectory ht2 (Join-Path $proj hearth)
            ConvertTo-ShortPath $src | Should -Be "ht2:${Sep}src"
        }

        It 'keeps a path no shorter form fits' {
            Set-NamedDirectory hearthtest $src
            ConvertTo-ShortPath $proj | Should -Not -BeLike 'hearthtest:*'
        }

        It 'doesn''t take a sibling with the same start for a subdirectory' {
            Set-NamedDirectory hearthtest $proj
            $sibling = Get-TestDir projx
            ConvertTo-ShortPath $sibling | Should -Not -BeLike 'hearthtest:*'
        }

        It 'leaves paths that aren''t full file system paths alone' {
            ConvertTo-ShortPath Env:/ | Should -Be 'Env:/'
            ConvertTo-ShortPath relative/x | Should -Be 'relative/x'
        }

        It 'uses the current location without -Path' {
            Set-NamedDirectory hearthtest $proj
            Set-Location $src
            ConvertTo-ShortPath | Should -Be "hearthtest:${Sep}hearth${Sep}src"
            Set-Location Env:/
            ConvertTo-ShortPath | Should -Be (Get-Location).Path
        }

        It 'takes strings and items from the pipeline' {
            Set-NamedDirectory hearthtest $proj
            $src | ConvertTo-ShortPath | Should -Be "hearthtest:${Sep}hearth${Sep}src"
            Get-Item $src | ConvertTo-ShortPath | Should -Be "hearthtest:${Sep}hearth${Sep}src"
        }

        It 'compares case as the platform does' {
            Set-NamedDirectory hearthtest $proj
            $upper = $src.ToUpperInvariant()
            if ($IsWindows) {
                ConvertTo-ShortPath $upper | Should -Be "hearthtest:${Sep}HEARTH${Sep}SRC"
            } else {
                ConvertTo-ShortPath $upper | Should -Not -BeLike 'hearthtest:*'
            }
        }
    }
}

Describe 'Hearth directory stack' -Tag Unit {
    BeforeAll {
        # a prompt: the stack records at Prompting
        function Step { Invoke-ShellEvent Prompting }
        function Get-StackPath { @(Get-DirectoryStack).Path }
    }

    BeforeEach {
        Import-Module $script:Manifest -Force
        $start = Get-Location
        $a = Get-TestDir a
        $b = Get-TestDir b
        $c = Get-TestDir c
        Set-Location $a
    }

    AfterEach {
        Set-Location $start
        Remove-Module Hearth -Force -ErrorAction Ignore
        Remove-PSDrive hearthtest -Scope Global -Force -ErrorAction Ignore
    }

    Context 'Recording' {
        It 'records nothing until enabled' {
            Get-ShellHook -Event Prompting | Should -BeNullOrEmpty
            Set-Location $b; Step
            Get-StackPath | Should -Be @($b)
        }

        It 'registers a Prompting hook and records the current location' {
            Enable-DirectoryStack 3>$null
            (Get-ShellHook DirectoryStack).Event | Should -Be Prompting
            Set-Location $b
            Get-StackPath | Should -Be @($b, $a)
        }

        It 'keeps each directory once, most recent first' {
            Enable-DirectoryStack 3>$null
            Set-Location $b; Step
            Set-Location $c; Step
            Set-Location $a; Step
            Get-StackPath | Should -Be @($a, $c, $b)
            (Get-DirectoryStack).Index | Should -Be @(0, 1, 2)
        }

        It 'records only the directory a prompt was shown in' {
            Enable-DirectoryStack 3>$null
            Set-Location $b; Set-Location $c; Step
            Get-StackPath | Should -Be @($c, $a)
        }

        It 'treats a trailing separator and a named drive as the same directory' {
            Enable-DirectoryStack 3>$null
            Set-NamedDirectory hearthtest $b
            Set-Location "$b$script:Sep"; Step
            Set-Location hearthtest:\; Step
            Set-Location $a; Step
            Get-StackPath | Should -Be @($a, $b)
            (Get-DirectoryStack 1).ShortPath | Should -Be "hearthtest:$script:Sep"
        }

        It 'ignores case and / on Windows' -Skip:(-not $IsWindows) {
            Enable-DirectoryStack 3>$null
            Set-Location $b; Step
            Set-Location ($a.ToUpperInvariant().Replace('\', '/')); Step
            @(Get-DirectoryStack).Count | Should -Be 2
        }

        It 'keeps at most -Size entries, and running Enable again changes the size' {
            Enable-DirectoryStack -Size 2 3>$null
            Set-Location $b; Step
            Set-Location $c; Step
            Get-StackPath | Should -Be @($c, $b)
            Enable-DirectoryStack -Size 1 3>$null
            Get-StackPath | Should -Be @($c)
            (Get-ShellHook DirectoryStack).Count | Should -Be 1
        }

        It 'records only file system locations' {
            Enable-DirectoryStack 3>$null
            Set-Location Function:\; Step
            Set-Location $b; Step
            Get-StackPath | Should -Be @($b, $a)
        }

        It 'drops directories that no longer exist' {
            Enable-DirectoryStack 3>$null
            Set-Location $c; Step
            Set-Location $b; Step
            Remove-Item $c
            Get-StackPath | Should -Be @($b, $a)
        }

        It 'stops recording when disabled and keeps the entries' {
            Enable-DirectoryStack 3>$null
            Set-Location $b; Step
            Disable-DirectoryStack
            Get-ShellHook DirectoryStack -ErrorAction Ignore | Should -BeNullOrEmpty
            Set-Location $c; Step
            Set-Location $a; Step
            Get-StackPath | Should -Be @($a, $b)
        }

        It 'unregisters the hook on Remove-Module without errors' {
            Enable-DirectoryStack 3>$null
            $errors = $Error.Count
            Remove-Module Hearth
            $Error.Count | Should -Be $errors
        }
    }

    Context 'The prompt check' {
        BeforeEach { $savedPrompt = (Get-Item Function:\prompt -ErrorAction Ignore).ScriptBlock }
        AfterEach { if ($savedPrompt) { Set-Item Function:\global:prompt -Value $savedPrompt } }

        It 'warns when the prompt function does not run Prompting' {
            Set-Item Function:\global:prompt -Value { 'x> ' }
            Enable-DirectoryStack -WarningVariable warnings 3>$null
            $warnings | Should -HaveCount 1
            "$warnings" | Should -BeLike '*Invoke-ShellEvent Prompting*'
        }

        It 'does not warn with <Name>' -ForEach @(
            @{ Name = 'the Hearth prompt'; Setup = { Enable-Prompt } }
            @{ Name = 'a prompt that calls Invoke-ShellEvent'; Setup = { Set-Item Function:\global:prompt -Value { Invoke-ShellEvent Prompting; 'x> ' } } }
            @{ Name = 'Prompting already run'; Setup = { Set-Item Function:\global:prompt -Value { 'x> ' }; Invoke-ShellEvent Prompting } }
        ) {
            & $Setup
            Enable-DirectoryStack -WarningVariable warnings 3>$null
            $warnings | Should -BeNullOrEmpty
            Disable-Prompt
        }
    }

    Context 'Get-DirectoryStack' {
        BeforeEach {
            Enable-DirectoryStack 3>$null
            Set-Location $b; Step
            Set-Location $c; Step
        }

        It 'returns entries with Index, Path and ShortPath' {
            $entry = Get-DirectoryStack 1
            $entry.PSTypeNames[0] | Should -Be 'Hearth.DirectoryStackEntry'
            $entry.Index | Should -Be 1
            $entry.Path | Should -Be $b
            $entry.ShortPath | Should -Be (ConvertTo-ShortPath $b)
        }

        It 'shows Index and the short path, headed Path' {
            Set-NamedDirectory hearthtest $TestDrive
            $text = Get-DirectoryStack | Out-String
            $text | Should -Match '(?m)^Index Path'
            $text | Should -Match ([regex]::Escape("hearthtest:$($script:Sep)b"))
        }

        It 'writes an error for an index past the end and returns the others' {
            $entries = Get-DirectoryStack 2, 5, 0 -ErrorVariable errors -ErrorAction SilentlyContinue
            $entries.Path | Should -Be @($a, $c)
            $errors | Should -HaveCount 1
            $errors[0].FullyQualifiedErrorId | Should -BeLike 'DirectoryStackIndexNotFound*'
        }

        It 'pipes Path to Set-Location' {
            Get-DirectoryStack | Where-Object Path -like '*b' | Set-Location
            (Get-Location).ProviderPath | Should -Be $b
        }
    }

    Context 'Switch-Location' {
        BeforeEach {
            Enable-DirectoryStack 3>$null
            Set-Location $b; Step
            Set-Location $c; Step
        }

        It 'goes back and forth with the default index' {
            Switch-Location; Step
            (Get-Location).ProviderPath | Should -Be $b
            Switch-Location; Step
            (Get-Location).ProviderPath | Should -Be $c
        }

        It 'goes to an entry and puts it on top at the next prompt' {
            Switch-Location 2; Step
            (Get-Location).ProviderPath | Should -Be $a
            Get-StackPath | Should -Be @($a, $c, $b)
        }

        It 'stays with 0' {
            Switch-Location 0
            (Get-Location).ProviderPath | Should -Be $c
        }

        It 'writes an error for an index past the end' {
            Switch-Location 3 -ErrorVariable errors -ErrorAction SilentlyContinue
            $errors[0].FullyQualifiedErrorId | Should -BeLike 'DirectoryStackIndexNotFound*'
            (Get-Location).ProviderPath | Should -Be $c
        }

        It 'takes Index from the pipeline' {
            Get-DirectoryStack 2 | Switch-Location
            (Get-Location).ProviderPath | Should -Be $a
        }

        It 'runs LocationChanged hooks' {
            Register-ShellHook LocationChanged -Name Seen { $global:SeenLocation = "$($_.NewPath)" }
            try {
                Switch-Location
                $global:SeenLocation | Should -Be $b
            } finally {
                Remove-Variable SeenLocation -Scope Global -ErrorAction Ignore
            }
        }
    }

    Context 'Clear-DirectoryStack' {
        BeforeEach {
            Enable-DirectoryStack 3>$null
            Set-Location $b; Step
        }

        It 'keeps only the current location' {
            Clear-DirectoryStack
            Get-StackPath | Should -Be @($b)
            Set-Location $c; Step
            Get-StackPath | Should -Be @($c, $b)
        }

        It 'changes nothing with -WhatIf' {
            Clear-DirectoryStack -WhatIf
            Get-StackPath | Should -Be @($b, $a)
        }
    }
}

Describe 'Hearth named directories in a script' -Tag Integration {
    # In-process, Pester's own try/catch would catch the error as an exception
    It 'stops only the refused command, not the script that called it' {
        $script = Join-Path $TestDrive refused.ps1
        Set-Content $script "Import-Module '$script:Manifest'; Set-NamedDirectory 1x ~ -ErrorAction SilentlyContinue; Remove-NamedDirectory nosuch -ErrorAction SilentlyContinue; 'after'"
        & ([Environment]::ProcessPath) -NoProfile -NonInteractive -File $script | Should -Be 'after'
    }
}
