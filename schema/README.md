JSON Schemas for BenchKit files.

- `result.schema.json`: `results/<timestamp>.json` from `Invoke-BenchKitRun` (draft-07).
- `share.schema.json`: what Share sends (`ConvertTo-BenchKitShare`, draft-07). A whitelisted subset of a result; the share Worker (`server/`) and the daily pull Action validate submissions against it.
