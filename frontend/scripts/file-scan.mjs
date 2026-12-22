// The platform file scanner on the command line, for a server, a website folder or this repository.
//   node frontend/scripts/file-scan.mjs <folder> [--deep] [--json] [--ext php,js] [--skip uploads/] [--find "text"]
// Ends with code 1 when something looks malicious, 2 when files could not be checked, 0 otherwise.
import { register } from 'node:module';
import path from 'node:path';
import { parseArgs } from 'node:util';

register('../tests/_alias-hooks.mjs', import.meta.url);
const { scanFile } = await import('../lib/malware/engine.ts');
const { DEFAULT_SETTINGS } = await import('../lib/malware/types.ts');
const { listFolder, readFromFolder } = await import('../lib/malware/server.ts');

const { values, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    deep: { type: 'boolean', default: false }, json: { type: 'boolean', default: false },
    ext: { type: 'string', default: '' }, skip: { type: 'string', multiple: true, default: [] }, find: { type: 'string', multiple: true, default: [] }
  }
});
if (positionals.length !== 1) {
  console.error('Usage: node file-scan.mjs <folder> [--deep] [--json] [--ext php,js] [--skip path] [--find text]');
  process.exit(2);
}
const root = path.resolve(positionals[0]);
const settings = {
  ...DEFAULT_SETTINGS, extensions: values.ext.split(',').filter(Boolean),
  skipPaths: [...DEFAULT_SETTINGS.skipPaths, ...values.skip], customStrings: values.find
};
const listing = await listFolder(root, settings, Infinity, Infinity);
const found = [];
const notChecked = [...listing.notListed];
for (const { path: item } of listing.items) {
  try {
    const results = await scanFile(await readFromFolder(root, item, 100 * 1024 * 1024), values.deep ? 'deep' : 'normal', settings);
    found.push(...results.filter((r) => r.verdict !== 'clean'));
    notChecked.push(...results.filter((r) => r.partial).map((r) => ({ path: r.path, error: r.partial })));
  } catch (err) {
    notChecked.push({ path: item, error: err.message });
  }
}
const malicious = found.filter((r) => r.verdict === 'malicious');
if (values.json) console.log(JSON.stringify({ files: listing.items.length, leftOut: listing.skipped, found, notChecked }, null, 2));
else {
  for (const r of [...malicious, ...found.filter((x) => x.verdict === 'suspicious')]) {
    console.log(`\n${r.verdict === 'malicious' ? 'LIKELY MALICIOUS' : 'NEEDS A LOOK'}  ${r.path}`);
    for (const f of r.findings) console.log(`  [${f.severity}] ${f.title}${f.line ? `, line ${f.line}` : ''}: ${f.why}`);
  }
  for (const n of notChecked) console.log(`NOT FULLY CHECKED  ${n.path}: ${n.error}`);
  console.log(`\n${listing.items.length} files checked, ${listing.skipped} files or folders left out, ${malicious.length} likely malicious, ${found.length - malicious.length} need a look, ${notChecked.length} not fully checked`);
}
process.exitCode = malicious.length ? 1 : notChecked.length || !listing.complete ? 2 : 0;
