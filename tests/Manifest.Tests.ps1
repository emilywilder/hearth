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

    It 'imports without changing the session beyond its exports' {
        $exports = @($script:Data.FunctionsToExport | ForEach-Object { "Function:$_" })
        $before = @(Get-ChildItem Function:, Alias:, Variable: | ForEach-Object { "$($_.PSDrive):$($_.Name)" })
        $locationAction = $ExecutionContext.InvokeCommand.LocationChangedAction
        $readLine = (Get-Item Function:PSConsoleHostReadLine -ErrorAction Ignore).ScriptBlock
        $subscribers = @(Get-EventSubscriber).Count
        $shellLevel = $env:SHLVL
        $path = $env:PATH
        $drives = @(Get-PSDrive).Name
        Import-Module $script:ManifestPath -Force
        try {
            $after = @(Get-ChildItem Function:, Alias:, Variable: | ForEach-Object { "$($_.PSDrive):$($_.Name)" })
            $added = $after | Where-Object {
                $_ -notin $before -and $_ -notin $exports -and
                $_ -notmatch '^Variable:(_|\?|\^|\$|args|input|PSItem|this|LASTEXITCODE|before|after|exports|locationAction|readLine|subscribers|shellLevel|path|drives)$'
            }
            $added | Should -BeNullOrEmpty
            [object]::ReferenceEquals($ExecutionContext.InvokeCommand.LocationChangedAction, $locationAction) | Should -BeTrue
            [object]::ReferenceEquals((Get-Item Function:PSConsoleHostReadLine -ErrorAction Ignore).ScriptBlock, $readLine) | Should -BeTrue
            @(Get-EventSubscriber).Count | Should -Be $subscribers
            $env:SHLVL | Should -Be $shellLevel
            $env:PATH | Should -BeExactly $path
            @(Get-PSDrive).Name | Should -Be $drives
        } finally {
            Remove-Module Hearth -Force -ErrorAction Ignore
        }
    }
}
