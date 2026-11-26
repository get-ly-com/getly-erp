// Builds one 13-slide landscape brochure (1280 x 720) per trade from the trade's own data:
//   frontend/public/data/industry-screens.json  (the record screens of the trade)
//   frontend/public/data/landing-templates.json (the trade's written landing page)
// Nothing is invented: no reviews, no customer numbers, no prices.
//
//   node scripts/brochures/build.mjs plumbing dental      builds trades whose code contains a word
//   node scripts/brochures/build.mjs --all                builds all trades + index.html
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const read = (p) => JSON.parse(fs.readFileSync(path.join(root, p), 'utf8'));
const screens = read('frontend/public/data/industry-screens.json');
const landing = read('frontend/public/data/landing-templates.json');
const css = fs.readFileSync(path.join(here, 'brochure.css'), 'utf8');
const out = path.join(here, 'out');
fs.mkdirSync(out, { recursive: true });

const codes = Object.keys(screens).filter((c) => landing[c]).sort();
const TOTAL = codes.length;
const groups = [...new Set(codes.map((c) => c.split('.')[0]))];

const GROUP = {
  real: 'Real estate', wholesale: 'Wholesale and retail', information: 'Information and technology',
  banking: 'Banking and finance', professional: 'Professional services', administrative: 'Administrative services',
  marketing: 'Marketing and media', sports: 'Sports and recreation', environmental: 'Environmental services',
  government: 'Government and public sector', nonprofit: 'Non-profit', specialized: 'Specialised industries',
  transportation: 'Transport and logistics',
};
const ACR = new Set(['mep', 'hvac', 'ai', 'it', 'iot', 'api', 'hr', 'pr', 'seo', 'ev', 'lng', 'lpg', 'cnc', 'pcb', 'led', '3d', 'atm', 'bpo', 'crm', 'erp', 'saas', 'vr', 'tv', 'ngo', 'uav', 'gps', 'rf', '5g', '6g', 'mri', 'ict', 'b2b', 'b2c', 'ppc', 'sms', 'cctv', 'esg', 'kyc', 'p2p', 'reit', 'etf', 'fx', 'sme', 'ux', 'ui', 'qa', 'rv', 'atv', 'dna', 'rna', 'mro', 'oem', 'plc', 'usa', 'uk', 'vfx', 'cgi', 'nft', 'isp', 'voip', 'ott', 'pos']);

const esc = (s) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const fmt = (s) => esc(s).replace(/\[([^\]]+)\]/g, '<span class="slot">$1</span>').replace(/\{([^}]+)\}/g, '<span class="var">$1</span>');
const title = (seg) => { const w = seg.split('_').map((x) => (ACR.has(x) ? x.toUpperCase() : x)).join(' '); return w.charAt(0).toUpperCase() + w.slice(1); };
const lower = (s) => (/^[A-Z][a-z]/.test(s) ? s.charAt(0).toLowerCase() + s.slice(1) : s);
const pad = (n, l = 2) => String(n).padStart(l, '0');
const hash = (s) => { let h = 2166136261; for (const ch of s) h = Math.imul(h ^ ch.charCodeAt(0), 16777619); return h >>> 0; };
const STOP = new Set('the and for with you your our are that this from have will can get not all any out who how what when they them their work before after each every give tell call make made more than into over'.split(' '));
const stems = (s) => new Set(String(s).toLowerCase().replace(/[^a-z ]/g, ' ').split(/\s+/).filter((w) => w.length > 3 && !STOP.has(w)).map((w) => w.replace(/(ings?|ed|es|s)$/, '')));
const unit = (label) => { const m = label.match(/^(.*?)\s*\(([^)]+)\)\s*$/); return m ? [m[1], m[2]] : [label, '']; };
const list = (a) => (a.length < 2 ? a.join('') : a.slice(0, -1).join(', ') + ' and ' + a.at(-1));

