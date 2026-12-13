import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

export const here = (p) => fileURLToPath(new URL(p, import.meta.url));
export const sample = () => JSON.parse(readFileSync(here('./fixtures/share-sample.json'), 'utf8'));
export const schema = () => JSON.parse(readFileSync(here('../../schema/share.schema.json'), 'utf8'));

// A fresh valid submission with its own id.
let n = 0;
export function make(mutate) {
  const s = sample();
  n += 1;
  s.submissionId = (n.toString(16).padStart(8, '0') + 'a'.repeat(24)).slice(0, 32);
  if (mutate) mutate(s);
  return s;
}
