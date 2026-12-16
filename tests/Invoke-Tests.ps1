#Requires -Version 7.4
<#
.SYNOPSIS
    Runs the Pester tests in a fresh `pwsh -NoProfile`, against the files in src/.
.DESCRIPTION
    The fresh process keeps your profile and loaded modules out of the tests, and the tests out
    of your session. Results go to tests/results/testResults.xml (NUnit3).

    Tags:
      Unit         in-process, external programs replaced by stubs
      Integration  runs in a separate pwsh, e.g. to exercise real hooks or a real profile

    Needs Pester 6.3 or newer: Install-PSResource Pester -Version '[6.3.0,)' -Scope CurrentUser
.EXAMPLE
    ./tests/Invoke-Tests.ps1
.EXAMPLE
    ./tests/Invoke-Tests.ps1 -Path tests/Manifest.Tests.ps1 -Output Normal
#>
[CmdletBinding()]
param(
    [string[]]$Path = @($PSScriptRoot),
    [string[]]$Tag = @(),
    [string[]]$ExcludeTag = @(),
    [ValidateSet('None', 'Normal', 'Detailed', 'Diagnostic')]
    [string]$Output = 'Detailed',
    [switch]$CI
)

if (-not $env:HEARTH_TESTS_ISOLATED) {
    # The parameters go to the child as JSON: `pwsh -File` can't pass an array as one argument,
    # so splatting `-Path a, b` gives the child `-Path a -Path b`.
    $env:HEARTH_TESTS_ISOLATED = @{
        Path = $Path; Tag = $Tag; ExcludeTag = $ExcludeTag; Output = $Output; CI = $CI.IsPresent
    } | ConvertTo-Json -Compress
    try {
        & ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -NoProfile -NoLogo -File $PSCommandPath
    } finally {
        $env:HEARTH_TESTS_ISOLATED = $null
    }
    exit $LASTEXITCODE
}

$parameters = $env:HEARTH_TESTS_ISOLATED | ConvertFrom-Json
$Path = [string[]]$parameters.Path
$Tag = [string[]]$parameters.Tag
$ExcludeTag = [string[]]$parameters.ExcludeTag
$Output = $parameters.Output
$CI = [bool]$parameters.CI

Import-Module Pester -MinimumVersion 6.3.0 -ErrorAction Stop

$config = New-PesterConfiguration
$config.Run.Path = $Path
$config.Run.Exit = $true
$config.Filter.Tag = $Tag
$config.Filter.ExcludeTag = $ExcludeTag
$config.Output.Verbosity = $Output
$config.TestResult.Enabled = $true
$config.TestResult.OutputFormat = 'NUnit3'
$config.TestResult.OutputPath = Join-Path -Path $PSScriptRoot -ChildPath results -AdditionalChildPath testResults.xml
if ($CI) { $config.Output.CIFormat = 'GithubActions' }

Invoke-Pester -Configuration $config