// line icons, drawn for this brochure
const I = {
  calendar: '<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M3 10h18M8 3v4M16 3v4"/>',
  alert: '<path d="M12 3l10 18H2zM12 10v5M12 18v.5"/>',
  award: '<circle cx="12" cy="9" r="6"/><path d="M9 14l-2 7 5-3 5 3-2-7"/>',
  pen: '<path d="M4 20l4-1L19 8l-3-3L5 16zM14 7l3 3"/>',
  leaf: '<path d="M5 19C5 10 10 5 20 5c0 10-5 15-14 15zM5 19l8-8"/>',
  thermo: '<path d="M12 3a2 2 0 0 0-2 2v9a4 4 0 1 0 4 0V5a2 2 0 0 0-2-2z"/>',
  drop: '<path d="M12 3c4 5 6 8 6 11a6 6 0 0 1-12 0c0-3 2-6 6-11z"/>',
  flask: '<path d="M9 3h6M10 3v6l-5 9a2 2 0 0 0 2 3h10a2 2 0 0 0 2-3l-5-9V3M7.5 15h9"/>',
  truck: '<path d="M2 7h11v9H2zM13 10h4l4 4v2h-8z"/><circle cx="7" cy="18" r="2"/><circle cx="17" cy="18" r="2"/>',
  box: '<path d="M3 8l9-5 9 5v8l-9 5-9-5zM3 8l9 5 9-5M12 13v8"/>',
  coins: '<circle cx="9" cy="9" r="6"/><path d="M15.5 9.5a6 6 0 1 1-6 9"/>',
  user: '<circle cx="12" cy="8" r="4"/><path d="M4 21c0-4 4-6 8-6s8 2 8 6"/>',
  users: '<circle cx="9" cy="8" r="3.5"/><path d="M2 20c0-3.5 3-5.5 7-5.500s7 2 7 5.500M16 4.500a3.500 3.500 0 0 1 0 7M18 14.500c2.500.5 4 2.500 4 5.500"/>',
  wrench: '<circle cx="7" cy="17" r="3"/><path d="M9.200 14.800L18 6M15 5l4 4M18 6l2-2"/>',
  pin: '<path d="M12 21s7-6 7-11a7 7 0 0 0-14 0c0 5 7 11 7 11z"/><circle cx="12" cy="10" r="2.5"/>',
  file: '<path d="M6 3h8l4 4v14H6zM14 3v4h4M9 12h6M9 16h6"/>',
  clip: '<rect x="5" y="4" width="14" height="17" rx="2"/><rect x="9" y="2" width="6" height="4" rx="1"/><path d="M9 11h6M9 15h6"/>',
  chart: '<path d="M4 20V4M4 20h16M8 16v-5M12 16V8M16 16v-3"/>',
  mail: '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 7l9 6 9-6"/>',
  globe: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18"/>',
  chat: '<path d="M4 5h16v11H9l-5 4z"/>',
  book: '<path d="M4 5a2 2 0 0 1 2-2h13v16H6a2 2 0 0 0-2 2zM4 21a2 2 0 0 0 2 2h13"/>',
  spark: '<path d="M12 3l2 6 6 2-6 2-2 6-2-6-6-2 6-2z"/>',
};
const RULES = [
  [/book|appoint|schedul|calendar|rota|shift|roster|visit|reserv/, 'calendar'], [/risk|hazard|safety|incident|accident|emergency/, 'alert'],
  [/train|ticket|licen|certif|registration|qualif|competen|accredit/, 'award'], [/consent|agreement|contract|permit|notice|declaration|sign/, 'pen'],
  [/waste|disposal|recycl|emission|environment|spill|carbon/, 'leaf'], [/temperature|cold|heat|thermal/, 'thermo'],
  [/water|irrigation|fluid|liquid|fuel|oil|milk|spray/, 'drop'], [/test|inspect|sample|lab|quality|calibrat|audit|check|trial/, 'flask'],
  [/deliver|dispatch|transport|shipment|vehicle|fleet|haul|load|freight/, 'truck'], [/stock|inventory|batch|lot|material|parts|store|warehouse|pack|harvest/, 'box'],
  [/cost|payment|invoice|fee|price|claim|billing|commission|loan|deposit|budget|fund/, 'coins'], [/customer|client|patient|member|guest|tenant|student|visitor|passenger|donor/, 'user'],
  [/staff|crew|team|worker|employee|volunteer|personnel/, 'users'], [/install|repair|mainten|servic|fix|fitting|equipment|machine|callback|warranty/, 'wrench'],
  [/site|location|field|plot|route|area|zone|property|land/, 'pin'], [/report|log|record|register|sheet/, 'file'],
];
const iconFor = (name) => { const n = name.toLowerCase(); for (const [re, k] of RULES) if (re.test(n)) return k; return 'clip'; };
const TINTS = [262, 300, 160, 55, 20, 200];
const ic = (k, t, cls = '', style = '') => `<span class="ic ${cls}" style="--t:${TINTS[t % TINTS.length]};${style}"><svg viewBox="0 0 24 24">${I[k]}</svg></span>`;

