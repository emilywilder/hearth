# Hearth.Repository. Uses real git in throwaway repositories, with your git config kept out
# (GIT_CONFIG_GLOBAL is an empty file). Roots are compared by their last part: git gives the real
# path, which differs from TestDrive's on macOS (/private/var) and with 8.3 names on Windows.

BeforeAll {
    $script:Manifest = Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath src, Hearth, Hearth.psd1
    Import-Module $script:Manifest -Force

    $script:SavedEnv = @{}
    $config = Join-Path $TestDrive gitconfig
    New-Item -ItemType File $config | Out-Null
    $vars = @{
        GIT_CONFIG_GLOBAL = $config; GIT_CONFIG_NOSYSTEM = '1'
        GIT_AUTHOR_NAME = 'Test'; GIT_AUTHOR_EMAIL = 'test@example.com'
        GIT_COMMITTER_NAME = 'Test'; GIT_COMMITTER_EMAIL = 'test@example.com'
    }
    foreach ($name in $vars.Keys) {
        $script:SavedEnv[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name, $vars[$name])
    }

    # A new repository with one commit on main, in a new folder under TestDrive
    function New-TestRepository {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
            Justification = 'Test helper')]
        param([string]$Name)
        $path = Join-Path $TestDrive $Name
        if (Test-Path $path) { throw "test repository '$Name' exists already" }
        git init -q -b main $path | Out-Null
        git -C $path commit -q --allow-empty -m base | Out-Null
        $path
    }
}

AfterAll {
    foreach ($name in $script:SavedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $script:SavedEnv[$name]) }
    Remove-Module Hearth -Force -ErrorAction Ignore
}

