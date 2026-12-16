#!/usr/bin/env just --justfile

set shell := ["pwsh", "-NoLogo", "-NoProfile", "-Command"]
set windows-shell := ["pwsh.exe", "-NoLogo", "-NoProfile", "-Command"]

[private]
default:
    @just --list

# Run the tests (all, or the given files) in a fresh pwsh.
test *paths:
    ./tests/Invoke-Tests.ps1 {{ if paths == "" { "" } else { "-Path " + replace(paths, " ", ",") } }}

# Check the code (all, or the given files) with PSScriptAnalyzer.
lint *paths:
    ./build/Invoke-Lint.ps1 {{ if paths == "" { "" } else { "-Path " + replace(paths, " ", ",") } }}

# Check the workflow and Dependabot files with actionlint and zizmor (needs uv). The versions
# match the lint job in test.yml.
lint-workflows:
    uvx --from actionlint-py==1.7.12.25 actionlint; $actionlint = $LASTEXITCODE; uvx zizmor==1.33.1 --offline .; exit ($actionlint -bor $LASTEXITCODE)

# Start a nested pwsh with Hearth from src/ imported and no profile.
try:
    pwsh -NoLogo -NoProfile -NoExit -Command "Import-Module ./src/Hearth/Hearth.psd1 -Force"

# Build the package into out/Hearth, as CI publishes it.
package:
    ./build/Build-Package.ps1
