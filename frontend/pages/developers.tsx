import Head from 'next/head';
import { useState } from 'react';
import s from '@/styles/developers.module.css';

// Public developer portal. Served at api.get-ly.com (see middleware.ts) and at /developers.
const APP = 'https://app.get-ly.com';
const BASE = 'https://api.get-ly.com/api/v1';
const PRICES = { freeReads: 10000, freeWrites: 1000, read: 0.5, write: 2 };

const SAMPLES: Record<string, string> = {
  curl: `curl ${BASE}/invoices?limit=2 \\
  -H "Authorization: Bearer $GETLY_API_KEY"`,
  node: `const res = await fetch('${BASE}/leads', {
  method: 'POST',
  headers: {
    Authorization: \`Bearer \${process.env.GETLY_API_KEY}\`,
    'Content-Type': 'application/json'
  },
  body: JSON.stringify({ name: 'Ada Lovelace', email: 'ada@example.com' })
});
const { created, data } = await res.json();`,
  python: `import os, requests

r = requests.get(
    "${BASE}/contacts",
    headers={"Authorization": f"Bearer {os.environ['GETLY_API_KEY']}"},
    params={"limit": 25},
)
print(r.json()["data"])`
};

const RESOURCES = [
  { name: 'contacts', write: true, desc: 'CRM contacts: id, name, email, phone, job_title, company_id, source, created_at, updated_at' },
  { name: 'leads', write: true, desc: 'Leads: id, name, email, phone, company_name, status, score, campaign, created_at' },
  { name: 'invoices', write: false, desc: 'Invoices: id, invoice_number, status, customer_name, currency, amount, amount_paid, due_date' },
  { name: 'deals', write: false, desc: 'Deals: id, title, value, stage, status, contact_id, expected_close' },
  { name: 'items', write: false, desc: 'Stock items: id, sku, name, quantity, price, reorder_level' }
];

const ERRORS = [
  ['200 / 201', 'Worked. 201 when a new record was created.'],
  ['401', 'Missing, wrong or revoked key.'],
  ['402', 'Payment needed (paid plans, coming soon).'],
  ['403', 'Read-only key tried to write.'],
  ['404', 'Unknown resource or record.'],
  ['422', 'Fields failed validation; the message says which.'],
  ['429', 'Rate limited (60 calls a minute per key) or the free monthly limit is used up.']
];

