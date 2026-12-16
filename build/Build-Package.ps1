#Requires -Version 7.4
<#
.SYNOPSIS
    Builds the Hearth package: src/Hearth plus LICENSE, in <OutputPath>/Hearth.
.DESCRIPTION
    The folder it builds is what Publish-PSResource publishes. Any earlier build there is
    replaced. The result is checked with Test-ModuleManifest. With -Version, the build fails
    unless the manifest's version (ModuleVersion, then -Prerelease if set) is exactly that; CI
    passes the release tag's version so a tag can't publish a different version.
.EXAMPLE
    ./build/Build-Package.ps1
.EXAMPLE
    ./build/Build-Package.ps1 -Version 0.1.0-preview1
#>
[CmdletBinding(SupportsShouldProcess)]
[OutputType([IO.DirectoryInfo])]
param(
    [string]$OutputPath = (Join-Path $PSScriptRoot .. out),
    [string]$Version
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$source = Join-Path $root src Hearth
$manifest = Import-PowerShellDataFile -LiteralPath (Join-Path $source Hearth.psd1)
$prerelease = $manifest.PrivateData.PSData.Prerelease
$manifestVersion = $manifest.ModuleVersion + ($prerelease ? "-$prerelease" : '')

if ($Version -and $Version -ne $manifestVersion) {
    throw "The version $Version doesn't match the manifest's $manifestVersion"
}

$target = Join-Path ([IO.Path]::GetFullPath($OutputPath)) Hearth
if (-not $PSCmdlet.ShouldProcess($target, "Build Hearth $manifestVersion")) { return }

if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
$null = New-Item -ItemType Directory -Path $target
Copy-Item -Path (Join-Path $source *) -Destination $target -Recurse
Copy-Item -LiteralPath (Join-Path $root LICENSE) -Destination $target
$null = Test-ModuleManifest -Path (Join-Path $target Hearth.psd1)
Get-Item -LiteralPath $target
