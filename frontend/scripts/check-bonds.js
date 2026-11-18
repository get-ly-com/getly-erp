// Sanity checks for lib/bonds.ts against textbook answers. Run from frontend/: node scripts/check-bonds.js
const fs = require('fs');
const os = require('os');
const path = require('path');
const ts = require('typescript');
const src = fs.readFileSync(path.join(__dirname, '..', 'lib', 'bonds.ts'), 'utf8');
const out = ts.transpileModule(src, { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 } }).outputText;
const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'bonds-')), 'bonds.cjs');
fs.writeFileSync(file, out);
const b = require(file);

let failed = 0;
const near = (label, got, want, tol = 1e-4) => {
  const ok = Math.abs(got - want) <= tol;
  if (!ok) failed += 1;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${label}: ${got.toFixed(6)} (want ${want})`);
};
const bond = (o) => ({ id: 'x', name: 'x', identifier: null, issuer_type: 'treasury', rating: null, issue_date: null, purchase_date: '2020-01-01', purchase_price: 100, face: 100, spread_bp: 0, notes: null, day_count: 'act/act', frequency: 2, ...o });

// 1. Par bond on a coupon date priced at its coupon yield is 100
const par = bond({ coupon: 5, maturity: '2036-05-15' });
near('Par bond at its coupon yield', b.fromYield(par, 5, '2026-05-15').clean, 100, 1e-9);
near('Par bond yield from price 100', b.yieldFromPrice(par, 100, '2026-05-15'), 5, 1e-8);

// 2. Fabozzi: 20-year 9% semi-annual bond at 12% yield = 77.4306 (on a coupon date)
near('Fabozzi 20y 9% at 12%', b.fromYield(bond({ coupon: 9, maturity: '2046-05-15' }), 12, '2026-05-15').clean, 77.4306, 1e-3);

// 3. Annual 3-year 10% bond at 12%: price 95.1963, Macaulay 2.7287, modified 2.4364
const ann = bond({ coupon: 10, frequency: 1, maturity: '2029-05-15' });
const m3 = b.fromYield(ann, 12, '2026-05-15');
near('3y 10% annual at 12% price', m3.clean, 95.1963, 1e-3);
near('3y 10% annual Macaulay', m3.macaulay, 2.7287, 1e-3);
near('3y 10% annual modified', m3.modified, 2.7287 / 1.12, 1e-3);

// 4. Zero coupon: Macaulay duration equals its life in years
const z = bond({ coupon: 0, frequency: 0, maturity: '2031-05-15', issue_date: '2026-05-15' });
const mz = b.fromYield(z, 4, '2026-05-15');
near('Zero Macaulay = years', mz.macaulay, b.days('2026-05-15', '2031-05-15') / 365.25, 1e-9);

// 5. Accrued interest, actual/actual: 4% semi, half way through a 184-day period = 1.0
near('Act/act accrued', b.schedule(bond({ coupon: 4, maturity: '2036-11-15' }), '2026-08-15').accrued, 1.0, 1e-9);
// 6. Accrued, 30/360 (Fabozzi): 6% semi, from 1 Mar to 17 Jul = 136 days = 2.2667
near('30/360 accrued', b.schedule(bond({ coupon: 6, maturity: '2036-09-01', day_count: '30/360' }), '2026-07-17').accrued, 6 / 2 * 136 / 180, 1e-9);

// 7. Month end rule: a 31 Oct maturity pays on 30 Apr and 31 Oct
const dates = b.couponDates('2028-10-31', 2, '2026-11-07');
console.log(dates.join(' ') === '2026-10-31 2027-04-30 2027-10-31 2028-04-30 2028-10-31' ? 'ok   Month end coupon dates' : (failed++, `FAIL Month end coupon dates ${dates}`));

// 8. Yield round trip mid-period with a fractional first period
const mid = bond({ coupon: 4.125, maturity: '2028-10-31' });
const p = b.fromYield(mid, 4.51, '2026-11-07').clean;
near('Yield round trip', b.yieldFromPrice(mid, p, '2026-11-07'), 4.51, 1e-8);

// 9. Duration check against a 1bp bump
const up = b.fromYield(mid, 4.52, '2026-11-07').dirty, dn = b.fromYield(mid, 4.50, '2026-11-07').dirty;
const mm = b.fromYield(mid, 4.51, '2026-11-07');
near('Modified duration vs bump', (dn - up) / (2 * 0.0001) / mm.dirty, mm.modified, 1e-4);
near('Convexity vs bump', (up + dn - 2 * mm.dirty) / (0.0001 ** 2) / mm.dirty, mm.convexity, 1e-2);

// 10. Flat 5% par curve: spot rates are 5%, and a par bond prices at 100 off the curve
const flat = b.bootstrap(['1M', '3M', '6M', '1Y', '2Y', '3Y', '5Y', '7Y', '10Y', '20Y', '30Y'].map((tenor) => ({ tenor, yld: 5 })));
near('Flat curve 10y spot', b.spotAt(flat, 10), 5, 1e-9);
near('Flat curve 30y spot', b.spotAt(flat, 30), 5, 1e-9);
const p10 = bond({ coupon: 5, maturity: '2036-05-15' });
near('Par bond off a flat curve', b.priceOffCurve(p10, flat, '2026-05-15').clean, 100, 0.02); // act/365.25 vs half-year periods

// 11. Upward curve: bootstrapped spot above par at the long end
const curve = b.bootstrap([{ tenor: '6M', yld: 4.23 }, { tenor: '1Y', yld: 4.33 }, { tenor: '2Y', yld: 4.51 }, { tenor: '5Y', yld: 4.64 }, { tenor: '10Y', yld: 4.86 }, { tenor: '30Y', yld: 5.26 }]);
console.log(b.spotAt(curve, 30) > 5.26 ? 'ok   Spot above par on a rising curve' : (failed++, 'FAIL spot vs par'));
// A 2y bond with the 2y par coupon prices at about 100 off the bootstrapped curve
near('2y par bond off real curve', b.priceOffCurve(bond({ coupon: 4.51, maturity: '2028-11-07' }), curve, '2026-11-07').clean, 100, 0.03);

// 12. Shock table: +100bp loses roughly duration x 1%, with convexity making the -100 gain bigger
const tbl = b.shockTable([bond({ coupon: 4.51, maturity: '2036-11-07', face: 1e6 })], curve, '2026-11-07', [-100, 100]);
console.log(Math.abs(tbl[0].change) > Math.abs(tbl[1].change) ? `ok   Convexity: -100bp ${tbl[0].pct.toFixed(2)}%, +100bp ${tbl[1].pct.toFixed(2)}%` : (failed++, 'FAIL convexity'));

console.log(failed ? `\n${failed} check(s) failed` : '\nAll checks passed');
process.exit(failed ? 1 : 0);
