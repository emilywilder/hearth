#Requires -Version 7.4
<#
.SYNOPSIS
    Checks the code with PSScriptAnalyzer, using PSScriptAnalyzerSettings.psd1 at the root.
.DESCRIPTION
    Prints each finding as `file:line Severity Rule: message` and exits 1 if any is a warning or
    an error. Information findings are shown too but don't fail the run; -CI leaves them out.

    Files under tests/ are checked with two more rules off: PSAvoidGlobalVars (the tests read
    globals that hooks and startup files set) and PSUseDeclaredVarsMoreThanAssignments (a
    variable set in BeforeAll and read in It looks unused).

    Needs PSScriptAnalyzer 1.25 or newer: Install-PSResource PSScriptAnalyzer -Scope CurrentUser
.EXAMPLE
    ./build/Invoke-Lint.ps1
.EXAMPLE
    ./build/Invoke-Lint.ps1 -Path src/Hearth/Hearth.Hooks.psm1
#>
[CmdletBinding()]
param(
    [string[]]$Path = @('src', 'tests', 'build' | ForEach-Object { Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath $_ }),
    [switch]$CI
)

if (-not (Import-Module PSScriptAnalyzer -MinimumVersion 1.25.0 -PassThru -ErrorAction SilentlyContinue)) {
    Write-Error 'PSScriptAnalyzer 1.25 or newer is needed: Install-PSResource PSScriptAnalyzer -Scope CurrentUser'
    exit 2
}

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot ..))
$testsRoot = Join-Path -Path $root -ChildPath tests -AdditionalChildPath ''
$settings = Import-PowerShellDataFile (Join-Path $root PSScriptAnalyzerSettings.psd1)
$testSettings = $settings.Clone()
$testSettings.ExcludeRules = @($settings.ExcludeRules) + 'PSAvoidGlobalVars', 'PSUseDeclaredVarsMoreThanAssignments'
$severity = $CI ? @('Error', 'Warning') : @('Error', 'Warning', 'Information')

$files = Get-ChildItem -Path $Path -Recurse -File -Include *.ps1, *.psm1, *.psd1 -ErrorAction Stop
$findings = foreach ($file in $files) {
    $isTest = $file.FullName.StartsWith($testsRoot, [StringComparison]::OrdinalIgnoreCase)
    Invoke-ScriptAnalyzer -Path $file.FullName -Settings ($isTest ? $testSettings : $settings) -Severity $severity
}

foreach ($finding in $findings) {
    $file = [IO.Path]::GetRelativePath($root, $finding.ScriptPath)
    '{0}:{1} {2} {3}: {4}' -f $file, $finding.Line, $finding.Severity, $finding.RuleName, $finding.Message
}
$failing = @($findings | Where-Object Severity -ne 'Information').Count
$information = @($findings).Count - $failing
"$($files.Count) files: $failing warnings or errors$($CI ? '' : ", $information information")"
exit [int]($failing -gt 0)
