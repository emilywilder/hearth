# Hearth

PowerShell module: shell features pwsh is missing (hooks, startup phases, paths, directory
stack, prompt, repository info). pwsh 7.4+, Windows/Linux/macOS. Public on GitHub; published to the PowerShell Gallery from
`v*` tags.

Read `docs/design.md` before any design or code work. It holds the goal and the rules
(pwsh first, cmdlet-style interface, no zsh names, importing changes nothing, one-way
dependencies). `docs/plan.md` has the phases and open questions.

## Layout

- `src/Hearth/`: the module. `Hearth.psd1` lists each feature as a nested module.
- `tests/`: Pester 6.3+. `Invoke-Tests.ps1` runs them in a fresh `pwsh -NoProfile` against
  `src/`. Tags: `Unit`, `Integration`. One test file per feature.
- `docs/`: design, plan, and one spec per feature (`docs/specs/<Feature>.md`).
- `build/Build-Package.ps1`: builds `out/Hearth` (module + LICENSE), the folder that is published.
- `build/Invoke-Lint.ps1`: PSScriptAnalyzer 1.25+ over `src`, `tests`, `build`, with
  `PSScriptAnalyzerSettings.psd1`.
- `.github/workflows/lint.yml`: PSScriptAnalyzer, and actionlint + zizmor on `.github/` (ubuntu).
  `test.yml`: Pester on Windows, Linux, macOS, plus ubuntu with pwsh 7.4 (the minimum; pinned
  version and hash, updated by hand). `publish.yml`: on a `v*` tag, calls both, then three jobs
  that each hold one kind of access: `build` (builds and attests the `.nupkg`, no secrets),
  `publish` (environment `psgallery`, no checkout: verifies and uploads that file to PSGallery;
  the API key comes from 1Password: the environment's variable `PSGALLERY_API_KEY_REF` holds its
  `op://` reference, and its secret `OP_SERVICE_ACCOUNT_TOKEN` the service account token), and
  `github-release` (`contents: write`: a release with the same `.nupkg` and its SHA-256).
- Workflows: `permissions: {}` at the top, each job asks for its own. A concurrency group in a
  workflow that `publish.yml` calls starts with a fixed name, not `github.workflow` (inherited).
- `.github/dependabot.yml`: weekly, grouped updates of the workflow actions. Every action is
  pinned to a commit SHA with its version in a comment.

## Commands

- `just test [files]`, `just lint [files]`, `just lint-workflows` (actionlint and zizmor on
  `.github/`, via uv; run it before committing a workflow change), `just try` (nested pwsh with Hearth imported from
  `src/`), `just package`.
- `just lint` must report no warnings or errors before a commit. A finding that is intended gets
  a `SuppressMessageAttribute` with a `Justification` on that function, not a rule turned off.
- Release: set `ModuleVersion`/`Prerelease` in the manifest, update `CHANGELOG.md`, commit
  `chore(release): 🔖 <version>`, tag `v<version>` (must match the manifest), push both.
- Run only the test file of the feature you changed. Run the whole suite before committing
  larger changes.

## Working rules

- Spec first: write `docs/specs/<Feature>.md` (commands, parameters, output objects, examples)
  and get it reviewed before writing code.
- Reference only: the dotfiles branch `feature/portZshPrompt`
  (`C:\Users\emily\src\dotfiles-feature-portZshPrompt`, modules under
  `powershell/.local/share/powershell/Modules/Zsh.*`) holds an earlier zsh-compatibility port.
  Read its header comments for pitfalls with pwsh extension points. Don't copy its interface or
  aim for zsh behaviour.
- Write tests after the behaviour is confirmed.
- Manifest: Author `Emily Wilder`, nothing else personal (no e-mail, no other names).
- No caching or deferral machinery for speed.

## Commits

- Each commit is one understandable step; the series reads as a narrative.
- Format: `type(scope): emoji summary`, e.g. `feat(hooks): ✨ register handlers for LocationChanged`.
- Stage by path or hunk.
