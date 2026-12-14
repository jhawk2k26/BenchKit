# Your score vs typical

```powershell
.\BenchKit.ps1 typical -Path .\results\<stamp>.json            # Compare-BenchKitBaseline
Get-BenchKitResult -Last 1 | Compare-BenchKitBaseline | Format-Table Step, Value, Median, DiffPct, Band, Verdict, Samples
Compare-BenchKitBaseline -Path .\results\<stamp>.json -Refresh # download now, even if the cache is fresh
Compare-BenchKitBaseline -Path .\results\<stamp>.json -Offline # never download
```

The same rows show on the Report tab ("vs typical", below the run list) and in the HTML report ("Your score vs typical"), for every run that has scores.

## Where the numbers come from

`baselines.json` is built by `server/tools/build-baselines.mjs` (`.github/workflows/baselines.yml`) from the reviewed results in `dataset/results/`, and published to GitHub Pages. Only passed runs of unchanged recipes count, and only steps that passed with a score. Groups are keyed by hardware class, recipe and step. A group is published once it has `minSamples` (5) results.

```json
{
  "schemaVersion": 1, "generatedAt": "...", "minSamples": 5, "resultsTotal": 0, "resultsCounted": 0,
  "baselines": [ { "class": "amd-zen5", "recipe": "quick", "step": "cb-multi", "kind": "cinebench", "tool": "cinebench",
                   "unit": "pts", "higherIsBetter": true, "n": 12, "median": 1000, "p25": 900, "p75": 1100, "iqr": 200,
                   "peakCpuTempC": { "median": 80, "p75": 84 } } ],
  "waiting":   [ { "class": "amd-zen5", "recipe": "quick", "step": "yc-bench", "n": 3 } ]
}
```

## Download and cache

- URL: `data/config.json` `share.baselinesUrl` (`https://jhawk2k26.github.io/BenchKit/baselines.json`). The `BENCHKIT_BASELINES_URL` environment variable overrides it. It must be `https`, plain `http` to localhost, or a `file:` URL (an offline copy, or tests).
- A plain GET with `User-Agent: BenchKit/<version>`. Nothing about the PC or its results is sent.
- Cached in `state/baselines.json` with the URL and download time. A copy younger than `baselinesMaxAgeHours` (24) is used without asking the network. `-Refresh`, and the "Download latest" button, download anyway.
- Timeout `baselinesTimeoutSec` (10 s). If the download fails, or the answer is not baselines.json schema 1 (a captive portal page, say), the cached copy is used however old. With no copy, every row says No data. A damaged cache file is ignored. None of this throws into a run, a report or the window.
- The window looks it up in a runspace of its own, so a slow download never freezes it and never blocks a run, install or tweak.

## Matching

1. Same class, recipe and step, with the same unit and direction, and at least `max(5, minSamples)` results.
2. Else the same class and step in another recipe, with the same unit and direction (the group with the most results). The Note says which recipe.
3. Else No data. The Note says how many results the group has so far, when `waiting` lists it.

The class (for example `intel-raptor-lake`) is the only hardware key the baselines carry: there is no per-model grouping, so there is nothing more specific to fall back from, and a different class is never used.

## The columns

| Column | Meaning |
|---|---|
| Value | your score and unit |
| Median, P25, P75 | the group's median and middle half |
| DiffPct | `100 * (value - median) / median`, one decimal. Its sign is the raw difference: for y-cruncher seconds, negative is faster. |
| Band | the quarter of the shared results your value falls in, best first: Top 25%, Upper middle, Lower middle, Bottom 25%. Uses the metric's direction. |
| Verdict | Typical inside the middle half, else Better than typical or Worse than typical, using the metric's direction |
| Samples | results in the group |
| Match | Exact, or `Recipe <id>` for the fallback |

The baselines publish quartiles only, so Band is as precise as a percentile can be from them.
