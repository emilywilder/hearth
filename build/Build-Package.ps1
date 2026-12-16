#Requires -Version 7.4
<#
.SYNOPSIS
    Builds the Hearth package: src/Hearth plus LICENSE, in <OutputPath>/Hearth, and with -Nupkg
    the .nupkg that CI attests and publishes.
.DESCRIPTION
    The folder it builds is what Publish-PSResource publishes. Any earlier build there is
    replaced. The result is checked with Test-ModuleManifest. With -Version, the build fails
    unless the manifest's version (ModuleVersion, then -Prerelease if set) is exactly that; CI
    passes the release tag's version so a tag can't publish a different version.

    -Nupkg also packs the folder into <OutputPath>/Hearth.<version>.nupkg (Compress-PSResource,
    PSResourceGet 1.1+) and returns that file. CI attests this file and uploads it unchanged, so
    the attestation covers the bytes PSGallery serves.
.EXAMPLE
    ./build/Build-Package.ps1
.EXAMPLE
    ./build/Build-Package.ps1 -Version 0.1.0-preview1 -Nupkg
#>
[CmdletBinding(SupportsShouldProcess)]
[OutputType([IO.DirectoryInfo], [IO.FileInfo])]
param(
    [string]$OutputPath = (Join-Path -Path $PSScriptRoot -ChildPath .. -AdditionalChildPath out),
    [string]$Version,
    [switch]$Nupkg
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$source = Join-Path -Path $root -ChildPath src -AdditionalChildPath Hearth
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
if (-not $Nupkg) { return Get-Item -LiteralPath $target }

$package = Join-Path (Split-Path $target) "Hearth.$manifestVersion.nupkg"
if (Test-Path -LiteralPath $package) { Remove-Item -LiteralPath $package -Force }
Compress-PSResource -Path $target -DestinationPath (Split-Path $target)
Get-Item -LiteralPath $package
