# Spec: 0.1 release

Status: approved 2026-12-15. Plan phase 2 (2.1 and 2.2).

Goal: someone who has never seen Hearth can install it from the PowerShell Gallery, read what it
does, and set up each feature from the README and `Get-Help`. Publishing is one tag push.

## 2.1 Formats, help, README

### Formats and types: checked, little to do

| Output | Today | Change |
| --- | --- | --- |
| `Hearth.ShellHook`, `ShellEventStatus`, `StartupFile`, `PathEntry`, `PathGroup`, `DirectoryStackEntry`, `NamedDirectory`, `Repository` | table views in `Hearth.format.ps1xml` | none |
| `Hearth.PromptLayout` (`Get-Prompt`), `Hearth.PromptContext` (`Get-PromptContext`) | one object, shown as a list | none: a single object reads best as a list |
| `Hearth.*EventArgs`, `Hearth.CommandStatus` | handler arguments, not command output | none |

No `Hearth.types.ps1xml`. The only added members are two `ToString` methods (CommandStatus,
Repository), set on each object where it is made. A types file would change the session's type
data for these two methods alone.

### Help

Comment-based help stays (design rule 2). Gaps found:

- **No description:** `Clear-DirectoryStack`, `Get-ShellHook`.
- **Parameters with no text:** `Format-PromptText -Bold`, `-Italic`, `-Underline`, `-Reverse`.

New:

- **`about_Hearth`** (`src/Hearth/en-US/about_Hearth.help.txt`). What Hearth is, the rule that
  importing changes nothing, one paragraph per feature naming its commands, and the minimal
  profile from the README.
- **A help test** in `tests/Manifest.Tests.ps1`, for every exported command:
  - a synopsis;
  - a description;
  - at least one example;
  - text for every parameter except the common ones, `-WhatIf` and `-Confirm`.

  It also checks that `Get-Help about_Hearth` finds the topic.

### README

The "Status: nothing is usable yet" note and the "Planned features" list are replaced with:

1. **Install:** `Install-PSResource Hearth -Prerelease`, then `Import-Module Hearth` in the
   profile.
2. **A minimal profile:** about 15 lines that switch on the prompt with repository info, the
   directory stack, and a path group.
3. **One section per feature:** what it does in two sentences, then a short example taken from
   its spec. Each section links to `Get-Help <command>` and to the spec.
4. Development, links to the design and the plan, and the licence (all as now).

Every example is checked by hand in a fresh `pwsh -NoProfile` before the commit.

### design.md

The Repository info row says "with configurable formats". `specs/Repository.md` decided against
format strings (decision 1), so the row changes to "as an object, which the prompt formats".

## 2.2 Version, changelog, publishing

### Version

- **Versions:** SemVer 0.x. A new minor version may add features or break them, and a patch
  release only fixes bugs.
- **The first release:** `0.1.0-preview1`, i.e. `ModuleVersion = '0.1.0'` and
  `Prerelease = 'preview1'`. Then `preview2` and so on, until `0.1.0` without a label.
  - A PSGallery prerelease label may hold only letters and digits.
- **Where it is set:** the manifest is the only place the version is written. The release tag
  must be `v<ModuleVersion>[-<Prerelease>]`, and CI refuses a tag that doesn't match.

### Changelog

`CHANGELOG.md` in the Keep a Changelog format:

- an `Unreleased` section at the top;
- a `0.1.0-preview1` entry with one line per feature.

The manifest's `ReleaseNotes` points to the file, so it isn't copied there.

### Package

`build/Build-Package.ps1` builds `out/Hearth/`:

- the contents of `src/Hearth/` plus `LICENSE`;
- `Test-ModuleManifest` is run on the result;
- `-WhatIf` is passed through;
- `-Nupkg` also packs it into `out/Hearth.<version>.nupkg` (`Compress-PSResource`,
  PSResourceGet 1.1+). That is the file CI attests and uploads.

`just package` runs it. `out/` is in `.gitignore`. In the manifest, `ProjectUri` and
`LicenseUri` are filled in with the GitHub URLs (decision 2).

### Publishing from CI

The new workflow `.github/workflows/publish.yml` runs on a pushed `v*` tag:

Since 2026-12-16 each job holds only what it needs, and no job holds two of: repository code
with installs from the Gallery, the 1Password token, a write token. Every permission is granted
per job (`permissions: {}` at the top of each workflow).

1. **Lint and tests:** `lint.yml` and `test.yml` both have `workflow_call`, and the publish
   workflow calls both with `contents: read`:
   - lint: PSScriptAnalyzer, actionlint and zizmor (see `Lint.md`);
   - tests: the three-OS Pester matrix, plus a fourth run on ubuntu with pwsh 7.4, the
     manifest's minimum. The runners only have the newest pwsh, so that run downloads a pinned
     7.4 release and checks it against the SHA-256 hash in the workflow. Dependabot doesn't
     update that pin; it is changed by hand.
2. **Build job** (no environment, no secrets):
   - check the tag against the manifest and run `Build-Package.ps1 -Nupkg`;
   - attest the `.nupkg` (`actions/attest@v4`, SLSA build provenance; the job gets `id-token`,
     `attestations` and `artifact-metadata: write`);
   - verify that attestation with `gh attestation verify`, the check a user runs;
   - upload the `.nupkg` as the artifact `nupkg`.
