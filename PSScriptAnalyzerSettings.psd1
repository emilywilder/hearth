# PSScriptAnalyzer settings, used by build/Invoke-Lint.ps1 (just lint) and by editors that look for
# this file name. Spec: docs/specs/Lint.md.
@{
    ExcludeRules = @(
        # Hearth needs pwsh 7.4+, which reads UTF-8 without a BOM. Only Windows PowerShell 5.1 needs one.
        'PSUseBOMForUnicodeEncodedFile'
    )
}