Describe 'Hearth repository info' -Tag Integration {
    BeforeEach { Push-Location $TestDrive }
    AfterEach { Pop-Location }

    Context 'Where it answers' {
        It 'returns nothing, and no error, outside a repository' {
            $before = $Error.Count
            Get-Repository | Should -BeNullOrEmpty
            $Error.Count | Should -Be $before
        }

        It 'describes the repository the current location is in' {
            $path = New-TestRepository here
            Set-Location $path
            $repo = Get-Repository
            $repo.PSTypeNames[0] | Should -Be 'Hearth.Repository'
            $repo.Vcs | Should -Be 'git'
            $repo.Name | Should -Be 'here'
            $repo.Root | Should -BeLike '*here'
            $repo.RelativePath | Should -Be '.'
            $repo.GitDir | Should -Be (Join-Path $repo.Root .git)
            $repo.Branch | Should -Be 'main'
            $repo.Detached | Should -BeFalse
            $repo.Commit | Should -Be (git rev-parse HEAD)
            $repo.Action | Should -Be ([Hearth.RepositoryAction]::None)
            "$repo" | Should -Be 'main'
        }

        It 'gives the path below the root with the platform separator' {
            $path = New-TestRepository below
            New-Item -ItemType Directory (Join-Path -Path $path -ChildPath a -AdditionalChildPath b) | Out-Null
            (Get-Repository (Join-Path -Path $path -ChildPath a -AdditionalChildPath b)).RelativePath | Should -Be (Join-Path a b)
        }

        It 'takes a file, a relative path and the pipeline' {
            $path = New-TestRepository piped
            'x' | Set-Content (Join-Path $path f.txt)
            (Get-Repository (Join-Path $path f.txt)).Name | Should -Be 'piped'
            (Get-Repository piped).Name | Should -Be 'piped'
            (Get-Item $path | Get-Repository).Name | Should -Be 'piped'
            ($path | Get-Repository).Name | Should -Be 'piped'
        }

        It 'returns nothing in .git, in a bare repository and outside the file system' {
            $path = New-TestRepository quiet
            git init -q --bare (Join-Path $TestDrive bare.git)
            Get-Repository (Join-Path $path .git) | Should -BeNullOrEmpty
            Get-Repository (Join-Path $TestDrive bare.git) | Should -BeNullOrEmpty
            Get-Repository Function:\ | Should -BeNullOrEmpty
        }

        It 'writes an error for a path that does not exist' {
            Get-Repository nosuch -ErrorVariable err -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
            $err.Count | Should -Be 1
            $err[0].FullyQualifiedErrorId | Should -BeLike 'PathNotFound*'
            $err[0].Exception | Should -BeOfType ([Management.Automation.ItemNotFoundException])
        }

        It 'finds a worktree, whose .git is a file' {
            $path = New-TestRepository main-tree
            git -C $path worktree add -q (Join-Path $TestDrive linked) 2>$null
            $repo = Get-Repository (Join-Path $TestDrive linked)
            $repo.Name | Should -Be 'linked'
            $repo.Branch | Should -Be 'linked'
        }
    }

    Context 'HEAD' {
        It 'shows the commit when detached' {
            $path = New-TestRepository detached
            git -C $path checkout -q --detach
            $repo = Get-Repository $path
            $repo.Branch | Should -BeNullOrEmpty
            $repo.Detached | Should -BeTrue
            "$repo" | Should -Be $repo.Commit.Substring(0, 7)
        }

        It 'has the branch and no commit on a branch with no commits yet' {
            $path = Join-Path $TestDrive unborn
            git init -q -b start $path
            $repo = Get-Repository $path
            $repo.Branch | Should -Be 'start'
            $repo.Commit | Should -BeNullOrEmpty
            "$repo" | Should -Be 'start'
        }

        It 'reads non-ASCII branch names as UTF-8' {
            $path = New-TestRepository utf8
            git -C $path checkout -q -b 'zweig-ü-枝'
            (Get-Repository $path).Branch | Should -Be 'zweig-ü-枝'
        }
    }

    Context 'Action' {
        BeforeEach {
            $script:Path = New-TestRepository "action-$([guid]::NewGuid().ToString('n').Substring(0, 8))"
            'base' | Set-Content (Join-Path $Path a.txt)
            git -C $Path add a.txt; git -C $Path commit -qm a
            git -C $Path checkout -q -b other
            'other' | Set-Content (Join-Path $Path a.txt); git -C $Path commit -qam other
            git -C $Path checkout -q main
            'main' | Set-Content (Join-Path $Path a.txt); git -C $Path commit -qam main
        }

        It 'shows a merge with a conflict' {
            git -C $Path merge other 2>&1 | Out-Null
            $repo = Get-Repository $Path -Status
            $repo.Action | Should -Be Merge
            $repo.Conflicted | Should -Be 1
            "$repo" | Should -Be 'main|merge'
        }

        It 'shows a cherry-pick' {
            git -C $Path cherry-pick other 2>&1 | Out-Null
            "$(Get-Repository $Path)" | Should -Be 'main|cherry-pick'
        }

        It 'shows the branch being rebased' {
            git -C $Path rebase other 2>&1 | Out-Null
            $repo = Get-Repository $Path
            $repo.Action | Should -Be Rebase
            $repo.Branch | Should -Be 'main'
            $repo.Detached | Should -BeTrue
            "$repo" | Should -Be 'main|rebase'
        }

        It 'shows an interactive rebase as a rebase' {
            git -C $Path -c sequence.editor=true rebase -i other 2>&1 | Out-Null
            "$(Get-Repository $Path)" | Should -Be 'main|rebase'
        }

        It 'shows a bisect' {
            git -C $Path bisect start 2>&1 | Out-Null
            (Get-Repository $Path).Action | Should -Be Bisect
        }
    }

    Context '-Status' {
        It 'leaves the counts $null without it' {
            $repo = Get-Repository (New-TestRepository nostatus)
            $repo.Staged, $repo.Unstaged, $repo.Untracked, $repo.Conflicted | Should -Be @($null, $null, $null, $null)
        }

        It 'counts staged, unstaged and untracked files' {
            $path = New-TestRepository counts
            'a' | Set-Content (Join-Path $path a.txt)
            'b' | Set-Content (Join-Path $path b.txt)
            git -C $path add a.txt b.txt; git -C $path commit -qm ab
            'a2' | Set-Content (Join-Path $path a.txt)
            git -C $path add a.txt
            'a3' | Set-Content (Join-Path $path a.txt)
            'b2' | Set-Content (Join-Path $path b.txt)
            'u' | Set-Content (Join-Path $path u.txt)
            git -C $path mv b.txt c.txt
            $repo = Get-Repository $path -Status
            $repo.Staged | Should -Be 2      # a.txt, the rename
            $repo.Unstaged | Should -Be 2    # a.txt, c.txt
            $repo.Untracked | Should -Be 1
            $repo.Conflicted | Should -Be 0
        }

        It 'gives zeros in a clean repository and no upstream without one' {
            $repo = Get-Repository (New-TestRepository clean) -Status
            $repo.Staged, $repo.Unstaged, $repo.Untracked, $repo.Conflicted | Should -Be @(0, 0, 0, 0)
            $repo.Upstream | Should -BeNullOrEmpty
            $repo.Ahead | Should -BeNullOrEmpty
        }

        It 'gives the upstream and the commits ahead and behind' {
            $up = New-TestRepository up
            git clone -q $up (Join-Path $TestDrive down) 2>$null
            $down = Join-Path $TestDrive down
            git -C $up commit -q --allow-empty -m theirs
            git -C $down commit -q --allow-empty -m ours1
            git -C $down commit -q --allow-empty -m ours2
            git -C $down fetch -q
            $repo = Get-Repository $down -Status
            $repo.Upstream | Should -Be 'origin/main'
            $repo.Ahead | Should -Be 2
            $repo.Behind | Should -Be 1
        }
    }

    Context 'The session' {
        It 'leaves $LASTEXITCODE as the same object, and $Error as it was' {
            $path = New-TestRepository session
            Set-Location $path
            git rev-parse HEAD | Out-Null
            $box = $global:LASTEXITCODE
            $before = $Error.Count
            $null = Get-Repository -Status
            [object]::ReferenceEquals($box, $global:LASTEXITCODE) | Should -BeTrue
            $Error.Count | Should -Be $before
        }

        It 'leaves $LASTEXITCODE unset when it was' {
            $path = New-TestRepository unset
            $script:Result = pwsh -NoProfile -Command "Import-Module '$script:Manifest'; Set-Location '$path'; `$null = Get-Repository -Status; Test-Path Variable:global:LASTEXITCODE"
            $script:Result | Should -Be 'False'
        }

        It 'has a table view' {
            $path = New-TestRepository view
            $text = Get-Repository $path -Status | Format-Table | Out-String -Width 200
            $text | Should -Match 'Name\s+Head\s+Changes\s+Upstream\s+Root'
            $text | Should -Match 'view\s+main\s+clean'
        }
    }
}
