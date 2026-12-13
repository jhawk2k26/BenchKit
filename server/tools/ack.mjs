#!/usr/bin/env node
// Marks pulled results exported on the server (which drops their JSON there).
// Runs only after the pull request holding them exists. Reads --ids (from pull-pending.mjs).
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

export async function ack({ baseUrl, token, ids, fetchImpl = fetch }) {
  let acked = 0;
  for (let i = 0; i < ids.length; i += 500) {
    const res = await fetchImpl(new URL('/v1/export/ack', baseUrl), {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json', 'user-agent': 'BenchKit-share-pull' },
      body: JSON.stringify({ ids: ids.slice(i, i + 500) }),
    });
    if (res.status !== 200) throw new Error(`ack answered ${res.status}: ${(await res.text()).slice(0, 200)}`);
    acked += (await res.json()).acked;
  }
  return acked;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const i = process.argv.indexOf('--ids');
  const { ids } = JSON.parse(readFileSync(i > 0 ? process.argv[i + 1] : 'share-ids.json', 'utf8'));
  if (!ids.length) { console.log('nothing to ack'); process.exit(0); }
  const n = await ack({ baseUrl: process.env.BENCHKIT_SHARE_BASE_URL, token: process.env.BENCHKIT_EXPORT_TOKEN, ids });
  console.log(`acked ${n} of ${ids.length}`);
}
