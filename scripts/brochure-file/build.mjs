// The Getly Trade File: one 10-page portrait A4 brochure per trade, built only from the trade's own data.
//   frontend/public/data/industry-screens.json   the record screens of the trade
//   frontend/public/data/landing-templates.json  the trade's written landing page
// Nothing is invented: no reviews, no customer numbers, no prices.
// Every page ends with a "turn": a question the next page answers.
//
//   node scripts/brochure-file/build.mjs plumbing dental   trades whose code contains a word
//   node scripts/brochure-file/build.mjs --all             all trades + index.html
//   node scripts/brochure-file/build.mjs --all --check     also writes out/_check-N.html (every page of every trade, for the overflow test)
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const read = (p) => JSON.parse(fs.readFileSync(path.join(root, p), 'utf8'));
const screens = read('frontend/public/data/industry-screens.json');
const landing = read('frontend/public/data/landing-templates.json');
const css = fs.readFileSync(path.join(here, 'file.css'), 'utf8');
const out = path.join(here, 'out');
fs.mkdirSync(out, { recursive: true });

const codes = Object.keys(screens).filter((c) => landing[c]).sort();
const TOTAL = codes.length;
const groups = [...new Set(codes.map((c) => c.split('.')[0]))];
const GROUP = {
  real: 'Real estate', wholesale: 'Wholesale and retail', information: 'Information and technology', banking: 'Banking and finance',
  professional: 'Professional services', administrative: 'Administrative services', marketing: 'Marketing and media', sports: 'Sports and recreation',
  environmental: 'Environmental services', government: 'Government and public sector', nonprofit: 'Non-profit', specialized: 'Specialised industries',
  transportation: 'Transport and logistics',
};
const ACR = new Set('mep hvac ai it iot api hr pr seo ev lng lpg cnc pcb led 3d atm bpo crm erp saas vr tv ngo uav gps rf 5g 6g mri ict b2b b2c ppc sms cctv esg kyc p2p reit etf fx sme ux ui qa rv atv dna rna mro oem plc usa uk vfx cgi nft isp voip ott pos'.split(' '));

