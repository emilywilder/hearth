Describe 'Build-Package.ps1' -Tag Integration {
    BeforeAll {
        $script:Script = Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath build, Build-Package.ps1
        $data = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath src, Hearth, Hearth.psd1)
        $prerelease = $data.PrivateData.PSData.Prerelease
        $script:Version = $data.ModuleVersion + ($prerelease ? "-$prerelease" : '')
    }

    It 'builds the module with its licence' {
        $out = Join-Path $TestDrive out
        $result = & $script:Script -OutputPath $out
        $result.FullName | Should -Be (Join-Path $out Hearth)
        Join-Path -Path $out -ChildPath Hearth -AdditionalChildPath LICENSE | Should -Exist
        Join-Path -Path $out -ChildPath Hearth -AdditionalChildPath Hearth.psd1 | Should -Exist
        Join-Path -Path $out -ChildPath Hearth -AdditionalChildPath en-US, about_Hearth.help.txt | Should -Exist
        { Test-ModuleManifest -Path (Join-Path -Path $out -ChildPath Hearth -AdditionalChildPath Hearth.psd1) -ErrorAction Stop } | Should -Not -Throw
    }

    It 'replaces an earlier build' {
        $out = Join-Path $TestDrive again
        $null = & $script:Script -OutputPath $out
        Set-Content (Join-Path -Path $out -ChildPath Hearth -AdditionalChildPath stale.txt) 'left over'
        $null = & $script:Script -OutputPath $out
        Join-Path -Path $out -ChildPath Hearth -AdditionalChildPath stale.txt | Should -Not -Exist
    }

    It 'builds a package that imports in a fresh pwsh' {
        $out = Join-Path $TestDrive fresh
        $null = & $script:Script -OutputPath $out
        $pwsh = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        $command = "Import-Module '$(Join-Path -Path $out -ChildPath Hearth -AdditionalChildPath Hearth.psd1)' -ErrorAction Stop; (Get-Command -Module Hearth).Count"
        $count = & $pwsh -NoProfile -NoLogo -Command $command
        $LASTEXITCODE | Should -Be 0
        [int]$count | Should -BeGreaterThan 0
    }

    It 'accepts the manifest version' {
        $out = Join-Path $TestDrive tagged
        { & $script:Script -OutputPath $out -Version $script:Version } | Should -Not -Throw
        Join-Path $out Hearth | Should -Exist
    }

    It 'refuses another version and builds nothing' {
        $out = Join-Path $TestDrive wrong
        { & $script:Script -OutputPath $out -Version 9.9.9 } | Should -Throw "*doesn't match the manifest's $($script:Version)*"
        Join-Path $out Hearth | Should -Not -Exist
    }

    It 'packs a .nupkg with -Nupkg that installs from a repository' {
        $out = Join-Path $TestDrive packed
        $package = & $script:Script -OutputPath $out -Nupkg
        $package.Name | Should -Be "Hearth.$($script:Version).nupkg"
        $package.Directory.FullName | Should -Be $out

        # the same file goes in and comes out, so its attestation holds for the download
        $feed = New-Item -ItemType Directory (Join-Path $TestDrive feed)
        $download = New-Item -ItemType Directory (Join-Path $TestDrive download)
        # In a child pwsh: PSResourceGet keeps the feed's .nupkg open in the process that used it,
        # and on Windows TestDrive can't be deleted afterwards (the container then fails).
        $name = "HearthBuildTest$PID"
        $command = @"
`$ErrorActionPreference = 'Stop'
Register-PSResourceRepository -Name '$name' -Uri '$($feed.FullName)' -Trusted
try {
    Publish-PSResource -NupkgPath '$($package.FullName)' -Repository '$name'
    Save-PSResource Hearth -Repository '$name' -Prerelease -AsNupkg -Path '$($download.FullName)' -TrustRepository
} finally {
    Unregister-PSResourceRepository -Name '$name'
}
"@
        $pwsh = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        & $pwsh -NoProfile -NoLogo -NonInteractive -Command $command
        $LASTEXITCODE | Should -Be 0
        $saved = Get-ChildItem $download.FullName -Filter *.nupkg
        (Get-FileHash $saved.FullName).Hash | Should -Be (Get-FileHash $package.FullName).Hash
    }

    It 'builds nothing with -WhatIf' {
        $out = Join-Path $TestDrive whatif
        & $script:Script -OutputPath $out -WhatIf
        Join-Path $out Hearth | Should -Not -Exist
    }
}
