# Releasing

1. On the release commit: `ModuleVersion` in `src/BenchKit/BenchKit.psd1` (no `Prerelease` key for a release), a `## <version>` section at the top of `CHANGELOG.md`, the phase ticked in `PLAN.md`. CI green.
2. Build and check the zip:

   ```powershell
   .\build\Build-Release.ps1                       # dist\BenchKit-<version>.zip and .zip.sha256, from HEAD
   .\build\Test-Release.ps1 -Zip .\dist\BenchKit-<version>.zip
   ```

   `Build-Release.ps1` uses `git archive`, so the zip holds only committed files, with the CRLF line endings `.gitattributes` sets: `BenchKit.cmd`, `BenchKit.ps1`, `src/`, `data/`, `schema/`, `docs/`, `README.md`, `LICENSE`, `CHANGELOG.md`, under one `BenchKit-<version>/` folder. `-Ref v2.0.0` builds from a tag. `Test-Release.ps1` checks the hash and contents, then imports the module from the extracted copy and lists its commands and recipes in Windows PowerShell 5.1 and PowerShell 7, and runs `BenchKit.cmd info`.
3. Tag the release commit: `git tag -a v<version> -m "BenchKit <version>"`.
4. The maintainer pushes the branch and the tag (PLAN rule 8: never automatic). The `Release build` workflow (`.github/workflows/release.yml`) runs on the tag push, builds the zip, smoke-tests it and keeps both files as a workflow artifact. It publishes nothing.
5. The maintainer creates the GitHub release from the tag by hand and attaches `BenchKit-<version>.zip` and `BenchKit-<version>.zip.sha256`, either the local build or the artifact. The two are the same bytes only if built from the same commit with the same git version, so attach one pair and keep its hash.