const esc = (s) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const fmt = (s) => esc(s).replace(/\[([^\]]+)\]/g, '<span class="slot">$1</span>');
const title = (seg) => { const w = seg.split('_').map((x) => (ACR.has(x) ? x.toUpperCase() : x)).join(' '); return w.charAt(0).toUpperCase() + w.slice(1); };
const lower = (s) => (/^[A-Z][a-z]/.test(s) ? s.charAt(0).toLowerCase() + s.slice(1) : s);
const pad = (n, l = 2) => String(n).padStart(l, '0');
const hash = (s) => { let h = 2166136261; for (const ch of s) h = Math.imul(h ^ ch.charCodeAt(0), 16777619); return h >>> 0; };
const unit = (label) => { const m = label.match(/^(.*?)\s*\(([^)]+)\)\s*$/); return m ? [m[1], m[2]] : [label, '']; };
const list = (a) => (a.length < 2 ? a.join('') : a.slice(0, -1).join(', ') + ' and ' + a.at(-1));
const words = ['Zero', 'One', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven', 'Eight', 'Nine', 'Ten', 'Eleven', 'Twelve', 'Thirteen', 'Fourteen', 'Fifteen', 'Sixteen', 'Seventeen', 'Eighteen', 'Nineteen', 'Twenty'];
const ARROW = '<svg viewBox="0 0 24 24"><path d="M4 12h16M14 6l6 6-6 6"/></svg>';
const TONE = ['dark', '', '', '', 'acc', '', '', '', '', 'dark'];
const NX = { dark: '#14130f', '': '#f4f1ea', acc: 'var(--acc-bg)' };

function pages(code, idx) {
  const [g, sec, tr] = code.split('.');
  const gKey = g.replace(/_\d+$/, '');
  const group = GROUP[gKey] || title(gKey);
  const sector = title(sec);
  const name = title(tr);
  const lname = lower(name);
  const hue = Math.round((groups.indexOf(g) * 360) / groups.length + 25) % 360;
  const seed = hash(code);
  const S = screens[code];
  const n = S.length;
  const T = landing[code][0];
  const B = Object.fromEntries(T.blocks.map((b) => [b.type, b]));
  const no = pad(idx + 1, 4);
  const nFields = S.reduce((a, s) => a + s.fields.length, 0);
  const terms = [...new Set(S.flatMap((s) => s.fields.flatMap((f) => f.options || [])))].filter((o) => o !== 'Other');
  // four question-and-answer pairs when they are short enough to fit, otherwise three
  const bubbleLines = (items) => items.reduce((a, f) => a + Math.min(2, Math.ceil(f.title.length / 38)) + Math.min(2, Math.ceil(f.text.length / 38)), 0);
  const faqs = B.faq.items.slice(0, bubbleLines(B.faq.items.slice(0, 4)) > 11 ? 3 : 4);

  // the record put under the light on page 3: the richest one that has a list
  const score = (s) => s.fields.reduce((a, f) => a + 2 + (f.options ? 4 + Math.min(6, f.options.length) : 0), 0) + (s.photos ? 2 : 0);
  const spot = [...S].sort((a, b) => score(b) - score(a))[0];
  const spotNo = S.indexOf(spot) + 1;

  // five records for the five questions, all different
  const taken = new Set();
  const pick = (test) => { const s = S.find((x) => !taken.has(x) && test(x)) || S.find((x) => !taken.has(x)) || S[0]; taken.add(s); return s; };
  const qA = pick((s) => s !== spot);
  const qB = pick((s) => s.sign);
  const qC = pick((s) => s.balance && !s.balance.count);
  const qD = pick((s) => s.link === 'customer');
  const qE = pick((s) => s.fields.length >= 6);
  const Q = [
    [`Where is the entry you made in <em>${esc(qA.name)}</em> six months ago?`, `Open the ${qA.link === 'customer' ? 'customer' : 'item'}. Every entry is on its file, in date order.`],
    [`Who signed the last entry in <em>${esc(qB.name)}</em>?`, qB.sign ? 'The signature is on the entry itself, taken on a phone.' : 'The entry is dated and kept with the rest of the history.'],
    [`What does <em>${esc(lower(qC.balance.label))}</em> add up to this month?`, 'Getly adds it up every time you save. Open the record and read the total.'],
    [`A customer rings about <em>${esc(qD.name)}</em>. Can whoever answers find it?`, qD.link === 'customer' ? 'Yes. It is on the customer file, beside their quotes and invoices.' : 'Yes. It is on the item file, with the whole history of that item.'],
    [`How long would a new starter need to learn <em>${esc(qE.name)}</em>?`, `${words[qE.fields.length] || qE.fields.length} fields, each one named for the job. There is nothing to learn first.`],
  ];

  const tallies = [
    `${n} records`, `${n} records`, `${n} records`, `${n} records &middot; ${nFields} fields`, `${n} records &middot; ${nFields} fields &middot; ${terms.length} trade terms`,
    `${n} records &middot; ${nFields} fields &middot; ${terms.length} trade terms &middot; 1 web page &middot; ${B.faq.items.length} saved replies`,
  ];
  const tally = (p) => tallies[Math.min(p - 1, tallies.length - 1)];
  const head = (p) => `<header class="rh"><span class="wm">Getly</span><b>The ${esc(lname)} file</b><span>${pad(p)} / 10</span></header>`;
  const turn = (p, q) => `<footer class="turn"><div><small>Next &middot; <b>page ${pad(p + 1)}</b></small><q>${q}</q></div><span class="go">${ARROW}</span><div class="tally">Ready on day one &mdash; ${tally(p)}</div><i class="ear" style="--nx:${NX[TONE[p]]}"></i></footer>`;
  const page = (p, cls, body, q) => `<section class="pg ${TONE[p - 1]} ${cls}" style="--h:${hue}" data-p="${p}">${head(p)}<div class="body">${body}</div>${q ? turn(p, q) : ''}</section>`;

  // 01 cover: the count, three names, the rest blacked out
  const longest = Math.max(...name.split(' ').map((w) => w.length));
  const hcls = name.length > 34 || longest > 15 ? 'x' : name.length > 22 || longest > 12 ? 's' : name.length > 11 || longest > 8 ? 'm' : '';
  const shown = S.slice(0, 3), hidden = S.slice(3, 13);
  const p1 = page(1, 'cover', `<div class="where">${esc(group)} &nbsp;/&nbsp; ${esc(sector)} &nbsp;/&nbsp; File ${no} of ${TOTAL.toLocaleString('en')}</div>
<h1 class="${hcls}"><span class="for">Getly for</span><br>${esc(name)}</h1>
<div class="hook"><div class="n">${n}</div><div><p>records your trade runs on. <em>All ${n} were written before you opened this.</em></p>
<ol class="redact">${shown.map((s, i) => `<li><i>${pad(i + 1)}</i><span>${esc(s.name)}</span></li>`).join('')}${hidden.map((s, i) => `<li><i>${pad(i + 4)}</i><s style="width:${Math.min(96, 24 + s.name.length * 1.9)}%"></s></li>`).join('')}<li class="more">${n - 3} blacked out. All named on page 04</li></ol></div></div>`,
  'Which ones? First, five questions about last week.');

  // 02 five questions
  const p2 = page(2, '', `<div class="eb">Before anything else</div><h2>Five questions about <em>last week</em>.</h2>
<p class="lead">Answer them the way you would today, with the paper, the spreadsheets and the group chats you have now.</p>
<ol class="qs">${Q.map((q, i) => `<li><b>${i + 1}</b><span>${q[0]}</span><i>Answer p.09</i></li>`).join('')}</ol>
<div class="rule"><b>The rule</b><span>All five in under a minute each? Close this file, you do not need it. If even one made you think of a drawer, a van or a person, turn over.</span></div>`,
  `Here is ${esc(spot.name)}, already built.`);

  // 03 one record, annotated
  const sel = spot.fields.find((f) => f.options);
  const selOpts = sel ? sel.options.filter((x) => x !== 'Other') : [];
  const req = spot.fields.find((f) => f.required);
  const notes = new Map();
  if (sel) notes.set(sel, ['Your words, already in the list', `${list(selOpts.slice(0, 3))}${selOpts.length > 3 ? ` and ${selOpts.length - 3} more` : ''}.`]);
  if (req && req !== sel) notes.set(req, ['Only what matters is required', 'Marked fields must be filled. The rest can wait.']);
  const ctl = (f, i) => {
    const [, u] = unit(f.label);
    if (f.type === 'select') {
      // only as many choices as fit on one line (about 250px), then "+N" for the rest
      let k = 0, w = 0;
      while (k < f.options.length) { const cw = f.options[k].length * 5.9 + 25; if (w + cw > (k + 1 < f.options.length ? 212 : 250)) break; w += cw; k++; }
      k = Math.max(1, k);
      const on = (seed + i) % k;
      return `<div class="ch">${f.options.slice(0, k).map((o, j) => `<span${j === on ? ' class="on"' : ''}>${esc(o)}</span>`).join('')}${f.options.length > k ? `<span class="n">+${f.options.length - k}</span>` : ''}</div>`;
    }
    if (f.type === 'check') return '<i class="ck"></i>';
    if (f.type === 'longtext') return '<div class="in t"></div>';
    return `<div class="in"><span>${f.type === 'date' ? 'dd / mm / yyyy' : f.type === 'datetime' ? 'dd / mm / yyyy, hh:mm' : ''}</span><span>${esc(u)}</span></div>`;
  };
  const fr = (cls, left, note) => `<div class="fr ${cls}"><div class="fc">${left}</div><div class="fn${note ? ' on' : ''}">${note ? `<b>${note[0]}</b><span>${esc(note[1])}</span>` : ''}</div></div>`;
  const proof = spot.sign && spot.photos ? 'Signed and photographed' : spot.sign ? 'Signed on the spot' : 'Photographed on the spot';
  const p3 = page(3, '', `<div class="eb">Record ${pad(spotNo)} of ${n}</div><h2 class="${spot.name.length > 24 ? 's' : 'm'}">${esc(spot.name)}. <em>Not a blank form.</em></h2>
<p class="lead">This is how it opens the first time you log in. Nobody on your side designs it, names the fields or types the lists.</p>
<div class="mock">${fr('top', `<b class="c1">${esc(spot.name)}</b><span>New entry</span>`, [spot.link === 'customer' ? 'Filed on the customer' : 'Filed on the item', spot.link === 'customer' ? 'Beside their quotes, invoices and messages.' : 'So the whole history of it is in one place.'])}
${spot.fields.map((f, i) => fr('', `<label>${esc(unit(f.label)[0])}${f.required ? '<u>*</u>' : ''}</label>${ctl(f, i)}`, notes.get(f))).join('')}
${spot.sign || spot.photos ? fr('', `<label>${spot.sign ? 'Signature' : 'Photos'}</label><div style="display:flex;gap:14px;align-items:center;justify-content:space-between">${spot.sign ? '<svg class="sig" viewBox="0 0 150 34"><path d="M4 25c9-16 16-21 18-14s-7 18-2 16 11-18 18-16-2 14 5 11 9-11 16-11 2 9 9 9 11-7 20-9 22 0 56 2"/></svg>' : ''}${spot.photos ? '<span class="ph"><i></i><i></i><i></i></span>' : ''}</div>`, [proof, 'On a phone, kept with the entry.']) : ''}
${fr('sum', `<b class="c1">${esc(spot.balance.label)}</b><span>${spot.balance.count ? 'Counted' : 'Running total'}</span>`, ['It keeps count', 'Added up every time you save.'])}</div>
<div class="under"><div><b>${spot.fields.length}</b>fields, every one named for ${esc(lname)}</div><div><b>${spot.fields.filter((f) => f.options).reduce((a, f) => a + f.options.length, 0) || 'No'}</b>list choices typed in for you</div><div><b>0</b>hours of setup before the first entry</div></div>`,
  `That was one. Here are all ${n}, with nothing blacked out.`);

  // 04 every record
  const p4 = page(4, '', `<div class="eb">The full file</div><h2>All ${n}. <em>Nothing to set up.</em></h2>
<div class="idx ${n > 14 ? 'dense' : ''}"><div class="r h"><i>No.</i><span style="text-align:left">Record</span><span>Fields</span><span>Signed</span><span>Photos</span><u>Keeps count of</u></div>
${S.map((s, i) => `<div class="r${s === spot ? ' hot' : ''}"><i>${pad(i + 1)}</i><b>${esc(s.name)}</b><span>${s.fields.length}</span><span class="${s.sign ? 'y' : 'no'}"></span><span class="${s.photos ? 'y' : 'no'}"></span><u>${esc(s.balance.label)}</u></div>`).join('')}</div>`,
  `Inside those ${nFields} fields are ${terms.length} words only your trade uses.`);

  // 05 the words of the trade
  const chars = terms.join('').length + terms.length * 3;
  const tier = chars < 330 ? 't1' : chars < 560 ? 't2' : chars < 900 ? 't3' : chars < 1500 ? 't4' : 't5';
  const p5 = page(5, '', `<div class="eb">${terms.length} trade terms</div><h2 class="m">Nobody had to teach it <em>your words</em>.</h2>
<div class="wall ${tier}">${terms.map((t, i) => ((hash(t) + i) % 4 === 0 ? `<i>${esc(t)}</i>` : esc(t))).join('&nbsp;<u>/</u> ')}</div>
<div class="wallnote"><b>Where they live</b><span>Each one is a choice in a list inside your ${n} records, there from the first login. Keep them, change them or add your own.</span></div>`,
  'That is your side of the counter. Now see your customer’s.');

  // 06 what the customer reads
  const feats = B.features.items.slice(0, 3);
  const usedRec = new Set();
  const stem = (s) => new Set(String(s).toLowerCase().replace(/[^a-z ]/g, ' ').split(/\s+/).filter((w) => w.length > 3).map((w) => w.replace(/(ings?|ed|es|s)$/, '')));
  const recStems = S.map((s) => [s, stem(s.name + ' ' + s.fields.map((f) => f.label).join(' '))]);
  const keptBy = feats.map((f) => { const fs_ = stem(f.title + ' ' + f.text); let best = null, bs = 0; for (const [s, st] of recStems) { if (usedRec.has(s)) continue; let k = 0; for (const w of fs_) if (st.has(w)) k++; if (k > bs) { bs = k; best = s; } } best = best || S.find((s) => !usedRec.has(s)); usedRec.add(best); return best; });
  const p6 = page(6, '', `<div class="eb">Their side of the counter</div><h2 class="m">What your customer <em>reads</em>.</h2>
<div class="two"><div class="phone"><div class="ub">${esc(T.title.split('|')[0].trim().toLowerCase().replace(/[^a-z0-9]+/g, '-').slice(0, 26))}.your-site</div>
<div class="hero"><b class="c4">${fmt(B.hero.heading)}</b><p class="c3">${fmt(B.hero.text)}</p><span class="btn">${fmt(B.hero.button || T.goal)}</span></div>
<div class="ft"><p class="prob c3">${fmt(B.text.text.split(/\n+/).filter(Boolean)[0] || B.text.heading)}</p><section><b class="c1">${fmt(B.features.heading)}</b>${feats.map((f) => `<div><b class="c1">${fmt(f.title)}</b><span class="c2">${fmt(f.text)}</span></div>`).join('')}</section><section><b class="c1">${fmt(B.steps.heading)}</b><ol>${B.steps.items.slice(0, 3).map((x, i) => `<li><i>${i + 1}</i><span class="c1">${fmt(x.title)}</span></li>`).join('')}</ol></section></div>
<div class="cta"><b class="c2">${fmt(B.cta.heading)}</b><span class="btn">${fmt(B.cta.button || B.hero.button || T.goal)}</span></div></div>
<div class="side"><h3>The questions you answer every week, already answered</h3><div class="chat">${faqs.map((f) => `<p class="q c2">${fmt(f.title)}</p><p class="a c2">${fmt(f.text)}</p>`).join('')}</div>
<h3>What the page promises, and the record that keeps it true</h3><div class="kept">${feats.map((f, i) => `<div><b class="c2">${fmt(f.title)}</b><i>&rarr;</i><span class="c2">${esc(keptBy[i].name)}</span></div>`).join('')}</div>
<p class="fine">A dotted line is a fact only you know, such as your area or your hours. Getly leaves those for you. It never makes up a review, a number or a certificate.</p></div></div>`,
  'They said yes. Follow one job all the way to the money.');

  // 07 one job, start to paid
  const steps = B.steps.items.slice(0, 3);
  const stages = [
    ['The enquiry lands', 'The form on your web page puts it into Getly as a lead. Nobody retypes it.', ['Web form', 'Lead']],
    ['The quote goes out', 'Sent from the customer file by email, SMS or WhatsApp.', ['Quote', 'Message']],
    ['The work is recorded', `Your team fills in the ${lname} records, on a phone if they are out.`, [spot.name, qB.name, qD.name].filter((x, i, a) => a.indexOf(x) === i)],
    ['The invoice is paid', 'Raised from the quote, paid through your own payment gateway, receipt sent.', ['Invoice', 'Payment', 'Receipt']],
    ['They come back', 'Bookings, reminders and repeat billing bring the next job in.', ['Booking', 'Reminder']],
  ];
  const p7 = page(7, '', `<div class="eb">How it runs</div><h2 class="m">One job, from first message <em>to paid</em>.</h2>
<div class="job">${stages.map((s, i) => `<div class="st"><b>${i + 1}</b><div><h3>${s[0]}</h3><p>${esc(s[1])}</p><div class="tg">${s[2].map((x) => `<span>${esc(x)}</span>`).join('')}</div></div>${steps[i] ? `<div class="see"><small>What your customer sees</small><em class="c2">${fmt(steps[i].title)}</em><span class="c2">${fmt(steps[i].text)}</span></div>` : '<div></div>'}</div>`).join('')}</div>`,
  'That is the trade. Underneath sits the rest of the company.');

  // 08 the whole company
  const mods = [
    ['Money', [['Accounting', 'One set of books, with tax and month end.'], ['Quotes and invoices', 'Quote, invoice, take payment, send the receipt.'], ['Bank statements', 'Import a statement and match it to the books.'], ['Payroll', 'Pay your people by the rules of your country.'], ['Subscriptions', 'Bill repeat customers on their own.']]],
    ['Customers', [['Customer list', 'Every customer, with every job and message.'], ['Bookings', 'A calendar, reminders and fees for no-shows.'], ['Messages', 'Email, SMS and WhatsApp from any screen.'], ['Web pages and shop', 'Landing pages and an online store.'], ['Point of sale', 'A till for the counter, tied to stock.']]],
    ['Running it', [['Stock and buying', 'What you hold, what you need, what you ordered.'], ['Rota and people', 'Shifts, leave and staff records.'], ['Roles', 'Each person sees only what their job needs.'], ['Reports', 'Ready on day one, no report builder needed.'], ['Why?', 'Ask why a number moved. Getly explains it by rules.']]],
  ];
  const p8 = page(8, '', `<div class="eb">Under the ${esc(lname)} file</div><h2 class="m">The same system runs <em>everything else</em>.</h2>
<div class="nums"><div><b>${n}</b>${esc(lname)} records, ready</div><div><b>189</b>countries with tax settings checked</div><div><b>200+</b>reports ready on day one</div><div><b>3</b>ways to reach a customer: email, SMS, WhatsApp</div></div>
<div class="mods">${mods.map((m) => `<section><h3>${m[0]}</h3>${m[1].map((x) => `<div class="m"><b>${x[0]}</b>${x[1]}</div>`).join('')}</section>`).join('')}</div>`,
  'So how is that different from what you use now?');

  // 09 compared, then the five answers
  const rows = [
    ['Forms for the work', 'You draw them', 'Blank. You design each one', `${n} ready, named for ${lname}`],
    ['Lists and wording', 'In somebody\u2019s head', 'You type every list', `${terms.length} trade terms filled in`],
    ['Proof on the job', 'Paper, scanned later', 'Often an add-on', 'Signature and photos on the entry'],
    ['Customer messages', 'Written fresh each time', 'Empty templates', 'Written for your trade'],
    ['Web page', 'A separate project', 'A separate tool', 'Included, feeds your leads'],
    ['Books, stock, payroll', 'Separate files', 'Usually there', 'There, in the same system'],
    ['Tax rules by country', 'Ask the accountant', 'Depends on the product', 'Checked for 189 countries'],
  ];
  const p9 = page(9, '', `<div class="eb">The difference</div><h2 class="m">Built for ${esc(lname)}, <em>not bent to fit it</em>.</h2>
<div class="cmp"><div class="r h"><span></span><span>Paper and spreadsheets</span><span>General business software</span><u>Getly</u></div>${rows.map((r) => `<div class="r"><b>${r[0]}</b><span>${r[1]}</span><span>${r[2]}</span><u>${esc(r[3])}</u></div>`).join('')}</div>
<div class="ans"><h3>The five questions from page 02, answered</h3>${Q.map((q, i) => `<div><b>${i + 1}</b><i class="c2">${q[0].replace(/<\/?em>/g, '')}</i><span class="c2">${esc(q[1])}</span></div>`).join('')}</div>`,
  'One page left. It has three steps on it.');

  // 10 close
  const p10 = `<section class="pg dark close" style="--h:${hue}" data-p="10">${head(10)}<div class="body"><div class="eb">How to start</div>
<h2 class="${lname.length > 22 ? 'm' : ''}">See it with your ${n} <em>${esc(lname)}</em> records already inside.</h2>
<div class="three"><div><b>1</b><em>Tell us your trade and country</em><span>That is all Getly needs to load the right records, wording and tax settings.</span></div>
<div><b>2</b><em>Open your workspace</em><span>The ${n} records in this file are there from the first login. So are the ${terms.length} terms.</span></div>
<div><b>3</b><em>Get a quote for your company</em><span>The price depends on your size and what you use. Every company is quoted on its own.</span></div></div>
<div class="url"><a href="https://get-ly.com">get-ly.com</a><span>File ${no} of ${TOTAL.toLocaleString('en')}<br>${esc(group)}<br>${esc(sector)}</span></div></div>
<div class="trust"><div><b>Your money</b>Payments go through your own gateway.</div><div><b>Your choice</b>AI stays off until you switch it on.</div><div><b>Your people</b>Each person sees only their part.</div><div><b>Your facts</b>Nothing in your templates is made up.</div></div></section>`;

  return { all: [p1, p2, p3, p4, p5, p6, p7, p8, p9, p10], name, group, sector, no, code };
}

const FONTS = '<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin><link href="https://fonts.googleapis.com/css2?family=Instrument+Serif:ital@0;1&family=Barlow:wght@400;500;600;700&family=IBM+Plex+Mono:wght@400;500&display=swap" rel="stylesheet">';
const FIT = '<script>document.fonts.ready.then(()=>{for(const w of document.querySelectorAll(".wall")){let lo=14,hi=70;while(hi-lo>0.5){const m=(lo+hi)/2;w.style.fontSize=m+"px";if(w.scrollHeight>w.clientHeight)hi=m;else lo=m}w.style.fontSize=Math.floor(lo)+"px"}})</script><script>const z=()=>document.documentElement.style.setProperty("--z",Math.min(1,(innerWidth-16)/794));z();addEventListener("resize",z)</script>';
const doc = (t, body) => `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${t}</title>${FONTS}<style>${css}</style></head><body>${body}${FIT}</body></html>`;

const args = process.argv.slice(2);
const all = args.includes('--all');
const want = args.filter((a) => !a.startsWith('--'));
const pickCodes = all ? codes : codes.filter((c) => want.some((a) => c.includes(a)));
if (!pickCodes.length) { console.error('No trade matched. Pass part of a trade code, or --all.'); process.exit(1); }
const done = pickCodes.map((c) => {
  const d = pages(c, codes.indexOf(c));
  fs.writeFileSync(path.join(out, c + '.html'), doc(`Getly for ${esc(d.name)}`, `<div class="bar"><span>Getly &middot; The ${esc(lower(d.name))} file</span><button onclick="print()">Save as PDF</button></div>\n${d.all.join('\n')}`));
  return d;
});
if (args.includes('--check')) {
  // every page of every trade in a few big files; the script lists any box whose content does not fit
  const probe = `<pre id="res">pending</pre><script>document.fonts.ready.then(()=>{const bad=[];const sel='.body,.wall,.phone,.phone .ft,.phone .hero,.chat,.side,.idx,.job,.job .st,.mods,.ans,.mock,.redact,.hook>div:last-child,.turn q,.cover h1,.nums div,.url,.three div,.cmp .r>*,.qs li,.fn,.fc';for(const p of document.querySelectorAll('.pg')){for(const e of p.querySelectorAll(sel)){if(p.dataset.p==='1'&&e.matches('.body'))continue;const tall=e.matches('.turn q')?e.scrollHeight>62:e.matches('h1')?e.scrollHeight>e.clientHeight*1.12:e.scrollHeight>e.clientHeight+1;if(tall||e.scrollWidth>e.clientWidth+1)bad.push(p.dataset.c+' p'+p.dataset.p+' '+e.className+' '+e.scrollHeight+'>'+e.clientHeight+' '+e.scrollWidth+'>'+e.clientWidth)}const b=p.querySelector('.body');const last=b.lastElementChild;if(last&&last.getBoundingClientRect().bottom>b.getBoundingClientRect().bottom+1)bad.push(p.dataset.c+' p'+p.dataset.p+' body-clip')}document.getElementById('res').textContent='CHECKED '+document.querySelectorAll('.pg').length+'\\n'+bad.join('\\n')})</script>`;
  const per = 70;
  for (let i = 0; i < done.length; i += per) {
    const chunk = done.slice(i, i + per).map((d) => d.all.map((p) => p.replace('data-p=', `data-c="${d.code}" data-p=`)).join('')).join('');
    fs.writeFileSync(path.join(out, `_check-${i / per}.html`), doc('check', chunk + probe));
  }
}
if (all) {
  const rows = done.map((d) => `<a href="${d.code}.html" data-s="${esc((d.name + ' ' + d.sector + ' ' + d.group).toLowerCase())}"><span>${d.no}</span><b>${esc(d.name)}</b><i>${esc(d.group)} / ${esc(d.sector)}</i></a>`).join('');
  fs.writeFileSync(path.join(out, 'index.html'), `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>The Getly Trade Files</title>${FONTS}
<style>*{box-sizing:border-box}body{font:14px/1.5 'Barlow','Segoe UI',system-ui,sans-serif;background:#f4f1ea;color:#14130f;margin:0;padding:48px 16px}main{max-width:820px;margin:0 auto}h1{font:400 64px/.95 'Instrument Serif',Georgia,serif;letter-spacing:-.02em;margin:0 0 10px}p{color:#55524a;margin:0 0 22px}input{width:100%;font:inherit;padding:12px 0;border:0;border-bottom:1px solid #14130f;background:none;margin-bottom:8px;outline:0}input:focus-visible{border-bottom-width:2px}a{display:grid;grid-template-columns:56px 1fr 1fr;gap:12px;align-items:baseline;padding:9px 0;border-bottom:1px solid rgba(20,19,15,.18);color:inherit;text-decoration:none}a b{font:400 20px/1.1 'Instrument Serif',Georgia,serif}a:hover b,a:focus-visible b{font-style:italic}a span{font:11px 'IBM Plex Mono',Consolas,monospace;color:#8b877c}a i{font-style:normal;font-size:12px;color:#8b877c}@media(max-width:560px){h1{font-size:44px}a{grid-template-columns:48px 1fr}a i{display:none}}</style></head>
<body><main><h1>The Getly Trade Files</h1><p>${done.length.toLocaleString('en')} trades, ten pages each. Open one and choose Save as PDF.</p><input id="q" placeholder="Search a trade" aria-label="Search a trade" autofocus><div id="l">${rows}</div></main>
<script>const q=document.getElementById('q'),a=[...document.querySelectorAll('#l a')];q.oninput=()=>{const v=q.value.toLowerCase().trim();for(const e of a)e.style.display=e.dataset.s.includes(v)?'':'none'}</script></body></html>`);
}
console.log(`Built ${done.length} trade file(s) in ${out}`);
