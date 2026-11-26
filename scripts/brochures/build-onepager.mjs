// Builds the one-page brochure engine: one HTML file that renders any trade x country page
// (1,339 trades x 214 countries) in the country's language, with a QR code and contact email.
//   node scripts/brochures/build-onepager.mjs      -> scripts/brochures/out-one/index.html
//   open index.html?t=<trade code>&c=<country code>[&l=<language>]
// Sources: industry-screens.json, landing-templates.json (trade list), countries.txt (from accounting.country_packs),
// i18n/<lang>.json (page wording), i18n/trades/<lang>.json (optional local trade names: { code: name }).
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const read = (p) => JSON.parse(fs.readFileSync(path.join(root, p), 'utf8'));
const screens = read('frontend/public/data/industry-screens.json');
const landing = read('frontend/public/data/landing-templates.json');
const buildSrc = fs.readFileSync(path.join(here, 'build.mjs'), 'utf8');
const pick = (re) => buildSrc.match(re)[0];
const ICONS = pick(/const I = \{[\s\S]*?\n\};/);
const RULES = pick(/const RULES = \[[\s\S]*?\n\];/);
const GROUP = pick(/const GROUP = \{[\s\S]*?\n\};/);
const ACR = pick(/const ACR = new Set\(\[[^\]]*\]\);/);

const codes = Object.keys(screens).filter((c) => landing[c]).sort();
const groups = [...new Set(codes.map((c) => c.split('.')[0]))];
const score = (s) => s.fields.reduce((a, f) => a + 2 + (f.options ? 3 + f.options.length : 0), 0);
// compact trade rows: [code, hue, nRecords, nFields, nTerms, [[name, listLabel, [options], total] x3]]
const trades = codes.map((code) => {
  const S = screens[code];
  const top = S.map((s, i) => [score(s), i]).slice(0, 6).sort((a, b) => b[0] - a[0]).slice(0, 3).map((x) => x[1]).sort((a, b) => a - b).map((i) => S[i]);
  const terms = new Set(S.flatMap((s) => s.fields.flatMap((f) => f.options || [])));
  terms.delete('Other');
  return [code, Math.round((groups.indexOf(code.split('.')[0]) * 360) / groups.length + 340) % 360, S.length, S.reduce((a, s) => a + s.fields.length, 0), terms.size,
    top.map((s) => { const f = s.fields.find((x) => x.options); return [s.name, f ? f.label.replace(/\s*\([^)]*\)\s*$/, '') : '', f ? f.options.filter((o) => o !== 'Other').slice(0, 5) : s.fields.slice(0, 4).map((x) => x.label.replace(/\s*\([^)]*\)\s*$/, '')), s.balance?.label || '']; })];
});

const countries = fs.readFileSync(path.join(here, 'countries.txt'), 'utf8').trim().split(/\r?\n/).map((l) => l.split('|'));
const i18n = {};
for (const f of fs.readdirSync(path.join(here, 'i18n'))) if (f.endsWith('.json')) i18n[f.slice(0, -5)] = JSON.parse(fs.readFileSync(path.join(here, 'i18n', f), 'utf8'));
const keys = Object.keys(i18n.en);
for (const [l, t] of Object.entries(i18n)) { const miss = keys.filter((k) => !t[k]); if (miss.length) { console.warn(`i18n ${l}: missing ${miss.join(', ')} (English used)`); } }
const tnames = {};
const tdir = path.join(here, 'i18n', 'trades');
if (fs.existsSync(tdir)) for (const f of fs.readdirSync(tdir)) if (f.endsWith('.json')) tnames[f.slice(0, -5)] = JSON.parse(fs.readFileSync(path.join(tdir, f), 'utf8'));
const qr = fs.readFileSync(path.join(here, 'qrcode.js'), 'utf8');

