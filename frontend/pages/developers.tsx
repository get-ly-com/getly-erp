import Head from 'next/head';
import { useEffect, useState } from 'react';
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
  ['405', 'That method does not work here. Only contacts and leads can be added.'],
  ['422', 'Fields failed validation (the message says which), or an Idempotency-Key was reused with different fields.'],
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
          <a href="#quickstart">Quickstart</a><a href="#pricing">Pricing</a><a href="/developers/reference">Reference</a><a href="#sdk">SDK</a><a href="#try">Try it</a><a href="#errors">Errors</a>
        </nav>
        <a className={s.ghost} href={`${APP}/login?next=/dashboard/api`}>Sign in</a>
        <a className={s.cta} href={`${APP}/dashboard/api`}>Get API key</a>
      </header>

      <section className={s.hero}>
        <div>
          <div className={s.eyebrow}>Get-ly Developer Platform</div>
          <h1>Your business data, one API call away</h1>
          <p>Read and write CRM contacts, leads, deals, invoices and stock from your own apps. One secret key, predictable JSON, and you only pay for the calls you make.</p>
          <div className={s.actions}>
            <a className={s.cta} href={`${APP}/dashboard/api`}>Create a free key →</a>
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
        <p className={s.lead}>Base URL <code>{BASE}</code>. Authenticate every request with a bearer key. The full spec is here as <a href="/api/openapi" download="getly-openapi.json">OpenAPI 3.1 (download)</a>, and every field, error and webhook event is in the <a href="/developers/reference">full reference</a>. Import it into Postman, Insomnia or a code generator.</p>
        <div className={s.ref}>
          <nav className={s.side}>
            {RESOURCES.map((r) => <a key={r.name} href={`#r-${r.name}`}>{r.name}</a>)}
            <a href="#paging">Paging</a><a href="#idempotency">Idempotency</a><a href="#errors">Errors</a><a href="#limits">Limits</a>
          </nav>
          <div>
            {RESOURCES.map((r) => (
              <div className={s.endpoint} id={`r-${r.name}`} key={r.name}>
                <h3><span className={s.verb}>GET</span>/{r.name}</h3>
                <p>{r.desc}</p>
                <h3><span className={s.verb}>GET</span>/{r.name}/:id</h3>
                <p>One record by id.</p>
                {r.write && (<><h3><span className={`${s.verb} ${s.post}`}>POST</span>/{r.name}</h3>
                  <p>Create one. Needs a read-and-write key. Matching email returns the existing record with <code>created: false</code>. Send an <code>Idempotency-Key</code> header to make retries safe.</p></>)}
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
            <div className={s.endpoint} id="idempotency">
              <h3>Idempotency</h3>
              <p>Add <code>Idempotency-Key: any-unique-string</code> to a POST. If you send the same key again within 24 hours, you get the first answer back (with <code>Idempotent-Replayed: true</code>) and no second record is added. The same key with different fields gets a 422. Failed requests are not remembered, so you can fix them and send them again.</p>
            </div>
            <div className={s.endpoint} id="limits">
              <h3>Limits</h3>
              <p>60 calls a minute per key, 120 a minute per IP. Up to 20 active keys per company. Rate-limit headers (<code>RateLimit-*</code>) come back on every response.</p>
            </div>
          </div>
        </div>
      </section>

      <SdkSection />
      <TryIt />

      <footer className={s.foot}>
        © {new Date().getFullYear()} Get-ly · <a href={`${APP}/dashboard/api`}>Dashboard</a> · <a href="mailto:developers@get-ly.com">developers@get-ly.com</a>
      </footer>
    </div>
  );
}

const SDK_SAMPLE = `// Download getly.js (and getly.d.ts for types) into your project
import { Getly, ValidationError, RateLimitError } from './getly.js';

const getly = new Getly(process.env.GETLY_API_KEY);

// One page
const page = await getly.invoices.list({ limit: 50 });

// Every record, page by page
for await (const contact of getly.contacts.all()) console.log(contact.email);

// Safe to retry: the same idempotency key never adds the lead twice
try {
  const { created, data } = await getly.leads.create(
    { name: 'Ada Lovelace', email: 'ada@example.com', source: 'Website' },
    { idempotencyKey: \`signup-\${formId}\` }
  );
} catch (err) {
  if (err instanceof ValidationError) console.log(err.message); // plain English, e.g. "The email is not valid"
  else if (err instanceof RateLimitError) console.log('Try again in', err.retryAfter, 'seconds');
  else throw err;
}`;

function SdkSection() {
  return (
    <section className={s.section} id="sdk">
      <h2>JavaScript and TypeScript SDK</h2>
      <p className={s.lead}>One file, no dependencies. Works in Node 18+, Deno, Bun, edge functions and browsers.</p>
      <div className={s.actions} style={{ marginBottom: 16 }}>
        <a className={s.cta} href="/sdk/getly.js" download>Download getly.js</a>
        <a className={s.ghost} href="/sdk/getly.d.ts" download>Download getly.d.ts</a>
        <a className={s.ghost} href="/openapi.json" download="getly-openapi.json">OpenAPI spec</a>
      </div>
      <div className={s.code}><pre>{SDK_SAMPLE}</pre></div>
      <div className={s.grid3} style={{ marginTop: 16 }}>
        <div className={s.tile}><h3>Typed</h3><p>Every record, page and error has a type in getly.d.ts, so your editor fills in field names for you.</p></div>
        <div className={s.tile}><h3>Retries built in</h3><p>Network errors, 429s and 5xx answers are tried again with a growing wait. Every POST gets an idempotency key, so a retry never writes twice.</p></div>
        <div className={s.tile}><h3>Clear errors</h3><p>AuthenticationError, PermissionError, NotFoundError, ValidationError, RateLimitError, PaymentRequiredError and ConnectionError, each with <code>status</code> and <code>body</code>.</p></div>
      </div>
    </section>
  );
}

type Param = { name: string; in: string; required?: boolean };
type Op = { method: string; path: string; summary: string; params: Param[]; body: boolean; server?: string };

const SAMPLE_BODY = '{\n  "name": "Ada Lovelace",\n  "email": "ada@example.com"\n}';

function TryIt() {
  const [ops, setOps] = useState<Op[] | null>(null);
  const [open, setOpen] = useState('');
  const [key, setKey] = useState('');
  const [values, setValues] = useState<Record<string, string>>({});
  const [body, setBody] = useState(SAMPLE_BODY);
  const [result, setResult] = useState<{ status: number; text: string } | null>(null);
  const [busy, setBusy] = useState(false);
  const [sameHost, setSameHost] = useState(false);

  useEffect(() => {
    // On api.get-ly.com the API lives at the same address, so calls work straight from this page
    setSameHost(window.location.host.startsWith('api.'));
    fetch('/openapi.json').then((r) => r.json()).then((spec) => {
      const list: Op[] = [];
      for (const [path, item] of Object.entries<any>(spec.paths)) {
        for (const [method, op] of Object.entries<any>(item)) {
          list.push({
            method: method.toUpperCase(), path, summary: op.summary,
            params: (op.parameters || []).map((p: any) => (p.$ref ? spec.components.parameters[p.$ref.split('/').pop()] : p)),
            body: Boolean(op.requestBody), server: op.servers?.[0]?.url
          });
        }
      }
      setOps(list);
    }).catch(() => setOps([]));
  }, []);

  const id = (op: Op) => `${op.method} ${op.path}`;
  const choose = (op: Op) => { setOpen(open === id(op) ? '' : id(op)); setResult(null); setValues({}); };

  const send = async (op: Op) => {
    setBusy(true);
    setResult(null);
    try {
      const root = op.server ? (sameHost ? '/api' : op.server) : (sameHost ? '/api/v1' : BASE);
      let path = op.path;
      const query = new URLSearchParams();
      const headers: Record<string, string> = {};
      for (const p of op.params) {
        const v = (values[p.name] || '').trim();
        if (!v) continue;
        if (p.in === 'path') path = path.replace(`{${p.name}}`, encodeURIComponent(v));
        else if (p.in === 'query') query.set(p.name, v);
        else if (p.in === 'header') headers[p.name] = v;
      }
      if (/\{.+\}/.test(path)) throw new Error('Fill in every field in the address first');
      if (!op.server) headers.Authorization = `Bearer ${key.trim()}`;
      if (op.body) headers['Content-Type'] = 'application/json';
      const qs = query.toString();
      const res = await fetch(`${root}${path}${qs ? `?${qs}` : ''}`, { method: op.method, headers, body: op.body ? body : undefined });
      const text = await res.text();
      let pretty = text;
      try { pretty = JSON.stringify(JSON.parse(text), null, 2); } catch { /* not JSON */ }
      setResult({ status: res.status, text: pretty });
    } catch (err: any) {
      setResult({ status: 0, text: err.message === 'Failed to fetch' ? 'This page could not reach the API. Try it from api.get-ly.com, or copy the request into cURL.' : err.message });
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className={s.section} id="try">
      <h2>Try it</h2>
      <p className={s.lead}>Every endpoint in the spec. Paste a key to send real requests. The key stays in this tab and is never saved. These calls count toward your usage like any other.</p>
      <label style={{ display: 'grid', gap: 4, maxWidth: 520, marginBottom: 16, fontSize: 14 }}>API key
        <input type="password" autoComplete="off" placeholder="gk_..." value={key} onChange={(e) => setKey(e.target.value)} />
      </label>
      {ops === null && <p className={s.lead}>Loading the endpoints...</p>}
      {ops?.length === 0 && <p className={s.lead}>The endpoint list could not be loaded. You can still <a href="/openapi.json" download="getly-openapi.json">download the spec</a>.</p>}
      {ops?.map((op) => (
        <div className={s.endpoint} key={id(op)}>
          <h3>
            <button type="button" onClick={() => choose(op)} aria-expanded={open === id(op)}
              style={{ all: 'unset', cursor: 'pointer', display: 'flex', gap: 10, alignItems: 'center', flexWrap: 'wrap' }}>
              <span className={`${s.verb} ${op.method === 'POST' ? s.post : ''}`}>{op.method}</span>{op.path}
              <span style={{ fontFamily: 'system-ui, sans-serif', fontWeight: 400, fontSize: 14, color: 'var(--muted)' }}>{op.summary}</span>
            </button>
          </h3>
          {open === id(op) && (
            <div style={{ display: 'grid', gap: 10, marginTop: 10 }}>
              {op.params.map((p) => (
                <label key={p.name} style={{ display: 'grid', gap: 4, fontSize: 14 }}>
                  <span>{p.name} <small style={{ color: 'var(--muted)' }}>{p.in}{p.required ? ', required' : ''}</small></span>
                  <input value={values[p.name] || ''} onChange={(e) => setValues({ ...values, [p.name]: e.target.value })} />
                </label>
              ))}
              {op.body && (
                <label style={{ display: 'grid', gap: 4, fontSize: 14 }}>JSON body
                  <textarea rows={6} style={{ fontFamily: 'ui-monospace, Menlo, Consolas, monospace' }} value={body} onChange={(e) => setBody(e.target.value)} />
                </label>
              )}
              <div className={s.actions}>
                <button type="button" className={s.cta} disabled={busy || (!op.server && !key.trim())} onClick={() => send(op)}>{busy ? 'Sending...' : 'Send request'}</button>
                {!op.server && !key.trim() && <span style={{ color: 'var(--muted)', fontSize: 14, alignSelf: 'center' }}>Paste a key above first</span>}
              </div>
              {result && <div className={s.code}><pre>{result.status ? `${result.status}\n\n` : ''}{result.text}</pre></div>}
            </div>
          )}
        </div>
      ))}
    </section>
  );
}
