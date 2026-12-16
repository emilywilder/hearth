# Changelog

All notable changes to Hearth. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/): during 0.x a minor version may add or change
features, a patch version only fixes bugs.

## [Unreleased]

## [0.1.0-preview1] - 2026-12-15

First preview.

### Added

- **Hooks:** several named handlers for LocationChanged, Prompting, CommandStarting,
  HistoryAdding and Exiting (`Register-ShellHook`, `Unregister-ShellHook`, `Get-ShellHook`,
  `Get-ShellEvent`, `Invoke-ShellEvent`).
- **Startup:** a startup folder with `All.ps1`, `Login.ps1`, `Interactive.ps1` and `Exit.ps1`,
  the shell level in `$env:SHLVL`, and interactive/login tests (`Invoke-ShellStartup`,
  `Get-ShellStartup`, `Test-InteractiveShell`, `Test-LoginShell`).
- **Paths:** PATH and other PATH-like variables as ordered, named groups without duplicates
  (`Get-PathEntry`, `Add-PathEntry`, `Remove-PathEntry`, `Move-PathEntry`, `Get-PathGroup`,
  `Set-PathGroup`, `Move-PathGroup`, `Remove-PathGroup`).
- **Directory stack and named directories:** every location recorded at the prompt, named
  directories that are also drives, and short paths (`Enable-DirectoryStack`,
  `Disable-DirectoryStack`, `Get-DirectoryStack`, `Switch-Location`, `Clear-DirectoryStack`,
  `Get-NamedDirectory`, `Set-NamedDirectory`, `Remove-NamedDirectory`, `ConvertTo-ShortPath`).
- **Prompt:** left and right prompts as scriptblocks with a context object and the last line's
  status (`Enable-Prompt`, `Disable-Prompt`, `Get-Prompt`, `Get-PromptContext`,
  `Format-PromptText`).
- **Repository info:** the git repository's state as an object, with counts of changes
  (`Get-Repository`).
- `about_Hearth` help topic.
- Build provenance attestation for the published package (`gh attestation verify`).
- A GitHub release for each version, with the same `.nupkg` and its SHA-256.

[Unreleased]: https://github.com/emilywilder/hearth/compare/v0.1.0-preview1...HEAD
[0.1.0-preview1]: https://github.com/emilywilder/hearth/releases/tag/v0.1.0-preview1
