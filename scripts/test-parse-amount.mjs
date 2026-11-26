// Run: node scripts/test-parse-amount.mjs   (Node 22.6+ strips TypeScript types)
import assert from 'node:assert/strict';
import { parseAmount } from '../frontend/lib/parseAmount.ts';

const cases = [
  ['1,250.00', 1250], ['1.250,00', 1250], ['1 250,00', 1250], ['1 250,00', 1250], ['1250', 1250],
  ["1'250.50", 1250.5], ['1.250', 1250], ['1,250', 1250], ['12,5', 12.5], ['12.5', 12.5], ['0.250', 0.25],
  ['1.234.567,89', 1234567.89], ['1,234,567.89', 1234567.89], ['$ 1,250.00', 1250], ['€1.250,00', 1250],
  ['PKR 50,000', 50000], ['-1,250.50', -1250.5], ['(1,250)', -1250], ['١٬٢٥٠٫٥٠', 1250.5], ['۱۲۵۰', 1250],
  ['١٢٥٠', 1250], ['', null], ['abc', null], [null, null], [42, 42],
];
let failed = 0;
for (const [input, want] of cases) {
  try { assert.equal(parseAmount(input), want); console.log('ok  ', JSON.stringify(input), '->', want); }
  catch { failed++; console.log('FAIL', JSON.stringify(input), 'got', parseAmount(input), 'want', want); }
}
console.log(failed ? `${failed} failed` : `all ${cases.length} passed`);
process.exit(failed ? 1 : 0);