export default function Developers() {
  const [lang, setLang] = useState<keyof typeof SAMPLES>('curl');
  const [reads, setReads] = useState(100000);
  const [writes, setWrites] = useState(5000);
  const cost = Math.max(reads - PRICES.freeReads, 0) / 1000 * PRICES.read + Math.max(writes - PRICES.freeWrites, 0) / 1000 * PRICES.write;

  return (
    <div className={s.page}>
      <Head>
        <title>Get-ly API for developers</title>
        <meta name="description" content="Build on Get-ly. REST API for CRM, invoices, deals and stock. Free during beta: 10,000 reads and 1,000 writes a month." />
      </Head>
      <header className={s.top}>
        <a className={s.brand} href="/">Get-ly <span>API</span></a>
        <nav className={s.topLinks}>
          <a href="#quickstart">Quickstart</a><a href="#pricing">Pricing</a><a href="#reference">Reference</a><a href="#errors">Errors</a>
        </nav>
        <a className={s.ghost} href={`${APP}/login?next=/saas/api`}>Sign in</a>
        <a className={s.cta} href={`${APP}/saas/api`}>Get API key</a>
      </header>

      <section className={s.hero}>
        <div>
          <div className={s.eyebrow}>Get-ly Developer Platform</div>
          <h1>Your business data, one API call away</h1>
          <p>Read and write CRM contacts, leads, deals, invoices and stock from your own apps. One secret key, predictable JSON, and you only pay for the calls you make.</p>
          <div className={s.actions}>
            <a className={s.cta} href={`${APP}/saas/api`}>Create a free key →</a>
            <a className={s.ghost} href="#reference">Read the docs</a>
          </div>
        </div>
        <div className={s.code}>
          <div className={s.codeTabs}>
            {Object.keys(SAMPLES).map((l) => <button key={l} className={lang === l ? s.on : ''} onClick={() => setLang(l)}>{l === 'node' ? 'Node.js' : l === 'curl' ? 'cURL' : 'Python'}</button>)}
          </div>
          <pre>{SAMPLES[lang]}</pre>
        </div>
      </section>

      <section className={s.section} id="quickstart">
        <h2>Live in three steps</h2>
        <p className={s.lead}>From sign-up to first response in under five minutes.</p>
        <div className={s.grid3}>
          <div className={s.tile}><h3>1. Create a key</h3><p>Sign in at app.get-ly.com → Developer API → API keys. Pick read-only or read and write.</p></div>
          <div className={s.tile}><h3>2. Call the API</h3><p>Send <code>Authorization: Bearer gk_…</code> to <code>{BASE}</code>. Responses are JSON with paging.</p></div>
          <div className={s.tile}><h3>3. Watch usage</h3><p>See calls, charges and per-key usage live. See how much of your free monthly limit is left.</p></div>
        </div>
      </section>

      <section className={s.section} id="pricing">
        <h2>Free during beta</h2>
        <p className={s.lead}>The API is free right now, up to the monthly limits below. Pay-as-you-go pricing for higher volume is coming soon, and nobody is charged without notice.</p>
        <div className={s.price}>
          <div className={s.priceRow}><span>Call type</span><span>Free every month</span><span>Pay as you go (soon)</span></div>
          <div className={s.priceRow}><span>Read (GET)</span><strong>{PRICES.freeReads.toLocaleString()}</strong><strong>${PRICES.read.toFixed(2)} <small>/ 1,000</small></strong></div>
          <div className={s.priceRow}><span>Write (POST)</span><strong>{PRICES.freeWrites.toLocaleString()}</strong><strong>${PRICES.write.toFixed(2)} <small>/ 1,000</small></strong></div>
          <div className={s.priceRow}><span>Enterprise volume</span><span>Custom</span><span><a href="mailto:sales@get-ly.com">Talk to sales</a></span></div>
        </div>
        <div className={s.calc}>
          <label>Reads a month<input type="number" min={0} value={reads} onChange={(e) => setReads(Math.max(0, Number(e.target.value)))} /></label>
          <label>Writes a month<input type="number" min={0} value={writes} onChange={(e) => setWrites(Math.max(0, Number(e.target.value)))} /></label>
          <div className={s.calcOut}>${cost.toFixed(2)} <small style={{ fontSize: 14, fontWeight: 500 }}>/ month</small></div>
        </div>
      </section>

      <section className={s.section} id="reference">
        <h2>API reference</h2>
        <p className={s.lead}>Base URL <code>{BASE}</code>. Authenticate every request with a bearer key.</p>
        <div className={s.ref}>
          <nav className={s.side}>
            {RESOURCES.map((r) => <a key={r.name} href={`#r-${r.name}`}>{r.name}</a>)}
            <a href="#paging">Paging</a><a href="#errors">Errors</a><a href="#limits">Limits</a>
          </nav>
          <div>
            {RESOURCES.map((r) => (
              <div className={s.endpoint} id={`r-${r.name}`} key={r.name}>
                <h3><span className={s.verb}>GET</span>/{r.name}</h3>
                <p>{r.desc}</p>
                <h3><span className={s.verb}>GET</span>/{r.name}/:id</h3>
                <p>One record by id.</p>
                {r.write && (<><h3><span className={`${s.verb} ${s.post}`}>POST</span>/{r.name}</h3>
                  <p>Create one. Needs a read-and-write key. Matching email returns the existing record with <code>created: false</code>.</p></>)}
              </div>
            ))}
            <div className={s.endpoint} id="paging">
              <h3>Paging</h3>
              <p><code>?limit=1..100</code> (default 25) and <code>?offset=</code>. When <code>has_more</code> is true, request again with <code>offset=next_offset</code>.</p>
            </div>
            <div className={s.endpoint} id="errors">
              <h3>Errors</h3>
              <p>Errors return JSON <code>{'{ "error": "message" }'}</code> with the status below.</p>
              <table className={s.table}><tbody>{ERRORS.map(([c, t]) => <tr key={c}><td><code>{c}</code></td><td>{t}</td></tr>)}</tbody></table>
            </div>
            <div className={s.endpoint} id="limits">
              <h3>Limits</h3>
              <p>60 calls a minute per key, 120 a minute per IP. Up to 20 active keys per company. Rate-limit headers (<code>RateLimit-*</code>) come back on every response.</p>
            </div>
          </div>
        </div>
      </section>

      <footer className={s.foot}>
        © {new Date().getFullYear()} Get-ly · <a href={`${APP}/saas/api`}>Dashboard</a> · <a href="mailto:developers@get-ly.com">developers@get-ly.com</a>
      </footer>
    </div>
  );
}