// when no trade record matches a promise, name the part of Getly that really does that job
const KEEP = [
  [/price|cost|quote|fee|rate|estimate|budget|invoice|pay/, 'Quotes and invoices', 'coins'], [/time|slot|late|date|deadline|schedule|book|appointment|day|hour|wait|fast|quick/, 'Bookings and reminders', 'calendar'],
  [/deliver|collect|ship|dispatch|transport/, 'Stock and deliveries', 'truck'], [/report|update|inform|told|tell|call|reply|answer|contact|touch|message/, 'Messages to the customer', 'chat'],
  [/stock|supply|available|range|parts|material/, 'Stock and buying', 'box'], [/team|staff|qualified|trained|expert|experience|certif|licen/, 'People and training records', 'users'],
];
const keeper = (text, t) => { const x = text.toLowerCase(); for (const [re, name, icon] of KEEP) if (re.test(x)) return { name, icon, t }; return { name: 'The customer file', icon: 'user', t }; };

function field(f, seed, pin) {
  const [lab, u] = unit(f.label);
  const req = f.required ? '<u>*</u>' : '';
  if (f.type === 'check') return `<div class="f"><div class="ck"><i></i>${esc(f.label)}</div></div>`;
  if (f.type === 'select') {
    const on = seed % f.options.length;
    return `<div class="f w"><label>${esc(lab)}${req}${pin ? '<i class="pin">1</i>' : ''}</label><div class="opts">${f.options.map((o, i) => `<span${i === on ? ' class="on"' : ''}>${esc(o)}</span>`).join('')}</div></div>`;
  }
  if (f.type === 'longtext') return `<div class="f w"><label>${esc(lab)}${req}</label><div class="in t"></div></div>`;
  const ph = f.type === 'date' ? 'dd / mm / yyyy' : f.type === 'datetime' ? 'dd / mm / yyyy, hh:mm' : '';
  return `<div class="f"><label>${esc(lab)}${req}</label><div class="in"><span>${ph}</span><em>${esc(u)}</em></div></div>`;
}
// rough height of a form, to pick a zoom step so the window always fits the slide
function estimate(s) {
  let h = 150, small = 0;
  for (const f of s.fields) {
    if (f.type === 'select') h += 24 + Math.ceil(f.options.reduce((a, o) => a + o.length * 6.6 + 27, 0) / 640) * 33;
    else if (f.type === 'longtext') h += 76; else small++;
  }
  return h + Math.ceil(small / 3) * 60;
}

