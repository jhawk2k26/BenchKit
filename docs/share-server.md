# Share server (Phase 7)

Where shared results go, how they get moderated, and how `baselines.json` is built. The client side is in [share.md](share.md).

```
BenchKit (Share) --POST /v1/results--> Worker + D1 (pending)
GitHub Action, daily --GET /v1/export--> pull request "Shared results <day>" --> owner merges
merge to main --> Action rebuilds baselines.json + table --> GitHub Pages --> BenchKit
```

## Pieces

| Piece | Where | What it does |
| --- | --- | --- |
| Worker | `server/src/index.js`, `server/wrangler.jsonc` | `POST /v1/results`: checks Content-Type, the per-IP rate limit, size (`MAX_BYTES`, 64 KB), UTF-8 JSON, `schema/share.schema.json`, a personal-data guard (e-mail, IP, MAC, paths, product keys, URLs), a future `runDate`, duplicates, and the global daily cap (`DAILY_CAP`, 500). Stores the JSON as pending. Nothing it accepts is public. |
| D1 table | `server/migrations/0001_submissions.sql` | `submissions`: id, UTC day received, status, the JSON (cleared once exported). No IP, no user agent, no time of day. |
| Rate limit | `ratelimits` in `wrangler.jsonc` | Workers Rate Limiting binding, 10 calls per minute per IP, per Cloudflare location (approximate by design). The key is a SHA-256 of the IP; the IP is never stored or logged. |
| Export | `GET /v1/export`, `POST /v1/export/ack` | Bearer `EXPORT_TOKEN` (a Worker secret, 32+ characters; without it export answers 503). Export lists pending rows; ack marks them exported and drops their JSON from D1. |
| Daily pull | `.github/workflows/share-pull.yml`, `server/tools/pull-pending.mjs`, `server/tools/ack.mjs` | 06:17 UTC: pulls up to 500 pending results, checks each again, writes `dataset/results/<day>/<id>.json`, opens one PR, and only then acks them. |
| Baselines | `.github/workflows/baselines.yml`, `server/tools/build-baselines.mjs` | On merge: median and IQR (25th to 75th percentile) per class, recipe and step, only when n >= 5, from passed runs of unchanged recipes. Publishes `baselines.json` and an `index.html` table to GitHub Pages. |

Answers match the client contract in share.md: 201 accepted, 409 duplicate, 429 (rate limit: `Retry-After: 60`; daily cap: `Retry-After` until UTC midnight) and 5xx try later, other 4xx refused for good with an `error` text.

## Test locally

Needs Node 22 or newer.

```
cd server
npm ci
npm test                      # Worker in local workerd (D1, rate limit, cap, export), validator, Action scripts
```

Try it with the real client:

```
cd server
$t = node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
"EXPORT_TOKEN=$t" | Out-File .dev.vars -Encoding ascii
npx wrangler d1 migrations apply benchkit-share --local
npx wrangler dev --port 8787
# another PowerShell, repo root:
$env:BENCHKIT_SHARE_URL = 'http://127.0.0.1:8787/v1/results'
.\BenchKit.ps1 share -Path (Get-ChildItem .\results\*.json | Select-Object -Last 1).FullName
```

`.dev.vars` and `.wrangler/` are gitignored. Run PSScriptAnalyzer before `npm ci` or delete `server/node_modules` first: npm puts `.ps1` shims in `node_modules/.bin` and the analyzer would lint them.

## Deploy (the owner runs these; PLAN rule 8)

On the Cloudflare account that should own it. The free Workers plan covers this.

```
cd server
npm ci
npx wrangler login
# Already done on 2026-12-13: database benchkit-share created (id in wrangler.jsonc) and
# migration 0001 applied. On a fresh account instead run:
#   npx wrangler d1 create benchkit-share     (put the printed id in wrangler.jsonc)
#   npx wrangler d1 migrations apply benchkit-share --remote
node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
#   keep that token; paste it at the next prompt and again into GitHub below
npx wrangler secret put EXPORT_TOKEN
npx wrangler deploy
#   prints https://benchkit-share.<your-subdomain>.workers.dev
curl https://benchkit-share.<your-subdomain>.workers.dev/health
```

If `namespace_id` 7701 is already used by another rate limiter in the account, pick any other integer.

Then:

1. `data/config.json`: set `share.submitUrl` to `https://benchkit-share.<your-subdomain>.workers.dev/v1/results` and commit.
2. GitHub, this repository:
   - `gh variable set BENCHKIT_SHARE_BASE_URL --body https://benchkit-share.<your-subdomain>.workers.dev`
   - `gh secret set BENCHKIT_EXPORT_TOKEN` (paste the same token)
   - Settings > Actions > General > Workflow permissions: tick "Allow GitHub Actions to create and approve pull requests".
   - Settings > Pages > Build and deployment > Source: GitHub Actions.
3. Actions > "Share moderation pull" > Run workflow, to try it without waiting for 06:17 UTC.

Until step 2 is done, the daily job logs a notice and does nothing.

## Moderation

Each day with new results there is one PR, "Shared results <day>", labelled `shared-results`, with a table of class, recipe, CPU, GPU and scores. Merge it to publish; close it, or delete files from it first, to drop results. The server has already forgotten their JSON by then, so a closed PR is final. PRs opened by the Action's `GITHUB_TOKEN` do not start other workflows, so CI does not run on them; they only add data files.

After a merge, "Baselines and dataset page" publishes `https://<owner>.github.io/BenchKit/baselines.json` and the table at `https://<owner>.github.io/BenchKit/`.

## Hostname

Stay on the `workers.dev` address. Before moving to a custom domain, check that the zone's bot protection (Bot Fight Mode, challenges) does not challenge non-browser clients: BenchKit posts from PowerShell and cannot solve a challenge.

## Known limits

- The rate limit is per Cloudflare location and approximate; the daily cap is the hard stop. Two requests racing at the cap can both get in.
- The daily job takes at most 500 results per run; the rest wait for the next day (the PR says how many).
- The app does not download `baselines.json` yet (no "your score vs typical" view); that is client work for a later phase.
