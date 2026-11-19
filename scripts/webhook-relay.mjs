// Replays signed webhook requests (from integrations.signed_request(delivery_id), service role)
// to a local receiver, byte for byte. Usage: node scripts/webhook-relay.mjs requests.json [url]
// requests.json is the JSON array returned by: select json_agg(integrations.signed_request(id)) ...
import fs from 'node:fs';

const [file, target = 'http://localhost:4599/hook'] = process.argv.slice(2);
const list = JSON.parse(fs.readFileSync(file, 'utf8'));
let failed = 0;
for (const r of list) {
  const res = await fetch(target, { method: 'POST', headers: r.headers, body: r.body });
  console.log(`${r.headers['X-Webhook-Event']} -> ${res.status} ${await res.text()}`);
  if (!res.ok) failed++;
}
process.exit(failed ? 1 : 0);
