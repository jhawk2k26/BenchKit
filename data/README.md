# data

- `tools.json`: optional third-party tools. `source` is `winget` (installed by `wingetId`), `url` (downloaded from the publisher's official URL into `tools/<id>/`, never committed) or `detect` (found by uninstall `DisplayName` regex, never installed). `commercialUse` is `true`, `false`, `ask` (contact the publisher) or `unverified`.
- `profiles/*.json`: hardware classes. The lowest `priority` whose every non-null `match` field fits wins; `generic-safe` matches everything. `cpuName` is a case-insensitive regex. `x3d` is `none`, `single` or `dual`. `tweaks`, `toolDefaults`, `recipeOverrides` are filled in later phases. `scoreBand` comes from shared data only, never guessed.