3. **Publish job** (GitHub environment `psgallery`, named `release` until 2026-12-16). It needs
   your approval, checks out no code and installs nothing:
   - check that the 1Password secret and variable are set (see "API key"), and that the
     runner's PSResourceGet has `Publish-PSResource -NupkgPath`;
   - download the artifact and verify its attestation;
   - load the API key from 1Password (`1password/load-secrets-action`, see "API key");
   - `Publish-PSResource -NupkgPath <that file> -Repository PSGallery -ApiKey $env:PSGALLERY_API_KEY`.

   A failed publish can be re-run on its own: the artifact, and so the attested file, stay the
   same. A settings mistake now shows up after the attestation is made. That attestation is
   still true (CI built that file); it only has no release.
4. **GitHub release job** (added 2026-12-16), after the Gallery has the package. It gets the
   same artifact, verifies its attestation again, writes `<nupkg>.sha256`, and creates a release
   for the tag with both files. Its notes are generated by GitHub, with a link to `CHANGELOG.md`
   at the top. A tag with a `-` makes a prerelease. It is a job of its own so the
   `contents: write` token never runs next to the 1Password token.
5. **One release at a time** (added 2026-12-16): the workflow's concurrency group `release`
   queues a second tag behind a running release and never cancels one. The called workflows
   use the groups `lint-<ref>` and `test-<ref>`, with fixed names: a called workflow inherits
   the caller's `github.workflow`, so groups built from it would be `publish-<ref>` in both and
   clash.

### Attestation (added 2026-12-16)

Every published package has a build provenance attestation: a signed statement, kept by GitHub,
that this `.nupkg` was built by `publish.yml` in `emilywilder/hearth` from a given commit and tag.
The file that is attested is the file that is uploaded (`-NupkgPath`), so a package downloaded
from the Gallery can be checked:

```powershell
Save-PSResource Hearth -Prerelease -AsNupkg -Path .
gh attestation verify ./Hearth.0.1.0-preview1.nupkg --repo emilywilder/hearth
```

This holds only if the Gallery serves the uploaded bytes unchanged. A local file repository does;
the Gallery is checked once, after the first publish.

### API key (1Password since 2026-12-16)

The Gallery API key lives in 1Password, not in GitHub. GitHub holds only the token of a 1Password
service account that can read one vault. All of this is set up by you:

1. **Create the key:** on powershellgallery.com, a key limited to "Push new packages and package
   versions", glob `Hearth`.
2. **Store it in 1Password:** vault `ci-hearth`, item `PowerShell Gallery`, field `credential`.
   The `psgallery` environment's variable `PSGALLERY_API_KEY_REF` holds the reference
   (`op://ci-hearth/PowerShell Gallery/credential`), so moving the item changes no code.
3. **Service account:** read-only access to `ci-hearth` and nothing else. Its token is the secret
   `OP_SERVICE_ACCOUNT_TOKEN` of the `psgallery` environment:
   `gh secret set OP_SERVICE_ACCOUNT_TOKEN --env psgallery --repo emilywilder/hearth`.
   gh asks for the value without showing it. It never goes through the chat.

The publish job loads the key with `1password/load-secrets-action` as a step output, which GitHub
masks in the log, and passes it only to the publish step. Like every action in the workflows, it
is pinned to a commit (Dependabot updates the pins). Only the `psgallery` environment, which
needs your approval and a `v*` tag, gets the token. Rotating the Gallery key means changing the
1Password item only.

Release steps:
1. Update the manifest version and the changelog.
2. Commit with `chore(release): 🔖 0.1.0-preview1`.
3. `git tag v0.1.0-preview1`.
4. Push the commit and the tag.

### Repository settings (added 2026-12-16)

Set in GitHub, not in files:

- **SHA pinning required** (Actions settings): a workflow that uses an action by tag or branch
  instead of a full commit SHA doesn't run.
- **Ruleset "release tags"**: a `v*` tag can't be deleted, moved or force-updated, by anyone
  (no bypass). A published version always points at the code it was built from.
- **Immutable releases**: once a GitHub release is published, its assets (`.nupkg` and
  `.sha256`) can't be changed. `gh release create` uploads the files to a draft and publishes it
  after that, so the release job works unchanged.

**When a release run fails**, the tag stays where it is:
- if the problem was temporary (a network error, a runner), re-run the failed jobs;
- otherwise fix it and release the next version (`v0.1.0-preview2`).

**"Unlisted at first":** the Gallery can't publish an unlisted package; unlisting is done by hand
on the website after a publish. A prerelease gets the same effect: `Install-PSResource Hearth`
without `-Prerelease` doesn't find it. So: prereleases until 0.1.0.

## Tests

- **`Manifest.Tests.ps1`:**
  - the help test above;
  - the version is `x.y.z`;
  - `Prerelease` holds only letters and digits;
  - `ProjectUri` and `LicenseUri` are set.
- **`Build-Package.ps1` gets a test** (`Integration`): it builds into a TestDrive folder, and
  the result has `LICENSE`, passes `Test-ModuleManifest`, and imports in a fresh pwsh. With
  `-Nupkg`, the file published to a local repository and saved back has the same hash.
- **The publish workflow itself** is checked by the first release.

## Not included

- Authenticode signing. The attestation covers where the package came from; signing the files
  would add a check at import time, and needs a certificate.
- Automatic version bumps or changelog generation.
- External help (platyPS/MAML). Comment-based help is enough while there is one language.

## Decisions

1. **Name:** `Hearth` is free on PSGallery (`Find-PSResource` found nothing, 2026-12-15).
2. **Public:** the repository goes public just before the first publish, since a published
   package is public anyway and `ProjectUri`/`LicenseUri` must lead somewhere.
3. **Label:** `preview` (`preview1`, `preview2`, …), as PowerShell itself uses.
