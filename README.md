# Hearth

[![test](https://github.com/emilywilder/hearth/actions/workflows/test.yml/badge.svg)](https://github.com/emilywilder/hearth/actions/workflows/test.yml)

Shell features PowerShell is missing, written for PowerShell 7.4+ on Windows, Linux and macOS.

> Status: early development (0.0.x). Nothing is usable yet.

Planned features:

- **Hooks**: several handlers each for directory changes, before the prompt, before a command
  runs, adding to history, and shell exit
- **Startup**: a startup folder whose files run only in the shells they are for (every shell,
  login, interactive, at exit), with what ran and how long it took
- **Paths**: PATH and other PATH-like variables as ordered, named groups, without duplicates
- **Directory stack**: records every directory change, with indexed access and named directories
- **Prompt**: a declarative, scriptable prompt with a right prompt and exit status
- **Repository info**: the git repository's state (branch, operation in progress, changes) as an
  object

Importing Hearth changes nothing in your session; each feature is switched on by its own
command.

## Development

```powershell
just test          # all tests, in a fresh pwsh
just test tests/Manifest.Tests.ps1
just try           # nested pwsh with Hearth imported from src/
```

Design and plan: [docs/design.md](docs/design.md), [docs/plan.md](docs/plan.md).

## License

MIT
