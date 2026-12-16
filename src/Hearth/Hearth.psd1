@{
    RootModule           = 'Hearth.psm1'
    ModuleVersion        = '0.1.0'
    GUID                 = '5ff2e6b3-1380-4b3b-b297-4e5d55128bca'
    Author               = 'Emily Wilder'
    Copyright            = '(c) 2026 Emily Wilder. MIT License.'
    Description          = 'Shell features PowerShell is missing: lifecycle hooks, phased startup, path management, a directory stack, a declarative prompt and repository info.'
    PowerShellVersion    = '7.4'
    CompatiblePSEditions = @('Core')

    # Features are added here as nested modules, one per feature (see docs/plan.md)
    NestedModules        = @('Hearth.Hooks.psm1', 'Hearth.Startup.psm1', 'Hearth.Paths.psm1', 'Hearth.Directories.psm1', 'Hearth.Prompt.psm1', 'Hearth.Repository.psm1')
    FormatsToProcess     = @('Hearth.format.ps1xml')

    FunctionsToExport    = @(
        # Hooks
        'Register-ShellHook', 'Unregister-ShellHook', 'Get-ShellHook', 'Get-ShellEvent', 'Invoke-ShellEvent'
        # Startup
        'Invoke-ShellStartup', 'Get-ShellStartup', 'Test-InteractiveShell', 'Test-LoginShell'
        # Paths
        'Get-PathEntry', 'Add-PathEntry', 'Remove-PathEntry', 'Move-PathEntry'
        'Get-PathGroup', 'Set-PathGroup', 'Move-PathGroup', 'Remove-PathGroup'
        # Directories
        'Enable-DirectoryStack', 'Disable-DirectoryStack', 'Get-DirectoryStack', 'Switch-Location', 'Clear-DirectoryStack'
        'Get-NamedDirectory', 'Set-NamedDirectory', 'Remove-NamedDirectory', 'ConvertTo-ShortPath'
        # Prompt
        'Enable-Prompt', 'Disable-Prompt', 'Get-Prompt', 'Get-PromptContext', 'Format-PromptText'
        # Repository
        'Get-Repository'
    )
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()

    PrivateData          = @{
        PSData = @{
            Tags         = @('shell', 'prompt', 'hooks', 'path', 'profile', 'PSEdition_Core', 'Windows', 'Linux', 'MacOS')
            LicenseUri   = 'https://github.com/emilywilder/hearth/blob/main/LICENSE'
            ProjectUri   = 'https://github.com/emilywilder/hearth'
            ReleaseNotes = 'https://github.com/emilywilder/hearth/blob/main/CHANGELOG.md'
            Prerelease   = 'preview1'
        }
    }
}
