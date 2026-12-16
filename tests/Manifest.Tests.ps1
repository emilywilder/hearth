Describe 'Hearth manifest' -Tag Unit {
    BeforeAll {
        $script:ManifestPath = Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath src, Hearth, Hearth.psd1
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

    It 'has a SemVer version and a PSGallery prerelease label' {
        $script:Data.ModuleVersion | Should -Match '^\d+\.\d+\.\d+$'
        $prerelease = $script:Data.PrivateData.PSData.Prerelease
        if ($prerelease) { $prerelease | Should -Match '^[A-Za-z0-9]+$' -Because 'PSGallery allows only letters and digits' }
    }

    It 'links the project, licence and changelog' {
        foreach ($key in 'ProjectUri', 'LicenseUri', 'ReleaseNotes') {
            $script:Data.PrivateData.PSData[$key] | Should -Match '^https://github\.com/' -Because "$key is shown on PSGallery"
        }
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

Describe 'Hearth help' -Tag Unit {
    BeforeDiscovery {
        $data = Import-PowerShellDataFile -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath src, Hearth, Hearth.psd1)
        $script:Commands = @($data.FunctionsToExport | ForEach-Object { @{ Name = $_ } })
    }

    BeforeAll {
        Import-Module (Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath src, Hearth, Hearth.psd1) -Force
        $script:Common = @([Management.Automation.PSCmdlet]::CommonParameters) +
            @([Management.Automation.PSCmdlet]::OptionalCommonParameters)
    }

    AfterAll {
        Remove-Module Hearth -Force -ErrorAction Ignore
    }

    Context '<Name>' -ForEach $script:Commands {
        BeforeAll {
            $script:Help = Get-Help $Name -Full
        }

        It 'has a synopsis' {
            # without comment-based help, Get-Help puts the syntax in the synopsis
            $script:Help.Synopsis | Should -Not -BeNullOrEmpty
            $script:Help.Synopsis.Trim() | Should -Not -BeLike "$Name *"
        }

        It 'has a description' {
            ($script:Help.description | Out-String).Trim() | Should -Not -BeNullOrEmpty
        }

        It 'has an example' {
            @($script:Help.examples.example).Count | Should -BeGreaterThan 0
        }

        It 'describes every parameter' {
            $parameters = (Get-Command $Name).Parameters.Keys | Where-Object { $_ -notin $script:Common }
            foreach ($parameter in $parameters) {
                $text = $script:Help.parameters.parameter.Where({ $_.name -eq $parameter }, 'First')
                ($text.description | Out-String).Trim() | Should -Not -BeNullOrEmpty -Because "-$parameter needs a .PARAMETER entry"
            }
        }
    }

    It 'has an about_Hearth topic' {
        $topic = Get-Help about_Hearth
        ($topic | Out-String) | Should -Match 'about_Hearth'
        ($topic | Out-String) | Should -Match 'Get-Repository'
    }
}
