import Head from 'next/head';
import Link from 'next/link';
import { ERRORS, EVENTS, LIST_PARAMS, RESOURCES, WRITE_FIELDS, apiBase } from '@/lib/apiSpec';
import s from '@/styles/apiReference.module.css';

// Full public API reference, built from lib/apiSpec.ts (the same source as /api/openapi)
export default function ApiReference() {
  const base = apiBase();
  return (
    <div className={s.page}>
      <Head>
        <title>ErpJoy API reference</title>
        <meta name="description" content="Every endpoint, field, error and webhook event in the ErpJoy API." />
      </Head>
      <aside className={s.side}>
        <Link href="/developers" className={s.brand}>ErpJoy API</Link>
        <nav>
          <a href="#auth">Authentication</a>
          <a href="#sandbox">Sandbox</a>
          <a href="#paging">Paging</a>
          {RESOURCES.map((r) => <a key={r.name} href={`#${r.name}`}>{r.label}</a>)}
          <a href="#errors">Errors</a>
          <a href="#webhooks">Webhooks</a>
          <a href="#outgoing-events">Outgoing events</a>
          <a href="#signing">Verifying signatures</a>
          <a href="/api/openapi">OpenAPI JSON</a>
        </nav>
      </aside>
      <main className={s.main}>
        <h1>API reference</h1>
        <p className={s.lead}>Base address <code>{base}</code>. All requests and answers are JSON. Dates and times are UTC; amounts are in the record’s own currency.</p>

        <section id="auth">
          <h2>Authentication</h2>
          <p>Send an API key in the <code>Authorization</code> header. Owners and admins make keys under Integrations → API keys. A key is read-only or read-and-write, and belongs to one company.</p>
          <pre>{`curl ${base}/contacts \\\n  -H "Authorization: Bearer gk_your_key"`}</pre>
          <p>Use keys only from your own server. Each key can make 60 requests a minute.</p>
        </section>

        <section id="sandbox">
          <h2>Sandbox</h2>
          <p>Under Integrations → Sandbox you can make a sandbox key. Each one comes with its own empty sandbox company, so you can build and test without touching live books. Sandbox keys use the same address and behave exactly like live keys.</p>
        </section>

        <section id="paging">
          <h2>Lists and paging</h2>
          <p><code>GET /&lt;resource&gt;</code> returns the oldest records first.</p>
          <table><thead><tr><th>Query</th><th>Meaning</th></tr></thead>
            <tbody>{LIST_PARAMS.map((p) => <tr key={p.name}><td><code>{p.name}</code></td><td>{p.note}</td></tr>)}</tbody></table>
          <pre>{`{ "object": "list", "resource": "invoices", "data": [ … ],\n  "limit": 25, "offset": 0, "has_more": true, "next_offset": 25 }`}</pre>
        </section>

        {RESOURCES.map((r) => (
          <section key={r.name} id={r.name}>
            <h2>{r.label}</h2>
            <div className={s.endpoints}>
              <div><span className={s.get}>GET</span><code>/{r.name}</code></div>
              <div><span className={s.get}>GET</span><code>/{r.name}/{'{id}'}</code></div>
              {r.writable && <div><span className={s.post}>POST</span><code>/{r.name}</code></div>}
            </div>
            <table><thead><tr><th>Field</th><th>Type</th><th>Notes</th></tr></thead>
              <tbody>{r.fields.map((x) => <tr key={x.name}><td><code>{x.name}</code></td><td>{x.type}</td><td>{x.note || ''}</td></tr>)}</tbody></table>
            {r.writable && (
              <>
                <h3>Adding</h3>
                <p>Needs a read-and-write key. Sending the same person twice is safe: the answer is <code>200</code> with <code>created: false</code> and the existing record. Send an <code>Idempotency-Key</code> header so retries return the first answer.</p>
                <table><thead><tr><th>Body field</th><th>Notes</th></tr></thead>
                  <tbody>{WRITE_FIELDS[r.name].map((x) => <tr key={x.name}><td><code>{x.name}</code></td><td>{x.note || ''}</td></tr>)}</tbody></table>
                <pre>{`curl -X POST ${base}/${r.name} \\\n  -H "Authorization: Bearer gk_your_key" \\\n  -H "Content-Type: application/json" \\\n  -H "Idempotency-Key: signup-4821" \\\n  -d '{"name": "Ada Lovelace", "email": "ada@example.com"}'`}</pre>
              </>
            )}
          </section>
        ))}

        <section id="errors">
          <h2>Errors</h2>
          <p>Errors come back as <code>{'{ "error": "…" }'}</code>.</p>
          <table><thead><tr><th>Status</th><th>Meaning</th></tr></thead>
            <tbody>{ERRORS.map(([code, text]) => <tr key={code}><td>{code}</td><td>{text}</td></tr>)}</tbody></table>
        </section>

        <section id="webhooks">
          <h2>Webhooks</h2>
          <p>Add a webhook under Integrations → Webhooks and pick events. We POST a signed JSON message to your https address. Any 2xx answer marks it delivered; anything else (or no answer in 5 seconds) is retried up to 5 times with growing gaps. Every attempt is in the webhook’s delivery log, where you can also resend. A webhook that keeps failing is switched off and owners are told.</p>
          <pre>{`{ "id": "delivery uuid", "event": "invoice.paid", "company_id": "…",\n  "created_at": "2026-11-12T18:19:32Z", "data": { … } }`}</pre>
          <table><thead><tr><th>Event</th><th>When</th><th>data</th></tr></thead>
            <tbody>{EVENTS.map((e) => <tr key={e.name}><td><code>{e.name}</code></td><td>{e.when}</td><td>{e.fields}</td></tr>)}</tbody></table>
        </section>

        <section id="outgoing-events">
          <h2>Outgoing events</h2>
          <p>Under Integrations → Outgoing events you connect an address once and pick record changes to send: customers, suppliers, products, contacts, deals, orders, employees, jobs, bookings, projects, tickets and more, each as <code>created</code>, <code>updated</code> or <code>deleted</code> (for example <code>customer.updated</code>; <code>customer.*</code> takes all three). The Event list tab shows every event with its fields and a sample.</p>
          <p>Messages are signed like other webhooks (see below). The body&apos;s <code>data</code> holds <code>event_type</code>, <code>record_table</code>, <code>record_id</code>, <code>occurred_at</code>, <code>idempotency_key</code>, <code>replay</code> and <code>payload</code>. For changes, <code>payload.record</code> is the record, and on updates <code>payload.changed</code> lists the changed fields and <code>payload.previous</code> their old values. Tokens, secrets and bank or card numbers are never included. A record over 32 KB is cut to its id and the changed fields, with <code>trimmed: true</code>.</p>
          <p>Use <code>idempotency_key</code> to ignore repeats: it stays the same on every retry and when you send an event again from Deliveries (where <code>replay</code> is <code>true</code>). Test sends carry <code>test: true</code>. A connection can have a filter (for example <code>total</code> is more than 10000); events that don&apos;t pass are not sent.</p>
        </section>
        <section id="signing">
          <h2>Verifying signatures</h2>
          <p>Each message has <code>X-Webhook-Id</code>, <code>X-Webhook-Event</code>, <code>X-Webhook-Timestamp</code> and <code>X-Webhook-Signature</code>. The signature is <code>sha256=</code> followed by the hex HMAC-SHA256 of <code>timestamp + "." + raw body</code>, keyed with the webhook’s secret. Check it against the raw bytes, compare in constant time, and reject old timestamps. Use <code>X-Webhook-Id</code> to ignore repeats.</p>
          <pre>{`import crypto from 'node:crypto';

function verify(rawBody, headers, secret) {
  const stamp = headers['x-webhook-timestamp'];
  if (Math.abs(Date.now() / 1000 - Number(stamp)) > 300) return false;
  const want = 'sha256=' + crypto.createHmac('sha256', secret)
    .update(stamp + '.' + rawBody).digest('hex');
  const got = String(headers['x-webhook-signature'] || '');
  return want.length === got.length &&
    crypto.timingSafeEqual(Buffer.from(want), Buffer.from(got));
}`}</pre>
        </section>
      </main>
    </div>
  );
}
