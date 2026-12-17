// E-invoicing gateway: one way to send invoices to, and receive supplier invoices from, a certified
// e-invoicing network (Pagero, Sovos, Avalara, ClearTax, any Peppol access point) plus a local sandbox.
// Every adapter has the same shape:
//   submit(canonical, { xml, settings }) -> { provider_ref, status, response }
//   status(provider_ref, { doc }) / cancel(provider_ref, { doc }) -> { provider_ref, status, response }
//   fetchInbound(since) -> [{ provider_ref, supplier_name, number, issue_date, currency, total, lines, xml }]
//   validate(country, canonical) -> { ok, errors, warnings }
//   webhook: { secretConfigured(), verify(rawBody, headers), parse(body) -> { provider_ref, status } }
// Provider keys live only in this service's environment. Nothing is sent until a company turns the
// gateway on and the provider's keys are present; the sandbox never leaves the server.
// Database side: supabase-migration-119-einvoice-gateway.sql.
'use strict';
const express = require('express');
const { svcClient } = require('../svc-client');
const { toUbl } = require('./ubl');
const { ProviderError } = require('./http');

const ADAPTERS = Object.fromEntries(['sandbox', 'pagero', 'sovos', 'avalara', 'cleartax', 'peppol_ap']
  .map((id) => [id, require(`./${id}`)]));

const userError = (message, status = 400) => Object.assign(new Error(message), { status });
const reply = (sendError, res, error) => {
  if (error instanceof ProviderError) return res.status(error.status).json({ error: error.message });
  return sendError(res, error);
};

// Provider status callbacks: the accounting key (SERVER_KEY_ACCOUNTING) through public.svc_call (migration 3214)
let serviceDb = null;
const service = () => {
  if (!serviceDb) serviceDb = svcClient('SERVER_KEY_ACCOUNTING')?.schema('einvoice') || null;
  return serviceDb;
};