const css = `
@page { size: A4; margin: 0; }
* { box-sizing: border-box; margin: 0; padding: 0; }
:root { --ink: #0d1330; --ink-2: #47506b; --ink-3: #8a91a8; --line: #e3e7f2; --blue: #1557ff; --blue-deep: #0d3fd1; --blue-soft: #eaf0ff; }
html { background: #cfd4e3; }
body { font-family: var(--font, 'Plus Jakarta Sans'), 'Plus Jakarta Sans', 'Noto Sans', 'Segoe UI', system-ui, sans-serif; color: var(--ink); font-size: 12px; line-height: 1.45; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
.bar { max-width: 794px; margin: 14px auto 0; display: flex; gap: 8px; align-items: center; flex-wrap: wrap; font: 13px 'Segoe UI', system-ui, sans-serif; }
.bar a, .bar button, .bar select { font: inherit; padding: 7px 12px; border-radius: 8px; border: 1px solid #b9c0d6; background: #fff; color: var(--ink); text-decoration: none; cursor: pointer; }
.bar button { background: var(--blue); color: #fff; border-color: var(--blue); margin-inline-start: auto; }
.sheet { --acc: oklch(0.6 0.22 var(--hue)); --acc-soft: oklch(0.95 0.045 var(--hue)); width: 794px; height: 1123px; margin: 14px auto 30px; position: relative; overflow: hidden; display: flex; flex-direction: column; padding: 34px 40px 0;
  background: radial-gradient(460px 320px at 0% 0%, var(--acc-soft), transparent 70%), radial-gradient(420px 300px at 100% 38%, var(--blue-soft), transparent 70%), #fff; }
[dir=rtl] .sheet { background: radial-gradient(460px 320px at 100% 0%, var(--acc-soft), transparent 70%), radial-gradient(420px 300px at 0% 38%, var(--blue-soft), transparent 70%), #fff; }
@media print { html { background: none; } .bar { display: none; } .sheet { margin: 0; } }
.top { display: flex; justify-content: space-between; align-items: center; }
.brand { display: flex; align-items: center; gap: 8px; font: 800 19px 'Plus Jakarta Sans', sans-serif; letter-spacing: -0.02em; direction: ltr; }
.brand i { width: 19px; height: 19px; border-radius: 6px; background: var(--blue); position: relative; }
.brand i::after { content: ''; position: absolute; right: -3px; top: -3px; width: 8px; height: 8px; border-radius: 50%; background: var(--acc); border: 2px solid #fff; }
.chips { display: flex; gap: 6px; }
.chip { font-size: 11px; font-weight: 700; padding: 5px 11px; border-radius: 99px; background: #fff; border: 1px solid var(--line); }
.chip.d { background: var(--ink); color: #fff; border-color: var(--ink); direction: ltr; }
.eb { margin-top: 30px; font-size: 10.5px; font-weight: 700; letter-spacing: 0.1em; text-transform: uppercase; color: var(--blue); }
.tl { margin-top: 12px; font-size: 11px; font-weight: 700; color: var(--ink-3); }
.trade { font-weight: 800; font-style: italic; letter-spacing: -0.03em; line-height: 1.04; color: var(--acc); font-size: 58px; overflow-wrap: break-word; margin-top: 2px; }
.trade.m { font-size: 44px; } .trade.x { font-size: 33px; }
.trade small { display: block; font: 600 12px 'Plus Jakarta Sans', sans-serif; font-style: normal; letter-spacing: 0; color: var(--ink-3); margin-top: 6px; direction: ltr; text-align: start; }
h1 { font-size: 27px; font-weight: 800; letter-spacing: -0.02em; line-height: 1.2; margin-top: 14px; text-wrap: balance; }
.sub { font-size: 13.5px; color: var(--ink-2); max-width: 600px; margin-top: 8px; text-wrap: pretty; }
.stats { display: grid; grid-template-columns: repeat(3, 1fr); gap: 12px; margin-top: 22px; }
.stat { background: var(--blue-soft); border-radius: 14px; padding: 13px 16px; }
.stat b { font: 800 38px 'Plus Jakarta Sans', sans-serif; letter-spacing: -0.03em; color: var(--blue); display: block; line-height: 1.05; direction: ltr; text-align: start; }
.stat span { font-size: 11.5px; font-weight: 600; color: var(--ink-2); }
.st { font-size: 13px; font-weight: 800; margin: 22px 0 9px; }
.recs { display: grid; grid-template-columns: repeat(3, 1fr); gap: 12px; direction: ltr; font-family: 'Plus Jakarta Sans', sans-serif; }
.rec { background: #fff; border: 1px solid var(--line); border-radius: 13px; padding: 12px; box-shadow: 0 6px 18px rgba(13, 19, 48, 0.06); display: flex; flex-direction: column; min-width: 0; }
.rec .h { display: flex; gap: 8px; align-items: center; font-weight: 800; font-size: 12.5px; line-height: 1.2; min-height: 30px; }
.ic { width: 30px; height: 30px; border-radius: 9px; display: grid; place-items: center; flex: none; background: oklch(0.95 0.045 var(--t)); color: oklch(0.5 0.19 var(--t)); }
.ic svg { width: 16px; height: 16px; fill: none; stroke: currentColor; stroke-width: 1.9; stroke-linecap: round; stroke-linejoin: round; }
.rec small { font-size: 9.5px; font-weight: 700; color: var(--ink-3); margin: 9px 0 5px; display: block; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.rec .o { display: flex; flex-wrap: wrap; gap: 4px; max-height: 50px; overflow: hidden; }
.rec .o span { font-size: 10px; font-weight: 600; padding: 3px 7px; border-radius: 6px; border: 1px solid var(--line); white-space: nowrap; }
.rec .o span.on { background: var(--ink); color: #fff; border-color: var(--ink); }
.rec .t { margin-top: auto; }
.rec .t span { display: block; margin-top: 10px; padding: 6px 9px; border-radius: 8px; background: var(--blue-soft); color: var(--blue-deep); font-size: 10px; font-weight: 700; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.land { margin-top: 20px; background: var(--ink); color: #fff; border-radius: 16px; padding: 16px 20px; display: grid; grid-template-columns: 200px 1fr; gap: 18px; align-items: center; }
.land small { font-size: 10px; font-weight: 700; letter-spacing: 0.06em; text-transform: uppercase; color: rgba(255, 255, 255, 0.6); display: block; }
.land .cn { font-size: 23px; font-weight: 800; letter-spacing: -0.02em; line-height: 1.15; margin-top: 4px; }
.facts { display: grid; grid-template-columns: repeat(auto-fit, minmax(110px, 1fr)); gap: 10px; }
.fact { border-inline-start: 2px solid var(--acc); padding-inline-start: 10px; }
.fact b { display: block; font-size: 15px; font-weight: 800; margin-top: 1px; }
.also { margin-top: 12px; font-size: 11.5px; color: var(--ink-2); }
.cta { margin: auto -40px 0; padding: 22px 40px 20px; background: var(--blue); color: #fff; display: grid; grid-template-columns: 1fr auto; gap: 26px; align-items: center; }
.cta h2 { font-size: 11px; font-weight: 700; letter-spacing: 0.1em; text-transform: uppercase; color: rgba(255, 255, 255, 0.75); margin-bottom: 7px; }
.cta ol { list-style: none; display: grid; gap: 5px; }
.cta li { display: flex; gap: 9px; align-items: baseline; font-size: 13px; font-weight: 600; }
.cta li i { font: 800 10.5px 'Plus Jakarta Sans', sans-serif; width: 19px; height: 19px; border-radius: 50%; background: #fff; color: var(--blue); display: grid; place-items: center; flex: none; }
.cta .mail { margin-top: 13px; font-size: 11.5px; font-weight: 600; color: rgba(255, 255, 255, 0.85); }
.cta .mail b { display: block; font: 800 25px 'Plus Jakarta Sans', sans-serif; letter-spacing: -0.02em; color: #fff; direction: ltr; text-align: start; }
.cta .demo { font-size: 11.5px; margin-top: 5px; color: rgba(255, 255, 255, 0.85); }
.qr { text-align: center; direction: ltr; }
.qr div { background: #fff; padding: 9px; border-radius: 13px; width: 130px; height: 130px; }
.qr svg { width: 112px; height: 112px; display: block; }
.qr small { display: block; font-size: 10px; font-weight: 600; margin-top: 6px; color: rgba(255, 255, 255, 0.85); }
.qr b { font: 800 15px 'Plus Jakarta Sans', sans-serif; display: block; }
.note { position: absolute; inset-inline-end: 40px; top: 70px; font-size: 9.5px; color: var(--ink-3); }
/* picker */
.pick { max-width: 720px; margin: 60px auto; background: #fff; border-radius: 20px; padding: 36px; font-family: 'Plus Jakarta Sans', 'Segoe UI', sans-serif; }
.pick h1 { font-size: 34px; margin: 0 0 8px; } .pick p { color: var(--ink-2); font-size: 15px; margin-bottom: 22px; }
.pick label { display: block; font-size: 12px; font-weight: 700; margin: 14px 0 6px; }
.pick input { width: 100%; font: inherit; font-size: 15px; padding: 11px 13px; border: 1px solid #b9c0d6; border-radius: 10px; }
.pick button { margin-top: 22px; font: inherit; font-size: 16px; font-weight: 800; padding: 13px 26px; border: 0; border-radius: 12px; background: var(--blue); color: #fff; cursor: pointer; }
`;