function build(code, idx) {
  const [g, sec, tr] = code.split('.');
  const gKey = g.replace(/_\d+$/, '');
  const group = GROUP[gKey] || title(gKey);
  const sector = title(sec);
  const name = title(tr);
  const lname = lower(name);
  const hue = Math.round((groups.indexOf(g) * 360) / groups.length + 340) % 360;
  const seed = hash(code);
  const S = screens[code].map((s, i) => ({ ...s, icon: iconFor(s.name), t: i }));
  const T = landing[code][0];
  const B = Object.fromEntries(T.blocks.map((b) => [b.type, b]));
  const no = pad(idx + 1, 4);
  const nFields = S.reduce((a, s) => a + s.fields.length, 0);
  const allOpts = [...new Set(S.flatMap((s) => s.fields.flatMap((f) => f.options || [])))].filter((o) => o !== 'Other');
  const tail = (p) => `<div class="pg">Getly for ${esc(lname)} &nbsp;/&nbsp; ${pad(p)}</div><div class="brand"><i></i>Getly</div>`;
  const page = (p, cls, inner) => `<section class="page ${cls}" style="--hue:${hue}">${inner}${tail(p)}</section>`;
  const head = (eb, h2, sub) => `<div class="eb">${esc(eb)}</div><h2>${h2}</h2>${sub ? `<p class="sub">${sub}</p>` : ''}`;

  const score = (s) => s.fields.reduce((a, f) => a + 2 + (f.options ? 3 + f.options.length : 0), 0);
  const spotIdx = S.map((s, i) => [score(s), i]).slice(0, 6).sort((a, b) => b[0] - a[0]).slice(0, 3).map((x) => x[1]).sort((a, b) => a - b);
  const top = S[spotIdx[0]];

  // 1 cover
  const longest = Math.max(...name.split(' ').map((w) => w.length));
  const hcls = name.length > 30 || longest > 15 ? 'x' : name.length > 16 || longest > 11 ? 'm' : '';
  const tsel = top.fields.find((f) => f.options);
  const orbPos = [[36, 96], [404, 60], [452, 300], [386, 436], [70, 400], [6, 250]];
  const p1 = `<section class="page cover" style="--hue:${hue}"><div class="l"><div class="eb">${esc(group)} / ${esc(sector)}</div>
<h1 class="${hcls}">Getly for <em>${esc(name)}</em>.</h1>
<p class="sub">${S.length} records, the customer messages and the web page your trade needs. Already built, in your own words.</p>
<div class="pills"><span class="pill b">${S.length} trade records</span><span class="pill">Messages</span><span class="pill">Web page</span><span class="pill">Books and stock</span></div></div>
<div class="orb">${S.filter((s) => s !== top).slice(0, 6).map((s, i) => ic(s.icon, s.t, '', `left:${orbPos[i][0]}px;top:${orbPos[i][1]}px`)).join('')}
<div class="card mini"><div class="h">${ic(top.icon, top.t, '', 'position:static;box-shadow:none;width:34px;height:34px;border-radius:10px;background:oklch(0.95 0.045 var(--t))')}${esc(top.name)}</div>
${tsel ? `<small>${esc(unit(tsel.label)[0])}</small><div class="o">${tsel.options.slice(0, 6).map((o, i) => `<span${i === seed % Math.min(6, tsel.options.length) ? ' class="on"' : ''}>${esc(o)}</span>`).join('')}</div>` : `<small>Fields</small><div class="o">${top.fields.slice(0, 5).map((f) => `<span>${esc(unit(f.label)[0])}</span>`).join('')}</div>`}
<div class="t"><span class="cl1">${esc(top.balance?.label || '')}</span></div></div></div>
<div class="pg">Brochure ${no} of ${TOTAL.toLocaleString('en')}</div><div class="brand"><i></i>Getly</div></section>`;

  // 2 glance
  const p2 = page(2, '', `${head('Getly at a glance', `One business system, set up for <em>${esc(lname)}</em>.`, 'Getly is a full business system. What makes it yours is that the records, the wording and the lists inside it were written for your trade before you arrive.')}
<div class="fit"><div class="stats"><div class="stat"><b>${S.length}</b><span>records built for ${esc(lname)}</span></div><div class="stat"><b>${nFields}</b><span>fields ready to fill in</span></div><div class="stat"><b>${allOpts.length}</b><span>trade terms already in the lists</span></div><div class="stat"><b>189</b><span>countries with tax settings checked</span></div></div>
<div class="five"><div class="card hi">${ic('clip', 0)}<b>Trade records</b><span>The forms your work leaves behind, with signatures and photos.</span></div><div class="card">${ic('mail', 1)}<b>Messages</b><span>Emails, texts and saved replies written for your customers.</span></div><div class="card">${ic('globe', 2)}<b>Web page</b><span>A landing page that turns visitors into enquiries.</span></div><div class="card">${ic('book', 3)}<b>Books and stock</b><span>Quotes, invoices, payments, stock and bank statements.</span></div><div class="card">${ic('users', 5)}<b>People</b><span>Rota, payroll and a view for each role.</span></div></div></div>`);

  // 3 records
  const cust = S.filter((s) => s.link === 'customer'), item = S.filter((s) => s.link !== 'customer');
  const rc = (s) => `<div class="card rc">${ic(s.icon, s.t, 's')}<div><b class="cl2">${esc(s.name)}</b><span class="cl1">${esc(s.balance?.label || '')}</span></div></div>`;
  const p3 = page(3, '', `${head('Built for your trade', `Records for <em>${esc(name)}</em>.`)}
<div class="fit ${S.length > 14 ? 'dense' : S.length > 10 ? 'mid' : ''}">${cust.length ? `<div class="grp">On the customer file &nbsp;(${cust.length})</div><div class="grid4">${cust.map(rc).join('')}</div>` : ''}
${item.length ? `<div class="grp o">On the item file &nbsp;(${item.length})</div><div class="grid4">${item.map(rc).join('')}</div>` : ''}</div>`);

  // 4-6 spotlights
  const spots = spotIdx.map((si, k) => {
    const s = S[si];
    const sel = s.fields.filter((f) => f.options);
    const calls = [];
    if (sel.length) { const o = sel[0].options.filter((x) => x !== 'Other'); calls.push(['Your words, already there', `The list for ${lower(unit(sel[0].label)[0])} comes filled in: ${list(o.slice(0, 3))}${o.length > 3 ? ` and ${o.length - 3} more` : ''}.`]); }
    else calls.push(['Nothing to set up', `All ${s.fields.length} fields are named for ${lname}. Open it and start typing.`]);
    calls.push(['A running total', s.balance?.count ? `Getly keeps count for you. ${s.balance.label}.` : `Getly adds it up each time you save. ${s.balance?.label || ''}.`]);
    calls.push(s.sign || s.photos ? ['Proof on the record', `${s.sign && s.photos ? 'Signature and photos are' : s.sign ? 'The signature is' : 'Photos are'} captured on a phone and kept with the entry.`] : ['Filed where it belongs', 'Each entry is kept with the rest of the history.']);
    calls.push(s.link === 'customer' ? ['On the customer file', 'Filed under the customer, beside their quotes and invoices.'] : ['On the item file', 'Filed under the item, so its whole history is in one place.']);
    const est = estimate(s) + (s.sign || s.photos ? 60 : 0);
    const z = Math.max(0.55, Math.min(1.25, (s.name.length > 22 ? 325 : 365) / est)).toFixed(2);
    let first = true;
    const fields = s.fields.map((f, i) => { const p = f.type === 'select' && first; if (p) first = false; return field(f, seed + si + i, p); }).join('');
    const extra = [s.sign ? '<div class="sig">Signature<svg viewBox="0 0 120 30" fill="none" stroke="#0d1330" stroke-width="1.6" stroke-linecap="round"><path d="M4 22c8-14 14-18 16-12s-6 16-2 14 10-16 16-14-2 12 4 10 8-10 14-10 2 8 8 8 10-6 18-8 18 0 34 2"/></svg></div>' : '', s.photos ? '<div class="ph">Photos<i class="pin">3</i><s><i></i><i></i><i></i></s></div>' : ''].filter(Boolean);
    return page(4 + k, '', `${head(`Record ${pad(si + 1)} of ${S.length}`, `${esc(s.name)}, <em>ready on day one</em>.`)}
<div class="fit"><div class="spot"><div class="frame"><div class="win" style="zoom:${z}"><div class="bar"><i></i><i></i><i></i><span>Records / ${esc(s.name)} / New</span></div>
<div class="hd"><b>${ic(s.icon, s.t, 's')}${esc(s.name)}</b><span class="pill t">${s.link === 'customer' ? 'Customer record' : 'Item record'}<i class="pin" style="margin-left:4px">4</i></span></div>
<div class="form">${fields}</div>${extra.length ? `<div class="extra">${extra.join('')}</div>` : ''}
<div class="total"><b class="cl1">${esc(s.balance?.label || '')}</b><span>${s.balance?.count ? 'Counted for you' : 'Added up as you save'}<i class="pin">2</i></span></div></div></div>
<ol class="calls">${calls.map((c, i) => `<li><i class="pin">${i + 1}</i><div><b>${c[0]}</b><span>${esc(c[1])}</span></div></li>`).join('')}</ol></div></div>`);
  });

  // 7 promise
  const scr = S.map((s) => [s, stems(s.name + ' ' + s.fields.map((f) => f.label + ' ' + (f.options || []).join(' ')).join(' '))]);
  const used = new Set();
  const feats = B.features.items.slice(0, 4).map((f) => {
    const fs_ = stems(f.title + ' ' + f.text);
    let best = null, bs = 1;
    for (const [s, st] of scr) { if (used.has(s)) continue; let n = 0; for (const w of fs_) if (st.has(w)) n++; if (n > bs) { bs = n; best = s; } }
    if (best) used.add(best);
    return { ...f, kept: best };
  });
  const spare = S.filter((s) => !used.has(s));
  const hq = B.hero.heading;
  const p7 = page(7, '', `${head('Your promise', `What you tell customers, and <em>what keeps it true</em>.`)}
<div class="fit"><div class="keep"><div class="say"><small>What a ${esc(lname)} business says</small><b class="${hq.length > 50 ? 'm' : ''}">${fmt(hq)}</b>${B.text.text.split(/\n+/).filter(Boolean).slice(0, 3).map((p) => `<p class="cl3">${fmt(p)}</p>`).join('')}</div>
<div class="rows"><div class="hdr"><span>You promise</span><span></span><span>Getly keeps the record</span></div>${feats.map((f, i) => { const s = f.kept || keeper(f.title + ' ' + f.text, i); return `<div class="card row"><div><b>${fmt(f.title)}</b><span class="cl2">${fmt(f.text)}</span></div><span class="ar">&rarr;</span><div class="to">${ic(s.icon, s.t, 's')}<span class="cl2" style="color:inherit;font-size:inherit">${esc(s.name)}</span></div></div>`; }).join('')}</div></div></div>`);

  // 8 flow
  const steps = B.steps.items.slice(0, 3);
  const getly = [
    ['The enquiry arrives', 'Your web page form puts it into Getly as a lead. Nobody retypes it.', ['Web form', 'Lead']],
    ['The quote goes out', 'Sent by email. Getly follows up if there is no answer.', ['Quote sent', 'Follow-up']],
    ['The work is recorded', `Your team fills in the ${lname} records, on a phone if they are out.`, spotIdx.slice(0, 2).map((i) => S[i].name)],
    ['The invoice is paid', 'Reminders go out on their own until the money is in.', ['Invoice', 'Reminder', 'Receipt']],
    ['They come back', 'A thank-you, a review request, and a nudge when it is time again.', ['Thank you', 'Review', 'Win back']],
  ];
  const p8 = page(8, '', `${head('How it works', `From first enquiry to paid invoice, <em>end to end</em>.`)}
<div class="fit"><div class="lane">What your customer sees</div><div class="steps c3">${steps.map((s, i) => `<div class="card stp"><small>Step ${i + 1}</small><b>${fmt(s.title)}</b><span class="d cl2">${fmt(s.text)}</span></div>`).join('')}</div>
<div class="lane">What Getly does behind it</div><div class="steps c5">${getly.map((s, i) => `<div class="card stp ${i === 0 ? 'hi' : ''}"><small>Step ${i + 1}</small><b>${s[0]}</b><span class="d">${esc(s[1])}</span><div class="tg">${s[2].map((x) => `<span>${esc(x)}</span>`).join('')}</div></div>`).join('')}</div></div>`);

  // 9 messages
  const cs = S.find((s) => s.link === 'customer') || S[0];
  const p9 = page(9, '', `${head('Messages', `Emails and replies, <em>already written</em> in the voice of your trade.`)}
<div class="fit"><div class="msgs"><div class="card mail"><div class="mh">${ic('mail', 0, 's')}<div><small>Welcome email</small><b class="cl2">${fmt(hq)}</b></div></div><div class="mb"><p>Hello {name},</p><p class="cl3">${fmt(B.hero.text)}</p><ul>${B.features.items.slice(0, 3).map((f) => `<li class="cl2"><b>${fmt(f.title)}.</b> ${fmt(f.text)}</li>`).join('')}</ul><p>{company}</p></div></div>
<div class="card mail"><div class="mh">${ic(cs.icon, cs.t, 's')}<div><small>Record sent to the customer</small><b class="cl2">Your ${esc(lower(cs.name))} details</b></div></div><div class="mb"><p>Hello {name}, here is what we recorded:</p><dl class="kv">${cs.fields.slice(0, 6).map((f) => `<dt>${esc(unit(f.label)[0])}</dt><dd><span class="var">${esc(f.key)}</span></dd>`).join('')}</dl><p>If anything is not right, reply and we will put it right.</p></div></div>
<div class="card mail"><div class="mh">${ic('chat', 2, 's')}<div><small>Saved replies</small><b>The questions you get every week</b></div></div><div class="mb">${B.faq.items.slice(0, 3).map((f) => `<div class="rep"><b class="cl2">${fmt(f.title)}</b><span class="cl2">${fmt(f.text)}</span></div>`).join('')}</div></div></div>
<p class="fine">Words with a dotted line are facts only you know, such as your area or your hours. Getly leaves them for you to fill in. It never makes up reviews, numbers or certificates.</p></div>`).replace(/\{(name|company)\}/g, '<span class="var">$1</span>');

  // 10 web page
  const p10 = page(10, '', `${head('Your web page', `A page built to turn a visitor into <em>an enquiry</em>.`)}
<div class="fit"><div class="spot"><div class="frame"><div class="win site"><div class="bar"><i></i><i></i><i></i><span>${esc(T.title.split('|')[0].trim().slice(0, 60))}</span></div>
<div class="hero"><b>${fmt(B.hero.heading)}</b><p class="cl2">${fmt(B.hero.text)}</p><span class="btn">${fmt(B.hero.button || T.goal)}</span></div>
<div class="sec"><b>${fmt(B.features.heading)}</b><div class="fgrid">${B.features.items.slice(0, 4).map((f) => `<div><b>${fmt(f.title)}</b><span class="cl2">${fmt(f.text)}</span></div>`).join('')}</div></div>
<div class="sec"><b>${fmt(B.steps.heading)}</b><div class="sgrid">${steps.map((s, i) => `<div><i>${i + 1}</i><b>${fmt(s.title)}</b><span class="cl2">${fmt(s.text)}</span></div>`).join('')}</div></div></div></div>
<ol class="calls"><li><i class="pin">1</i><div><b>One goal</b><span>${fmt(T.goal)}. Every block leads to that button.</span></div></li><li><i class="pin">2</i><div><b>Eight blocks</b><span>Promise, problem, what you get, steps, proof, questions, offer and form.</span></div></li><li><i class="pin">3</i><div><b>Honest proof</b><span>The reviews block stays hidden until you add real quotes.</span></div></li><li><i class="pin">4</i><div><b>Yours to change</b><span>Edit any line, add photos and publish. Enquiries arrive in Getly.</span></div></li></ol></div></div>`);

  // 11 business
  const mods = [
    ['Money', 'coins', 3, [['Accounting', 'One set of books, with tax and month end.'], ['Quotes and invoices', 'Quote, invoice, take payment, send the receipt.'], ['Bank statements', 'Import a statement and match it to the books.'], ['Payroll', 'Pay your people by the rules of your country.'], ['Subscriptions', 'Bill repeat customers each month on their own.']]],
    ['Customers', 'user', 0, [['Customer list', 'Every customer, with every job and message.'], ['Bookings', 'A calendar, reminders, and fees for no-shows.'], ['Messages', 'Email, SMS and WhatsApp from any screen.'], ['Web pages and shop', 'Landing pages and an online store.'], ['Point of sale', 'A till for the counter, tied to stock.']]],
    ['Running it', 'chart', 2, [['Stock and buying', 'What you hold, what you need, what you ordered.'], ['Rota and people', 'Shifts, leave and staff records.'], ['Roles and permissions', 'Each person sees only what their job needs.'], ['Reports', 'More than 200 reports, ready on day one.'], ['Why?', 'Ask why a number moved. Getly explains it with rules.']]],
  ];
  const p11 = page(11, '', `${head('The whole business', `Under the ${esc(lname)} records, <em>everything else</em> a company runs on.`)}
<div class="fit"><div class="mods">${mods.map((m) => `<section class="card"><h3>${ic(m[1], m[2])}${m[0]}</h3>${m[3].map((x) => `<div class="m"><b>${x[0]}</b><span>${x[1]}</span></div>`).join('')}</section>`).join('')}</div></div>`);

  // 12 compare
  const rows = [
    ['Trade records', 'Forms for the work you do', 'Blank forms you design yourself', `${S.length} records ready, named for ${lname}`],
    ['Your own terms', 'The choices in every list', 'You type every list', `${allOpts.length} trade terms already filled in`],
    ['Customer messages', 'Emails, texts and replies', 'Written from scratch', 'Written for your trade, ready to send'],
    ['Web page', 'Where enquiries come from', 'Built separately', 'Written for your trade, tied to your leads'],
    ['Getting paid', 'Quote to receipt', 'Several tools that do not talk', 'Quote, invoice, reminders and receipt in one place'],
    ['Country rules', 'Tax, payroll, e-invoicing', 'Set up by hand', 'Tax settings checked for 189 countries'],
  ];
  const p12 = page(12, '', `${head('How it compares', `Built for ${esc(lname)}, <em>not bent to fit it</em>.`)}
<div class="fit"><div class="card cmp"><div class="r h"><span>What matters to you</span><span>Paper, spreadsheets and general software</span><span>Getly</span></div>${rows.map((r) => `<div class="r"><div><b>${r[0]}</b><small>${r[1]}</small></div><i>${r[2]}</i><u>${esc(r[3])}</u></div>`).join('')}</div></div>`);

  // 13 close
  const p13 = `<section class="page close" style="--hue:${hue}"><div class="eb">How to start</div><h2>See Getly with your <em>${esc(lname)}</em> records already in it.</h2>
<div class="three"><div class="card">${ic('pin', 0)}<b>1. Tell us your trade and country</b><span>That is all Getly needs to load the right records, messages and tax settings.</span></div><div class="card">${ic('spark', 1)}<b>2. Open your workspace</b><span>The ${S.length} ${esc(lname)} records in this brochure are there from the first login.</span></div><div class="card">${ic('coins', 3)}<b>3. Get a quote for your company</b><span>The price depends on your size and what you use. Each company is quoted on its own.</span></div></div>
<span class="cta">get-ly.com</span>
<div class="trust"><span class="pill">Your own payment gateway, your money</span><span class="pill">AI stays off until you switch it on</span><span class="pill">Each person sees only their part</span><span class="pill">Nothing invented in your templates</span></div>
<div class="pg">Getly for ${esc(lname)} &nbsp;/&nbsp; Brochure ${no} of ${TOTAL.toLocaleString('en')}</div><div class="brand"><i></i>Getly</div></section>`;

  const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Getly for ${esc(name)}</title>
<link rel="preconnect" href="https://fonts.googleapis.com"><link href="https://fonts.googleapis.com/css2?family=Plus+Jakarta+Sans:ital,wght@0,400;0,500;0,600;0,700;0,800;1,800&display=swap" rel="stylesheet">
<style>${css}</style></head><body>
${[p1, p2, p3, ...spots, p7, p8, p9, p10, p11, p12, p13].join('\n')}
</body></html>`;
  fs.writeFileSync(path.join(out, code + '.html'), html);
  return { code, name, group, sector, no };
}

const args = process.argv.slice(2);
const all = args.includes('--all');
const pick = all ? codes : codes.filter((c) => args.some((a) => c.includes(a)));
if (!pick.length) { console.error('No trade matched. Pass part of a trade code, or --all.'); process.exit(1); }
const done = pick.map((c) => build(c, codes.indexOf(c)));
if (all) {
  const rows = done.map((d) => `<a href="${d.code}.html" data-s="${esc((d.name + ' ' + d.sector + ' ' + d.group).toLowerCase())}"><span>${d.no}</span><b>${esc(d.name)}</b><i>${esc(d.group)} / ${esc(d.sector)}</i></a>`).join('');
  fs.writeFileSync(path.join(out, 'index.html'), `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Getly trade brochures</title>
<style>body{font:14px/1.5 'Segoe UI',system-ui,sans-serif;background:#fff;color:#0d1330;margin:0;padding:40px 16px}main{max-width:820px;margin:0 auto}h1{font-size:32px;letter-spacing:-.02em;margin:0 0 6px}p{color:#47506b;margin:0 0 20px}input{width:100%;font:inherit;padding:10px 12px;border:1px solid #c9cfe0;border-radius:10px;margin-bottom:12px}a{display:grid;grid-template-columns:56px 1fr 1fr;gap:12px;padding:8px 0;border-bottom:1px solid #e3e7f2;color:inherit;text-decoration:none}a:hover b{color:#1557ff}a span{font:12px Consolas,monospace;color:#8a91a8}a i{font-style:normal;color:#8a91a8}@media(max-width:560px){a{grid-template-columns:48px 1fr}a i{display:none}}</style></head>
<body><main><h1>Getly trade brochures</h1><p>${done.length.toLocaleString('en')} trades, 13 slides each. Open one and print to PDF (no margins, background graphics on).</p><input id="q" placeholder="Search a trade" autofocus><div id="l">${rows}</div></main>
<script>const q=document.getElementById('q'),a=[...document.querySelectorAll('#l a')];q.oninput=()=>{const v=q.value.toLowerCase().trim();for(const e of a)e.style.display=e.dataset.s.includes(v)?'':'none'}</script></body></html>`);
}
console.log(`Built ${done.length} brochure(s) in ${out}`);