module.exports = (app, { sendError, UUID, supabaseFor }) => {
  // ---- Provider status callbacks (public, no signed-in user) ----
  // The gateway must forward /api/einvoice/webhook/:provider here untouched (raw body, signature header).
  app.post('/public/einvoice/webhook/:provider', express.raw({ type: '*/*', limit: '1mb' }), async (req, res) => {
    const adapter = ADAPTERS[req.params.provider];
    if (!adapter || !adapter.webhook) return res.status(404).json({ error: 'Not found' });
    const db = service();
    // Without a shared secret a callback can't be trusted, so it is refused rather than accepted
    if (!adapter.webhook.secretConfigured() || !db) return res.status(503).json({ error: 'Callbacks are not set up for this provider' });
    const raw = Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0);
    if (!adapter.webhook.verify(raw, req.headers)) return res.status(401).json({ error: 'The signature does not match' });
    let body;
    try { body = JSON.parse(raw.toString('utf8')); } catch { return res.status(400).json({ error: 'That request could not be read' }); }
    const { provider_ref: ref, status } = adapter.webhook.parse(body) || {};
    if (!ref || !['submitted', 'accepted', 'rejected', 'cancelled'].includes(status)) return res.json({ ignored: true });
    const { data, error } = await db.rpc('gateway_webhook_status', {
      p_provider: adapter.id, p_provider_ref: String(ref), p_status: status, p_response: body
    });
    if (error) { console.error('E-invoice webhook error:', error.message); return res.status(500).json({ error: 'Not saved' }); }
    res.json(data);
  });

  // ---- Signed-in routes ----
  app.use('/einvoice', express.json({ limit: '2mb' }), (req, res, next) => {
    req.tenantId = req.headers['x-tenant-id'];
    if (!UUID.test(req.tenantId || '') || !req.headers.authorization) return res.status(400).json({ error: 'Missing tenant' });
    req.db = supabaseFor(req.headers.authorization);
    next();
  });
  const rpc = async (req, name, args = {}) => {
    const { data, error } = await req.db.schema('einvoice').rpc(name, { p_tenant: req.tenantId, ...args });
    if (error) throw error;
    return data;
  };
  const id = (value, what = 'record') => {
    if (!UUID.test(String(value || ''))) throw userError(`Choose a ${what}`, 404);
    return value;
  };

  // Which providers this server has keys for. Never returns the keys themselves.
  app.get('/einvoice/providers', (req, res) => {
    res.json(Object.values(ADAPTERS).map((a) => ({
      id: a.id, name: a.name, auth: a.auth, countries: a.countries, configured: a.configured(),
      env: a.env, missing: a.env.filter((k) => !process.env[k]), optional_env: a.optionalEnv || [],
      webhook: a.webhook ? { url_path: `/api/einvoice/webhook/${a.id}`, secret_configured: a.webhook.secretConfigured() } : null
    })));
  });

  // Builds, checks and sends one queued submission, then records the answer
  const send = async (req, queued) => {
    const adapter = ADAPTERS[queued.provider];
    const doc = queued.invoice;
    const xml = toUbl(doc);
    if (!adapter.configured()) {
      const msg = `${adapter.name} is not configured — sign a contract and add ${adapter.env.join(', ')}`;
      await rpc(req, 'gateway_update_status', { p_submission: queued.id, p_status: 'queued', p_error: msg, p_xml: xml });
      return { id: queued.id, provider: adapter.id, status: 'queued', error: msg };
    }
    const check = adapter.validate(doc?.buyer?.country, doc);
    if (!check.ok) {
      const saved = await rpc(req, 'gateway_update_status', {
        p_submission: queued.id, p_status: 'rejected', p_error: `Not sent: ${check.errors.join('; ')}`,
        p_response: { validation: check }, p_xml: xml, p_attempt: true
      });
      return { ...saved, provider: adapter.id, validation: check };
    }
    try {
      const out = await adapter.submit(doc, { xml });
      const saved = await rpc(req, 'gateway_update_status', {
        p_submission: queued.id, p_status: out.status || 'submitted', p_provider_ref: out.provider_ref ? String(out.provider_ref) : null,
        p_response: { ...(out.response || {}), warnings: check.warnings }, p_xml: xml, p_attempt: true,
        p_error: out.status === 'rejected' ? `Rejected by ${adapter.name}` : null
      });
      return { ...saved, provider: adapter.id, validation: check };
    } catch (error) {
      // Network or provider trouble: keep it queued so it can be retried
      await rpc(req, 'gateway_update_status', {
        p_submission: queued.id, p_status: 'queued', p_error: error.message, p_xml: xml, p_attempt: true,
        p_response: error.detail ? { error: error.detail } : null
      });
      throw error;
    }
  };

  app.post('/einvoice/submissions', async (req, res) => {
    try {
      const provider = req.body?.provider ? String(req.body.provider) : null;
      if (provider && !ADAPTERS[provider]) throw userError('Unknown provider');
      const queued = await rpc(req, 'gateway_queue', { p_invoice: id(req.body?.invoice_id, 'an invoice'), p_provider: provider });
      res.status(201).json(await send(req, queued));
    } catch (error) { reply(sendError, res, error); }
  });

  // Test send through the sandbox; works while the gateway is off
  app.post('/einvoice/test', async (req, res) => {
    try {
      const queued = await rpc(req, 'gateway_queue', { p_invoice: id(req.body?.invoice_id, 'an invoice'), p_provider: 'sandbox' });
      res.status(201).json(await send(req, queued));
    } catch (error) { reply(sendError, res, error); }
  });

  app.post('/einvoice/validate', async (req, res) => {
    try {
      const doc = await rpc(req, 'gateway_canonical', { p_invoice: id(req.body?.invoice_id, 'an invoice') });
      const adapter = ADAPTERS[req.body?.provider] || ADAPTERS.sandbox;
      res.json({ provider: adapter.id, validation: adapter.validate(doc?.buyer?.country, doc), xml: toUbl(doc) });
    } catch (error) { reply(sendError, res, error); }
  });

  app.post('/einvoice/submissions/:sid/retry', async (req, res) => {
    try {
      const queued = await rpc(req, 'gateway_retry', { p_submission: id(req.params.sid) });
      res.json(await send(req, queued));
    } catch (error) { reply(sendError, res, error); }
  });

  app.post('/einvoice/submissions/:sid/refresh', async (req, res) => {
    try {
      const sub = await rpc(req, 'gateway_get', { p_submission: id(req.params.sid) });
      if (!sub) throw userError('Not found', 404);
      if (!sub.provider_ref) throw userError('This submission hasn’t reached the provider yet');
      const adapter = ADAPTERS[sub.provider];
      const out = await adapter.status(sub.provider_ref, { doc: sub.payload });
      res.json(await rpc(req, 'gateway_update_status', {
        p_submission: sub.id, p_status: out.status, p_response: out.response || null,
        p_error: out.status === 'rejected' ? `Rejected by ${adapter.name}` : null
      }));
    } catch (error) { reply(sendError, res, error); }
  });

  app.post('/einvoice/submissions/:sid/cancel', async (req, res) => {
    try {
      const sub = await rpc(req, 'gateway_get', { p_submission: id(req.params.sid) });
      if (!sub) throw userError('Not found', 404);
      if (sub.provider_ref && sub.status !== 'queued') {
        const out = await ADAPTERS[sub.provider].cancel(sub.provider_ref, { doc: sub.payload });
        return res.json(await rpc(req, 'gateway_update_status', { p_submission: sub.id, p_status: 'cancelled', p_response: out.response || null }));
      }
      res.json(await rpc(req, 'gateway_update_status', { p_submission: sub.id, p_status: 'cancelled' }));
    } catch (error) { reply(sendError, res, error); }
  });

  app.get('/einvoice/submissions/:sid/xml', async (req, res) => {
    try {
      const sub = await rpc(req, 'gateway_get', { p_submission: id(req.params.sid) });
      if (!sub) throw userError('Not found', 404);
      res.type('application/xml').send(sub.xml || toUbl(sub.payload));
    } catch (error) { reply(sendError, res, error); }
  });

  // Pulls received supplier invoices and files them in the bill inbox
  app.post('/einvoice/inbound/fetch', async (req, res) => {
    try {
      const overview = await rpc(req, 'gateway_overview');
      // Only the provider this company saved in its settings, or the sandbox: the caller can't pick another one
      const saved = overview?.settings?.provider || 'sandbox';
      const provider = req.body?.provider === 'sandbox' ? 'sandbox' : String(saved);
      const adapter = ADAPTERS[provider];
      if (!adapter) throw userError('Unknown provider');
      if (provider !== 'sandbox' && !overview?.settings?.enabled) throw userError('Turn the gateway on first');
      if (!adapter.configured()) throw userError(`${adapter.name} is not configured — sign a contract and add ${adapter.env.join(', ')}`, 503);
      const started = new Date().toISOString();
      const docs = await adapter.fetchInbound(overview?.settings?.inbound_since || null);
      // At most this many NEW documents are filed per fetch. Documents already filed (recognised by their reference)
      // and documents refused for another company do not count, so each fetch moves past them instead of re-reading
      // the same first batch for ever.
      const MAX_NEW = 200;
      let added = 0;
      let notOurs = 0;
      let unreadable = 0;
      let claimedTwice = 0;
      let stoppedEarly = false;
      const unreadableRefs = [];
      const claimedTwiceRefs = [];
      for (const d of docs) {
        if (added >= MAX_NEW) { stoppedEarly = true; break; }
        if (!d?.provider_ref) continue;
        const { xml, ...doc } = d;
        try {
          const r = await rpc(req, 'gateway_inbound_add', { p_provider: provider, p_doc: doc, p_xml: xml || null, p_to_capture: true });
          if (r?.new) added += 1;
        } catch (error) {
          // The database refuses a document that doesn't name this company as the receiver (migration 3130):
          // leave it out and carry on with the rest. Anything else is a real failure.
          const message = String(error?.message || '');
          if (/^This document is addressed to another company/.test(message)) notOurs += 1;
          else if (/^This document does not say which company/.test(message)) {
            unreadable += 1;
            unreadableRefs.push(String(d.provider_ref));
          } else if (/^This document could belong to more than one company/.test(message)) {
            claimedTwice += 1;
            claimedTwiceRefs.push(String(d.provider_ref));
          } else throw error;
        }
      }
      // References only, never contents, so Get-ly support can follow up.
      if (unreadable) console.error('E-invoice inbound left out (names no receiver):', provider, unreadableRefs.slice(0, 50).join(','));
      if (claimedTwice) console.error('E-invoice inbound left out (two companies claim the receiver id):', provider, claimedTwiceRefs.slice(0, 50).join(','));
      if (docs.truncated) console.error('E-invoice inbound list cut short by the provider adapter:', provider, docs.length);
      // Move the "fetched up to" mark unless the new-document limit stopped the loop early: then the next fetch carries
      // on from the same window, skipping what is already filed. Nothing else holds the mark, because nothing else
      // clears by fetching again (the adapters do not page yet, and a document two companies claim stays claimed
      // until support fixes a tax number). Those cases are logged above and reported to the company below, and
      // support can fetch the window again by moving the mark back.
      const complete = !stoppedEarly;
      if (overview?.settings && complete) await rpc(req, 'gateway_inbound_mark', { p_since: started });
      res.json({ provider, received: docs.length, added, skipped: notOurs + unreadable + claimedTwice, unreadable, claimed_twice: claimedTwice, partial: Boolean(docs.truncated), complete });
    } catch (error) { reply(sendError, res, error); }
  });
};

module.exports.ADAPTERS = ADAPTERS;