const js = `
${ICONS}
${RULES}
${GROUP}
${ACR}
const T = ${JSON.stringify(trades)};
const C = ${JSON.stringify(countries)};
const L = ${JSON.stringify(i18n)};
const TN = ${JSON.stringify(tnames)};
const EMAIL = 'care@get-ly.com', SITE = 'get-ly.com';
const TINTS = [262, 300, 160, 55, 20, 200];
// the typeface each region knows: [family, weights available on Google Fonts]
const W4 = '400;600;700;800';
const FONT = { ar: ['Cairo', W4], fa: ['Vazirmatn', W4], he: ['Heebo', W4], ja: ['Zen Kaku Gothic New', '400;500;700;900'], ko: ['Nanum Gothic', '400;700;800'], zh: ['Noto Sans SC', W4], 'zh-Hant': ['Noto Sans TC', W4], th: ['Kanit', W4], bn: ['Hind Siliguri', '400;600;700'], ne: ['Mukta', W4], ka: ['Noto Sans Georgian', W4], hy: ['Noto Sans Armenian', W4], km: ['Kantumruy Pro', '400;600;700'], lo: ['Noto Sans Lao', W4], my: ['Padauk', '400;700'], si: ['Noto Sans Sinhala', W4], am: ['Noto Sans Ethiopic', W4], el: ['Commissioner', W4], ru: ['Golos Text', W4], mn: ['Golos Text', W4], uk: ['Montserrat', W4], bg: ['Sofia Sans', W4], mk: ['Sofia Sans', W4], vi: ['Be Vietnam Pro', W4], pl: ['Lato', '400;700;900'], it: ['Titillium Web', '400;600;700;900'], tr: ['Rubik', W4], de: ['Barlow', W4], fr: ['Poppins', W4], es: ['Montserrat', W4], pt: ['Montserrat', W4], 'pt-BR': ['Montserrat', W4], nl: ['Work Sans', W4], sv: ['Figtree', W4], da: ['Figtree', W4], no: ['Figtree', W4], fi: ['Figtree', W4], hu: ['Sora', W4], cs: ['Outfit', W4], sk: ['Outfit', W4], ro: ['Manrope', W4], id: ['Plus Jakarta Sans', W4], ms: ['Plus Jakarta Sans', W4], sw: ['Ubuntu', '400;500;700'] };
// country overrides where a typeface is tied to the place
const CFONT = { IN: ['Poppins', W4], AR: ['Montserrat', W4], GB: ['Lato', '400;700;900'], US: ['Inter', W4], CA: ['Inter', W4], AU: ['Inter', W4], CH: ['Inter', W4], ZA: ['Ubuntu', '400;500;700'], NG: ['Ubuntu', '400;500;700'], KE: ['Ubuntu', '400;500;700'], PH: ['Poppins', W4], PK: ['Poppins', W4], SG: ['Poppins', W4] };
const RTL = new Set(['ar', 'fa', 'he']);
const esc = (s) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const title = (seg) => { const w = seg.split('_').map((x) => (ACR.has(x) ? x.toUpperCase() : x)).join(' '); return w.charAt(0).toUpperCase() + w.slice(1); };
const iconFor = (name) => { const n = name.toLowerCase(); for (const [re, k] of RULES) if (re.test(n)) return k; return 'clip'; };
const langOf = (c) => { const cc = c[0]; for (let l of c[4].split(',')) { if (l === 'zh' && ['TW', 'HK', 'MO'].includes(cc)) l = 'zh-Hant'; if (l === 'nb') l = 'no'; if (l === 'pt' && cc === 'BR' && L['pt-BR']) l = 'pt-BR'; if (L[l]) return l; } return 'en'; };
const langsOf = (c) => [...new Set([langOf(c), ...c[4].split(',').map((l) => (l === 'nb' ? 'no' : l)).filter((l) => L[l]), 'en'])];
const q = new URLSearchParams(location.search);
const app = document.getElementById('app');

function sheet(t, c, lang) {
  const s = { ...L.en, ...L[lang] };
  const [code, hue, nRec, nFld, nTerm, recs] = t;
  const [cc, cname, status, cur, , taxCode, taxRate, einv, pay] = c;
  const en = title(code.split('.')[2]);
  const local = TN[lang] && TN[lang][code];
  const name = local || en;
  let country = cname;
  try { country = new Intl.DisplayNames([lang], { type: 'region' }).of(cc === 'XK' ? 'XK' : cc) || cname; } catch (e) {}
  const nf = (n) => { try { return new Intl.NumberFormat(lang === 'zh-Hant' ? 'zh-TW' : lang, { numberingSystem: 'latn' }).format(n); } catch (e) { return String(n); } };
  const longest = Math.max(...name.split(' ').map((w) => w.length));
  const cls = name.length > 30 || longest > 16 ? 'x' : name.length > 17 || longest > 11 ? 'm' : '';
  const no = String(T.indexOf(t) + 1).padStart(4, '0');
  const ref = cc + '-' + no;
  const facts = [];
  if (status === 'v' && taxCode && taxRate !== '') facts.push([s.tax, taxCode.replace('_', ' ') + ' ' + nf(Number(taxRate)) + '%']);
  else if (status === 'v' && taxCode) facts.push([s.tax, taxCode.replace('_', ' ')]);
  if (cur) facts.push([s.cur, cur]);
  if (pay) facts.push([s.pay, s.yes]);
  if (s['e_' + einv]) facts.push([s.einv, s['e_' + einv]]);
  const code2 = qrcode(0, 'M'); code2.addData('https://' + SITE + '/?ref=' + ref); code2.make();
  const subject = encodeURIComponent('Getly: ' + en + ', ' + cname + ' [' + ref + ']');
  document.documentElement.lang = lang; document.documentElement.dir = RTL.has(lang) ? 'rtl' : 'ltr';
  const font = (lang === 'en' || !FONT[lang] ? CFONT[cc] : null) || FONT[lang] || ['Plus Jakarta Sans', W4];
  document.documentElement.style.setProperty('--font', "'" + font[0] + "'");
  if (font[0] !== 'Plus Jakarta Sans') { const f = document.createElement('link'); f.rel = 'stylesheet'; f.href = 'https://fonts.googleapis.com/css2?family=' + font[0].replace(/ /g, '+') + ':wght@' + font[1] + '&display=swap'; document.head.appendChild(f); }
  document.title = 'Getly: ' + en + ', ' + cname;
  return '<div class="bar"><a href="?">&larr; All brochures</a><select id="lg">' + langsOf(c).map((l) => '<option' + (l === lang ? ' selected' : '') + '>' + l + '</option>').join('') + '</select><button onclick="print()">Save as PDF</button></div>' +
  '<section class="sheet" style="--hue:' + hue + '"><div class="top"><div class="brand"><i></i>Getly</div><div class="chips"><span class="chip">' + esc(country) + '</span><span class="chip d">' + esc(ref) + '</span></div></div>' +
  '<div class="eb">' + esc(s.eyebrow) + '</div><div class="tl">' + esc(s.trade) + '</div><div class="trade ' + cls + '">' + esc(name) + (local ? '<small>' + esc(en) + '</small>' : '') + '</div>' +
  '<h1>' + esc(s.h) + '</h1><p class="sub">' + esc(s.sub) + '</p>' +
  '<div class="stats"><div class="stat"><b>' + nf(nRec) + '</b><span>' + esc(s.s1) + '</span></div><div class="stat"><b>' + nf(nFld) + '</b><span>' + esc(s.s2) + '</span></div><div class="stat"><b>' + nf(nTerm) + '</b><span>' + esc(s.s3) + '</span></div></div>' +
  '<div class="st">' + esc(s.rec) + '</div><div class="recs">' + recs.map((r, i) => '<div class="rec"><div class="h"><span class="ic" style="--t:' + TINTS[i * 2 % 6] + '"><svg viewBox="0 0 24 24">' + I[iconFor(r[0])] + '</svg></span>' + esc(r[0]) + '</div><small>' + esc(r[1] || 'Fields') + '</small><div class="o">' + r[2].map((o, j) => '<span' + (r[1] && j === (i + 1) % r[2].length ? ' class="on"' : '') + '>' + esc(o) + '</span>').join('') + '</div><div class="t"><span>' + esc(r[3]) + '</span></div></div>').join('') + '</div>' +
  '<div class="land"><div><small>' + esc(s.setup) + '</small><div class="cn">' + esc(country) + '</div></div><div class="facts">' + facts.map((f) => '<div class="fact"><small>' + esc(f[0]) + '</small><b>' + esc(f[1]) + '</b></div>').join('') + '</div></div>' +
  '<p class="also">' + esc(s.also) + (lang === 'en' ? '' : ' ' + esc(s.note)) + '</p>' +
  '<div class="cta"><div><h2>' + esc(s.how) + '</h2><ol><li><i>1</i>' + esc(s.st1) + '</li><li><i>2</i>' + esc(s.st2) + '</li><li><i>3</i>' + esc(s.st3) + '</li></ol><div class="mail">' + esc(s.write) + '<b>' + EMAIL + '</b></div><div class="demo">' + esc(s.demo) + '</div></div>' +
  '<a class="qr" href="mailto:' + EMAIL + '?subject=' + subject + '" style="color:inherit;text-decoration:none"><div>' + code2.createSvgTag({ cellSize: 4, margin: 0, scalable: true }) + '</div><small>' + esc(s.scan) + '</small><b>' + SITE + '</b></a></div></section>';
}

function picker() {
  document.title = 'Getly one-page brochures';
  const names = T.map((t) => title(t[0].split('.')[2]) + '  (' + t[0] + ')');
  app.innerHTML = '<div class="pick"><h1>Getly one-page brochures</h1><p>' + (T.length * C.length).toLocaleString('en') + ' pages: ' + T.length.toLocaleString('en') + ' trades in ' + C.length + ' countries, each in the language of the country. Pick one, then save it as PDF.</p>' +
    '<label>Country</label><input id="c" list="cl" placeholder="Start typing a country"><datalist id="cl">' + C.map((c) => '<option value="' + esc(c[1]) + '">').join('') + '</datalist>' +
    '<label>Trade</label><input id="t" list="tl" placeholder="Start typing a trade"><datalist id="tl">' + names.map((n) => '<option value="' + esc(n) + '">').join('') + '</datalist>' +
    '<button id="go">Open brochure</button></div>';
  document.getElementById('go').onclick = () => {
    const c = C.find((x) => x[1].toLowerCase() === document.getElementById('c').value.trim().toLowerCase());
    const tv = document.getElementById('t').value.trim().toLowerCase();
    const i = names.findIndex((n) => n.toLowerCase() === tv); const t = i >= 0 ? T[i] : T.find((x) => x[0].includes(tv.replace(/ /g, '_')));
    if (!c || !t) return alert('Pick a country and a trade from the lists.');
    location.search = '?t=' + t[0] + '&c=' + c[0];
  };
}

const t = T.find((x) => x[0] === q.get('t')) || (q.get('t') && T.find((x) => x[0].endsWith('.' + q.get('t'))));
const c = C.find((x) => x[0] === (q.get('c') || '').toUpperCase());
if (t && c) {
  const lang = L[q.get('l')] ? q.get('l') : langOf(c);
  app.innerHTML = sheet(t, c, lang);
  document.getElementById('lg').onchange = (e) => { q.set('l', e.target.value); location.search = '?' + q; };
} else picker();
`;

const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Getly one-page brochures</title>
<link rel="preconnect" href="https://fonts.googleapis.com"><link href="https://fonts.googleapis.com/css2?family=Plus+Jakarta+Sans:ital,wght@0,400;0,600;0,700;0,800;1,800&family=Noto+Sans:ital,wght@0,400;0,600;0,700;0,800;1,800&display=swap" rel="stylesheet">
<style>${css}</style></head><body><div id="app"></div>
<script>${qr.replace(/<\/script/g, '<\\/script')}</script>
<script>${js}</script></body></html>`;
const out = path.join(here, 'out-one');
fs.mkdirSync(out, { recursive: true });
fs.writeFileSync(path.join(out, 'index.html'), html);
console.log(`Built one-pager engine: ${trades.length} trades x ${countries.length} countries = ${(trades.length * countries.length).toLocaleString('en')} pages, ${Object.keys(i18n).length} languages, ${(html.length / 1024).toFixed(0)} KB -> ${path.join(out, 'index.html')}`);
