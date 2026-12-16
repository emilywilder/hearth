# Hearth.Directories: named directories and short paths. The module is imported again for each
# test; removing it removes the drives it made.

BeforeAll {
    $script:Manifest = Join-Path $PSScriptRoot .. src Hearth Hearth.psd1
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
            ConvertTo-ShortPath (Join-Path $HOME x y) | Should -Be "~${Sep}x${Sep}y"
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

Describe 'Hearth named directories in a script' -Tag Integration {
    # In-process, Pester's own try/catch would catch the error as an exception
    It 'stops only the refused command, not the script that called it' {
        $script = Join-Path $TestDrive refused.ps1
        Set-Content $script "Import-Module '$script:Manifest'; Set-NamedDirectory 1x ~ -ErrorAction SilentlyContinue; Remove-NamedDirectory nosuch -ErrorAction SilentlyContinue; 'after'"
        & ([Environment]::ProcessPath) -NoProfile -NonInteractive -File $script | Should -Be 'after'
    }
}
