# Sharing a result (client side)

Nothing leaves the PC unless you press Share after seeing the exact JSON (PLAN rule 4).

## What is sent

`ConvertTo-BenchKitShare` (CLI `share-json`, GUI Share tab) prints exactly the text Share sends. It is built from a whitelist, `schema/share.schema.json`:

- BenchKit version, run date (UTC date only), status, recipe id, hardware class id.
- CPU model name, vendor, core and thread counts, P/E cores, X3D, desktop or laptop; up to four GPUs by model name, vendor and generation.
- Per step: id, kind, tool id, short settings (numbers, booleans, short tokens), status, score, duration, peak CPU and GPU temperature.
- Sensor source and peaks, the WHEA event count, the ids of run tweaks that were applied, and how many background apps were closed with the session load before and after.
- `submissionId`: a SHA-256 prefix of the start time, recipe, class and CPU name, so the server can drop repeats. It contains nothing readable.

Never sent: notes, step messages, reasons, sensor warnings, WHEA event text, file paths, background app names, the time of day, serial numbers, user or PC name, MAC or IP addresses. As a second guard the final text is refused if it looks like it holds a path, an IP or MAC address, an e-mail, a product key, the Windows user name or PC name, non-ASCII text, or is over `maxBytes`.

Aborted runs are never offered or sent.

## Where it goes

`data/config.json` `share.submitUrl`. It is empty until the Phase 7 Worker is deployed, and then Share says sharing is not live and sends nothing. Overrides, for testing: the `BENCHKIT_SHARE_URL` environment variable, or `-Endpoint`. Only `https`, or plain `http` to `localhost` / `127.0.0.1`.

Windows PowerShell 5.1 gets TLS 1.2 added to its protocols for the call, and `-UseBasicParsing` (since the December 2025 update, KB5074596, 5.1 otherwise stops to ask before parsing a response).

## Server contract

The server itself (Worker, D1, moderation pull request, baselines) is in [share-server.md](share-server.md).

`POST <submitUrl>`, body = the JSON, `Content-Type: application/json; charset=utf-8`, `User-Agent: BenchKit/<version>`, no redirects followed.

| Answer | Client does |
| --- | --- |
| 2xx | Sent. Logged in `state/share.json`. |
| 409 | Duplicate: the server has it. Logged as shared. |
| 408, 429, 5xx, no answer | Queued in `outbox/<submissionId>.json`; retried at the start of the next run. |
| other 4xx | Rejected. The JSON body's `error` text (if any) is shown. Not kept. |

The Cloudflare rate-limit binding does not answer 429 by itself; the Worker must (checked 2026-12-13, developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit).

## Asking

- Console: after a finished run, `Invoke-BenchKitRun` shows the JSON and asks once: Share, Not now (default) or Never ask. Only when a submit URL is set and someone can answer. `-Share Never` skips it.
- GUI: a finished run shows a "Share this result?" bar on the Run tab. "Review and share" opens the Share tab with that run's JSON; Share asks one more yes before sending. The Share tab follows the run picked on the Report tab. "After each run, offer to share it" turns the offer off and on (stored in `state/share.json`).
- `Send-BenchKitResult` on its own asks with the whole JSON in the confirmation (ConfirmImpact High).

## Outbox

`outbox/*.json` holds exactly the text to send. `Send-BenchKitOutbox` (CLI `outbox`, GUI "Send outbox now") sends them oldest first, stops at the first one with no answer (offline), and drops ones older than `outboxMaxAgeDays`. `-WhatIf` lists them.

## Trying it against a local mock

```powershell
. .\tests\ShareMock.ps1
$mock = Start-BenchKitShareMock -Status 201 -LogPath "$env:TEMP\benchkit-mock.jsonl"
$env:BENCHKIT_SHARE_URL = $mock.Url
.\BenchKit.ps1 share -Path (Get-ChildItem .\results\*.json | Select-Object -Last 1).FullName
Get-Content "$env:TEMP\benchkit-mock.jsonl"
Stop-BenchKitShareMock -Mock $mock
```

For the GUI, run those lines and then `.\BenchKit.ps1 gui` in the same elevated PowerShell: a relaunch through UAC starts with a fresh environment and loses `BENCHKIT_SHARE_URL`. `-Status 503, 201` shows the outbox path.
