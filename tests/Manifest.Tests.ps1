Describe 'Hearth manifest' -Tag Unit {
    BeforeAll {
        $script:ManifestPath = Join-Path $PSScriptRoot .. src Hearth Hearth.psd1
        $script:Data = Import-PowerShellDataFile -LiteralPath $script:ManifestPath
    }

    It 'is a valid module manifest' {
        { Test-ModuleManifest -Path $script:ManifestPath -ErrorAction Stop } | Should -Not -Throw
    }

    It 'targets PowerShell 7.4 on Core' {
        $script:Data.PowerShellVersion | Should -Be '7.4'
        $script:Data.CompatiblePSEditions | Should -Be @('Core')
    }

    It 'names only the shareable author' {
        $script:Data.Author | Should -Be 'Emily Wilder'
    }

    It 'contains no e-mail address' {
        Get-Content -LiteralPath $script:ManifestPath -Raw | Should -Not -Match '[\w.+-]+@[\w-]+\.[\w.]+'
    }

    It 'exports nothing by wildcard' {
        foreach ($key in 'FunctionsToExport', 'CmdletsToExport', 'VariablesToExport', 'AliasesToExport') {
            $script:Data[$key] | Should -Not -Contain '*' -Because "$key must list its names"
        }
    }

    It 'imports without changing the session' {
        $before = @(Get-ChildItem Function:, Alias:, Variable: | ForEach-Object { "$($_.PSDrive):$($_.Name)" })
        Import-Module $script:ManifestPath -Force
        try {
            $after = @(Get-ChildItem Function:, Alias:, Variable: | ForEach-Object { "$($_.PSDrive):$($_.Name)" })
            $added = $after | Where-Object { $_ -notin $before -and $_ -notmatch '^Variable:(_|\?|\^|\$|args|input|PSItem|this|LASTEXITCODE|before|after)$' }
            $added | Should -BeNullOrEmpty
        } finally {
            Remove-Module Hearth -Force -ErrorAction Ignore
        }
    }
}
