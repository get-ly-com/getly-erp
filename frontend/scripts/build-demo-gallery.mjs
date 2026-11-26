// Builds the get-ly.com gallery of the 100 industry demo shops: website/demo-shops/index.html (+ data.json that
// the database loads the shops from). Reuses the site's header and footer from website/pricing/index.html.
// Run: node frontend/scripts/build-demo-gallery.mjs "<path to ALLAH KAREEM/website>"
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const site = process.argv[2];
if (!site) { console.error('Pass the website folder'); process.exit(1); }
const g = JSON.parse(readFileSync(join(here, 'demo-shops', 'gallery.json'), 'utf8'));
const tpl = readFileSync(join(site, 'pricing', 'index.html'), 'utf8');
const esc = (s) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

const title = '100 demo shops, one for every online industry | Getly';
const desc = 'See a ready-made Getly web shop for your industry: clothing, makeup, coffee, furniture, pet food and 95 more. Every one is live; browse it like a shopper.';
let head = tpl.slice(0, tpl.indexOf('</head>'));
head = head.replace(/<title>[\s\S]*?<\/title>/, `<title>${esc(title)}</title>`)
  .replace(/<meta name="description" content="[^"]*">/, `<meta name="description" content="${esc(desc)}">`)
  .replace(/https:\/\/get-ly\.com\/pricing\//g, 'https://get-ly.com/demo-shops/')
  .replace(/(property="og:title" content=")[^"]*/, `$1${esc(title)}`).replace(/(name="twitter:title" content=")[^"]*/, `$1${esc(title)}`)
  .replace(/(property="og:description" content=")[^"]*/, `$1${esc(desc)}`).replace(/(name="twitter:description" content=")[^"]*/, `$1${esc(desc)}`)
  .replace(/<script type="application\/ld\+json">[\s\S]*?<\/script>/, '');
const bodyStart = tpl.indexOf('<body>');
const headerEnd = tpl.indexOf('</header>') + '</header>'.length;
const header = tpl.slice(bodyStart, headerEnd).replace(' aria-current="page"', '');
const footer = tpl.slice(tpl.indexOf('<footer class="gx-foot"'), tpl.indexOf('<script src="/assets/chrome.js"') + '<script src="/assets/chrome.js" defer></script>'.length);

const groups = Array.from(new Set(g.map((x) => x.group)));
const card = (x) => `<a class="ds-card" href="/store/${esc(x.slug)}/" data-group="${esc(x.group)}" data-q="${esc(`${x.name} ${x.group} ${x.brand || ''}`.toLowerCase())}">
  <span class="ds-pic">${x.hero ? `<img src="${esc(x.hero)}" alt="" loading="lazy" referrerpolicy="no-referrer">` : ''}</span>
  <span class="ds-body"><small>${esc(x.name)}</small><strong>${esc(x.brand || x.name)}</strong><em>${esc(x.tagline || x.title)}</em>
  <span class="ds-tags">${x.subscribe ? '<i>Subscribe and save</i>' : ''}${x.preorder ? '<i>Pre-orders</i>' : ''}<i>${esc(x.theme)}</i></span></span></a>`;

const page = `${head}
<style>
.ds-hero{max-width:1180px;margin:0 auto;padding:140px 24px 24px}
.ds-hero h1{font-family:var(--display);font-size:clamp(36px,5.4vw,64px);line-height:1.02;letter-spacing:-.035em;margin:0 0 16px;max-width:15ch;color:var(--ink)}
.ds-hero h1 em{font-family:var(--serif);font-style:italic;font-weight:400;color:var(--signal)}
.ds-hero p{font-size:18px;line-height:1.55;color:var(--ink2);max-width:62ch;margin:0}
.ds-tools{max-width:1180px;margin:0 auto;padding:18px 24px;display:flex;flex-wrap:wrap;gap:8px;align-items:center;position:sticky;top:76px;z-index:5;background:color-mix(in srgb,var(--bg) 92%,transparent);backdrop-filter:blur(10px)}
.ds-tools button{border:1px solid var(--line);background:var(--card);border-radius:999px;padding:8px 15px;font:inherit;font-size:14px;cursor:pointer;color:var(--ink)}
.ds-tools button:hover{border-color:var(--mute)}
.ds-tools button[aria-pressed=true]{background:var(--signal);color:#111;border-color:var(--signal);font-weight:600}
.ds-tools input{margin-left:auto;min-width:240px;border:1px solid var(--line);border-radius:999px;padding:9px 16px;font:inherit;font-size:14px;background:var(--card);color:var(--ink)}
.ds-tools input::placeholder{color:var(--mute)}
.ds-grid{max-width:1180px;margin:0 auto;padding:8px 24px 96px;display:grid;grid-template-columns:repeat(auto-fill,minmax(260px,1fr));gap:18px}
.ds-card{display:grid;grid-template-rows:auto 1fr;border:1px solid var(--line);border-radius:20px;overflow:hidden;background:var(--card);color:var(--ink);text-decoration:none;transition:transform .18s ease,border-color .18s ease}
.ds-card:hover{transform:translateY(-3px);border-color:var(--signal)}
.ds-card:focus-visible{outline:3px solid var(--signal);outline-offset:2px}
.ds-pic{aspect-ratio:16/10;background:var(--sunk);overflow:hidden;display:block}
.ds-pic img{width:100%;height:100%;object-fit:cover;display:block}
.ds-body{display:grid;gap:5px;padding:15px 17px 18px}
.ds-body small{font-family:var(--mono);font-size:11px;text-transform:uppercase;letter-spacing:.08em;color:var(--mute)}
.ds-body strong{font-size:18px;letter-spacing:-.015em}
.ds-body em{font-style:normal;font-size:14px;color:var(--ink2);line-height:1.45}
.ds-tags{display:flex;flex-wrap:wrap;gap:6px;margin-top:8px}
.ds-tags i{font-style:normal;font-size:12px;padding:3px 10px;border-radius:999px;background:var(--sunk);color:var(--ink2);border:1px solid var(--line)}
.ds-none{max-width:1180px;margin:0 auto;padding:0 24px 60px;color:var(--ink2)}
@media (max-width:640px){.ds-hero{padding-top:110px}.ds-tools{top:64px}.ds-tools input{margin-left:0;width:100%}}
@media (prefers-reduced-motion:reduce){.ds-card{transition:none}.ds-card:hover{transform:none}}
</style>
</head>${header}
<main id="main">
<section class="ds-hero">
  <h1>See your shop <em>before</em> you build it</h1>
  <p>100 live demo shops, one for each of the biggest online industries. Each uses a ready-made Getly shop kit: its own theme, home page, collections and the buying options that suit it. Open yours and browse it like a shopper.</p>
</section>
<div class="ds-tools" role="group" aria-label="Filter the demo shops">
  <button type="button" aria-pressed="true" data-g="">All ${g.length}</button>
  ${groups.map((x) => `<button type="button" aria-pressed="false" data-g="${esc(x)}">${esc(x)}</button>`).join('\n  ')}
  <input type="search" placeholder="Find your industry, e.g. shoes" aria-label="Find your industry">
</div>
<p class="ds-none" hidden role="status">No demo shop matches. Try a shorter word.</p>
<div class="ds-grid">
${g.map(card).join('\n')}
</div>
</main>
<script>
(function(){var g='',q='';var cards=[].slice.call(document.querySelectorAll('.ds-card'));var none=document.querySelector('.ds-none');
function run(){var n=0;cards.forEach(function(c){var ok=(!g||c.dataset.group===g)&&(!q||c.dataset.q.indexOf(q)>-1);c.hidden=!ok;if(ok)n++;});none.hidden=n>0;}
[].forEach.call(document.querySelectorAll('.ds-tools button'),function(b){b.addEventListener('click',function(){g=b.dataset.g;[].forEach.call(document.querySelectorAll('.ds-tools button'),function(x){x.setAttribute('aria-pressed',x===b?'true':'false');});run();});});
document.querySelector('.ds-tools input').addEventListener('input',function(e){q=e.target.value.trim().toLowerCase();run();});})();
</script>
${footer}
</body></html>
`;
mkdirSync(join(site, 'demo-shops'), { recursive: true });
writeFileSync(join(site, 'demo-shops', 'index.html'), page);
copyFileSync(join(here, 'demo-shops', 'data.json'), join(site, 'demo-shops', 'data.json'));
console.log(`Gallery written: ${g.length} shops in ${groups.length} groups.`);
