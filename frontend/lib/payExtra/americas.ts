import { createHash, createHmac, randomBytes } from 'crypto';
import { RouteError, back, basic, decimal, json, minor, providerError, providerFetch } from '@/lib/payAdapters';
import type { Checked, Ctx, StartInput } from '@/lib/payAdapters';
import type { ExtraAdapter } from '@/lib/payExtra/types';

// Latin America, Australia and New Zealand gateways. Every company connects its OWN gateway account;
// keys come from Vault (ctx.secret) and Shop settings (ctx.config) and never reach the browser.
// start() opens the gateway's hosted page, check() asks the gateway itself whether it was paid.

// ---- small helpers ---------------------------------------------------------------------------------
const pending = (): Checked => ({ status: 'pending', detail: null });
const cfg = (ctx: Ctx, key: string, label: string, name: string) => {
  const v = String(ctx.config?.[key] ?? '').trim();
  if (!v) throw new RouteError(`Add your ${name} ${label} in Shop settings`);
  return v;
};
const secretOf = (ctx: Ctx, name: string) => {
  const s = String(ctx.secret || '').trim();
  if (!s) throw new RouteError(`Add your ${name} key in Shop settings`);
  return s;
};
// Two secrets are saved as one JSON string, e.g. {"api_key":"...","access_token":"..."}
const twoSecrets = (ctx: Ctx, name: string, keys: [string, string]) => {
  let v: any = null;
  try { v = JSON.parse(String(ctx.secret || '')); } catch { /* handled below */ }
  if (!v || typeof v !== 'object' || keys.some((k) => typeof v[k] !== 'string' || !v[k].trim())) {
    throw new RouteError(`Re-enter the ${name} keys in Shop settings as {"${keys[0]}":"...","${keys[1]}":"..."}`);
  }
  return { a: String(v[keys[0]]).trim(), b: String(v[keys[1]]).trim() };
};
const splitName = (full: string) => {
  const [first, ...rest] = String(full || 'Customer').trim().split(/\s+/);
  return { first: first || 'Customer', last: rest.join(' ') || first || 'Customer' };
};
const form = (params: Record<string, string>) => new URLSearchParams(params).toString();
// Some gateways send the customer back with a POST; our helper turns that into a normal page visit
const postBack = (input: StartInput) => (input.return_url ? `${input.origin}/api/paylink/back?to=${encodeURIComponent(input.return_url)}` : back(input));
const ymd = (d: Date, timeZone = 'UTC') => new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(d);
const needCurrency = (name: string, currency: string, allowed: string[]) => {
  if (!allowed.includes(currency)) throw new RouteError(`${name} takes payments in ${allowed.join(' or ')}. Set the shop currency to ${allowed[0]}.`);
};

// ---- EBANX payment page (Latin America) ------------------------------------------------------------
// POST /ws/request { integration_key, name, email, country, payment_type_code: "_all", merchant_payment_code, currency_code, amount }
// -> { payment.hash, redirect_url }. Status: POST /ws/query { integration_key, hash } -> payment.status PE | OP | CO | CA.
const ebanxBase = (mode: string) => (mode === 'live' ? 'https://api.ebanxpay.com' : 'https://sandbox.ebanxpay.com');
const EBANX_COUNTRY: Record<string, string> = { BRL: 'br', MXN: 'mx', COP: 'co', CLP: 'cl', PEN: 'pe', ARS: 'ar', USD: 'ec', BOB: 'bo', UYU: 'uy', PYG: 'py', GTQ: 'gt', CRC: 'cr', DOP: 'do', PAB: 'pa' };
const ebanx: ExtraAdapter = {
  async start(ctx, input) {
    const key = secretOf(ctx, 'EBANX');
    const country = String(ctx.config?.country || EBANX_COUNTRY[input.currency] || '').toLowerCase();
    if (!/^[a-z]{2}$/.test(country)) throw new RouteError('Choose the EBANX country in Shop settings');
    if (!input.customer_email) throw new RouteError('EBANX needs the customer’s email. Add it to the customer first.');
    const r = await providerFetch(`${ebanxBase(ctx.mode)}/ws/request`, {
      method: 'POST', headers: json({}),
      body: JSON.stringify({
        integration_key: key, name: (input.customer_name || 'Customer').slice(0, 100), email: input.customer_email,
        ...(input.phone ? { phone_number: String(input.phone).replace(/[^\d+]/g, '') } : {}),
        country, payment_type_code: String(ctx.config?.payment_type_code || '_all'),
        merchant_payment_code: input.reference.slice(0, 40), order_number: input.reference.slice(0, 40),
        currency_code: input.currency, amount: Number(decimal(input.amount, input.currency)),
        redirect_url: back(input)
      })
    });
    const hash = r.json?.payment?.hash;
    if (!r.ok || r.json?.status !== 'SUCCESS' || !hash || !r.json?.redirect_url) {
      throw providerError('EBANX', { status: r.status, json: { message: r.json?.status_message, ...r.json } });
    }
    return { status: 'pending', provider_ref: String(hash), pay_url: String(r.json.redirect_url), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${ebanxBase(ctx.mode)}/ws/query`, {
      method: 'POST', headers: json({}), body: JSON.stringify({ integration_key: secretOf(ctx, 'EBANX'), hash: ref })
    });
    if (r.json?.status === 'ERROR' && r.json?.status_code === 'BP-Q-2') return pending();
    if (!r.ok || r.json?.status !== 'SUCCESS') throw providerError('EBANX', { status: r.status, json: { message: r.json?.status_message, ...r.json } });
    const s = String(r.json?.payment?.status || '').toUpperCase();
    if (s === 'CO') return { status: 'approved', detail: null };
    if (s === 'CA') return { status: 'cancelled', detail: r.json?.payment?.transaction_status?.description || null };
    return pending();   // OP (opened, not paid yet) and PE (waiting, e.g. boleto / OXXO)
  }
};

// ---- Conekta (Mexico): order with a HostedPayment checkout ------------------------------------------
// POST https://api.conekta.io/orders, Bearer private key; test or live is decided by the key itself.
const CONEKTA_HEADERS = (key: string) => json({ Authorization: `Bearer ${key}`, Accept: 'application/vnd.conekta-v2.2.0+json', 'Accept-Language': 'en' });
const conekta: ExtraAdapter = {
  async start(ctx, input) {
    needCurrency('Conekta', input.currency, ['MXN', 'USD']);
    if (!input.customer_email || !input.phone) throw new RouteError('Conekta needs the customer’s email and phone number. Add them to the customer first.');
    const methods = String(ctx.config?.methods || 'card,cash,bank_transfer').split(',').map((m) => m.trim()).filter(Boolean);
    const r = await providerFetch('https://api.conekta.io/orders', {
      method: 'POST', headers: CONEKTA_HEADERS(secretOf(ctx, 'Conekta')),
      body: JSON.stringify({
        currency: input.currency,
        customer_info: { name: (input.customer_name || 'Customer').slice(0, 100), email: input.customer_email, phone: String(input.phone).replace(/[^\d+]/g, '') },
        line_items: [{ name: input.description.slice(0, 250) || 'Payment', unit_price: minor(input.amount, input.currency), quantity: 1 }],
        metadata: { reference: input.reference.slice(0, 100) },
        checkout: {
          type: 'HostedPayment', name: input.description.slice(0, 100) || input.reference, allowed_payment_methods: methods,
          success_url: back(input), failure_url: back(input),
          expires_at: Math.floor(Date.now() / 1000) + 3 * 24 * 3600
        }
      })
    });
    const url = r.json?.checkout?.url;
    if (!r.ok || !r.json?.id || !url) throw providerError('Conekta', { status: r.status, json: { message: r.json?.details?.[0]?.message, ...r.json } });
    return { status: 'pending', provider_ref: String(r.json.id), pay_url: String(url), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`https://api.conekta.io/orders/${encodeURIComponent(ref)}`, { headers: CONEKTA_HEADERS(secretOf(ctx, 'Conekta')) });
    if (!r.ok) throw providerError('Conekta', { status: r.status, json: { message: r.json?.details?.[0]?.message, ...r.json } });
    const s = String(r.json?.payment_status || '').toLowerCase();
    if (s === 'paid') return { status: 'approved', detail: null };
    if (s === 'declined') return { status: 'declined', detail: null };
    if (['expired', 'canceled', 'cancelled', 'voided', 'refunded', 'charged_back'].includes(s)) return { status: 'cancelled', detail: s.replace('_', ' ') };
    return pending();   // pending_payment, pre_authorized (cash / transfer still waiting)
  }
};

// ---- Wompi (Colombia): single-use payment link -----------------------------------------------------
// POST /v1/payment_links (Bearer private key) -> data.id, paid at https://checkout.wompi.co/l/<id>.
// A link's payments are transactions carrying payment_link_id; we list the private transactions around the link's date.
const wompiBase = (mode: string) => (mode === 'live' ? 'https://production.wompi.co/v1' : 'https://sandbox.wompi.co/v1');
const wompi: ExtraAdapter = {
  async start(ctx, input) {
    needCurrency('Wompi', input.currency, ['COP']);
    const r = await providerFetch(`${wompiBase(ctx.mode)}/payment_links`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${secretOf(ctx, 'Wompi')}` }),
      body: JSON.stringify({
        name: (input.description || input.reference).slice(0, 100), description: `${input.description || 'Payment'} (${input.reference})`.slice(0, 250),
        single_use: true, collect_shipping: false, currency: 'COP', amount_in_cents: minor(input.amount, 'COP'),
        redirect_url: back(input), expires_at: new Date(Date.now() + 3 * 24 * 3600 * 1000).toISOString()
      })
    });
    const id = r.json?.data?.id;
    if (!r.ok || !id) throw providerError('Wompi', { status: r.status, json: { message: r.json?.error?.reason || r.json?.error?.messages && JSON.stringify(r.json.error.messages), ...r.json } });
    // Keep the creation date with the id so check() can narrow the transaction search
    return { status: 'pending', provider_ref: `${id}|${ymd(new Date())}`, pay_url: `https://checkout.wompi.co/l/${encodeURIComponent(id)}`, detail: null };
  },
  async check(ctx, ref) {
    const [id, day] = ref.split('|');
    const created = /^\d{4}-\d{2}-\d{2}$/.test(day || '') ? new Date(`${day}T00:00:00Z`) : new Date();
    const qs = form({
      from_date: ymd(new Date(created.getTime() - 24 * 3600 * 1000)), until_date: ymd(new Date(Date.now() + 24 * 3600 * 1000)),
      page: '1', page_size: '200', order_by: 'created_at', order: 'DESC'
    });
    const r = await providerFetch(`${wompiBase(ctx.mode)}/transactions?${qs}`, { headers: { Authorization: `Bearer ${secretOf(ctx, 'Wompi')}`, Accept: 'application/json' } });
    if (!r.ok) throw providerError('Wompi', { status: r.status, json: { message: r.json?.error?.reason, ...r.json } });
    const mine: any[] = (Array.isArray(r.json?.data) ? r.json.data : []).filter((t: any) => t?.payment_link_id === id);
    if (mine.some((t) => t.status === 'APPROVED')) return { status: 'approved', detail: null };
    const last = mine[0];
    if (last?.status === 'DECLINED' || last?.status === 'ERROR') return { status: 'pending', detail: `The last attempt was ${last.status === 'DECLINED' ? 'declined' : 'not completed'}; the customer can try again` };
    return pending();
  }
};

// ---- PagBank / PagSeguro (Brazil): hosted checkout -------------------------------------------------
// POST /checkouts (Bearer token) -> id CHEC_..., links[rel=PAY].href. GET /checkouts/{id} lists the orders it produced;
// GET /orders/{id} -> charges[].status PAID | AUTHORIZED | IN_ANALYSIS | WAITING | DECLINED | CANCELED.
const pagbankBase = (mode: string) => (mode === 'live' ? 'https://api.pagseguro.com' : 'https://sandbox.api.pagseguro.com');
const pagseguro: ExtraAdapter = {
  async start(ctx, input) {
    needCurrency('PagBank', input.currency, ['BRL']);
    const r = await providerFetch(`${pagbankBase(ctx.mode)}/checkouts`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${secretOf(ctx, 'PagBank')}`, 'x-idempotency-key': input.reference.slice(0, 64) }),
      body: JSON.stringify({
        reference_id: input.reference.slice(0, 64),
        customer_modifiable: true,   // the shopper fills in name, CPF and phone on PagBank's page
        items: [{ reference_id: input.reference.slice(0, 64), name: (input.description || 'Payment').slice(0, 100), quantity: 1, unit_amount: minor(input.amount, 'BRL') }],
        expiration_date: new Date(Date.now() + 2 * 24 * 3600 * 1000).toISOString(),
        redirect_url: back(input), return_url: back(input)
      })
    });
    const url = (r.json?.links || []).find((l: any) => String(l?.rel).toUpperCase() === 'PAY')?.href;
    if (!r.ok || !r.json?.id || !url) {
      throw providerError('PagBank', { status: r.status, json: { message: r.json?.error_messages?.[0]?.description || r.json?.error_messages?.[0]?.error, ...r.json } });
    }
    return { status: 'pending', provider_ref: String(r.json.id), pay_url: String(url), detail: null };
  },
  async check(ctx, ref) {
    const base = pagbankBase(ctx.mode);
    const headers = { Authorization: `Bearer ${secretOf(ctx, 'PagBank')}`, Accept: 'application/json' };
    const r = await providerFetch(`${base}/checkouts/${encodeURIComponent(ref)}`, { headers });
    if (!r.ok) throw providerError('PagBank', { status: r.status, json: { message: r.json?.error_messages?.[0]?.description, ...r.json } });
    // Order ids appear either as orders[].id or as links to /orders/ORDE_...
    const ids = new Set<string>();
    for (const o of Array.isArray(r.json?.orders) ? r.json.orders : []) if (/^ORDE_[\w-]+$/.test(String(o?.id || ''))) ids.add(String(o.id));
    const scan = (links: any[]) => { for (const l of links || []) { const m = /\/orders\/(ORDE_[\w-]+)/.exec(String(l?.href || '')); if (m) ids.add(m[1]); } };
    scan(r.json?.links);
    for (const o of Array.isArray(r.json?.orders) ? r.json.orders : []) scan(o?.links);
    let declined = false;
    for (const id of Array.from(ids).slice(0, 5)) {
      const o = await providerFetch(`${base}/orders/${encodeURIComponent(id)}`, { headers });
      if (!o.ok) continue;
      const charges: any[] = Array.isArray(o.json?.charges) ? o.json.charges : [];
      if (charges.some((c) => String(c?.status).toUpperCase() === 'PAID')) return { status: 'approved', detail: null };
      if (charges.some((c) => String(c?.status).toUpperCase() === 'DECLINED')) declined = true;
    }
    if (String(r.json?.status || '').toUpperCase() === 'EXPIRED') return { status: 'cancelled', detail: 'The checkout expired' };
    return declined ? { status: 'pending', detail: 'The last attempt was declined; the customer can try again' } : pending();
  }
};

// ---- Asaas (Brazil): a payment (cobrança) with billingType UNDEFINED, paid on its invoiceUrl ---------------
// Asaas needs a customer id (cus_...) and a customer needs a CPF/CNPJ, which a till sale doesn't have, so the
// company picks one Asaas customer for these sales in Shop settings.
const asaasBase = (mode: string) => (mode === 'live' ? 'https://api.asaas.com/v3' : 'https://api-sandbox.asaas.com/v3');
const asaasHeaders = (ctx: Ctx) => json({ access_token: secretOf(ctx, 'Asaas'), 'User-Agent': 'Get-ly' });
const asaasError = (r: { status: number; json: any }) => providerError('Asaas', { status: r.status, json: { message: r.json?.errors?.[0]?.description, ...r.json } });
const asaas: ExtraAdapter = {
  async start(ctx, input) {
    needCurrency('Asaas', input.currency, ['BRL']);
    const customer = cfg(ctx, 'customer_id', 'customer id (cus_...)', 'Asaas');
    const due = ymd(new Date(Date.now() + Math.max(0, Number(ctx.config?.due_days ?? 1) || 0) * 24 * 3600 * 1000), 'America/Sao_Paulo');
    const r = await providerFetch(`${asaasBase(ctx.mode)}/payments`, {
      method: 'POST', headers: asaasHeaders(ctx),
      body: JSON.stringify({
        customer, billingType: 'UNDEFINED', value: Number(input.amount.toFixed(2)), dueDate: due,
        description: `${input.description || 'Payment'}${input.customer_name ? ` - ${input.customer_name}` : ''}`.slice(0, 500),
        externalReference: input.reference.slice(0, 100),
        ...(/^https:\/\//.test(back(input)) ? { callback: { successUrl: back(input).slice(0, 255), autoRedirect: true } } : {})
      })
    });
    if (!r.ok || !r.json?.id || !r.json?.invoiceUrl) throw asaasError(r);
    return { status: 'pending', provider_ref: String(r.json.id), pay_url: String(r.json.invoiceUrl), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${asaasBase(ctx.mode)}/payments/${encodeURIComponent(ref)}`, { headers: asaasHeaders(ctx) });
    if (!r.ok) throw asaasError(r);
    if (r.json?.deleted) return { status: 'cancelled', detail: 'The charge was deleted in Asaas' };
    const s = String(r.json?.status || '').toUpperCase();
    if (['RECEIVED', 'CONFIRMED', 'RECEIVED_IN_CASH'].includes(s)) return { status: 'approved', detail: null };
    if (s.startsWith('REFUND') || s.startsWith('CHARGEBACK') || s === 'AWAITING_CHARGEBACK_REVERSAL') return { status: 'cancelled', detail: s.toLowerCase().replace(/_/g, ' ') };
    if (s === 'OVERDUE') return { status: 'pending', detail: 'The due date has passed' };
    return pending();   // PENDING, AWAITING_RISK_ANALYSIS
  }
};

// ---- Pagar.me (Brazil): order paid through a Pagar.me checkout ---------------------------------------
// POST https://api.pagar.me/core/v5/orders, Basic sk_...: ; payments[0].payment_method "checkout" -> checkouts[0].payment_url.
// Test or live is decided by the key (sk_test_...).
const PAGARME = 'https://api.pagar.me/core/v5';
const pagarmeError = (r: { status: number; json: any }) => {
  const errs = r.json?.errors ? Object.values(r.json.errors).flat().join(' ') : '';
  return providerError('Pagar.me', { status: r.status, json: { message: [r.json?.message, errs].filter(Boolean).join(' '), ...r.json } });
};
const pagarme: ExtraAdapter = {
  async start(ctx, input) {
    needCurrency('Pagar.me', input.currency, ['BRL']);
    if (!input.customer_email) throw new RouteError('Pagar.me needs the customer’s email. Add it to the customer first.');
    const cents = minor(input.amount, 'BRL');
    const methods = String(ctx.config?.methods || 'credit_card,pix').split(',').map((m) => m.trim()).filter((m) => ['credit_card', 'pix', 'debit_card'].includes(m));
    const r = await providerFetch(`${PAGARME}/orders`, {
      method: 'POST', headers: json({ Authorization: basic(secretOf(ctx, 'Pagar.me'), ''), 'Idempotency-Key': input.reference.slice(0, 64) }),
      body: JSON.stringify({
        code: input.reference.slice(0, 52), closed: true,
        items: [{ amount: cents, description: (input.description || 'Payment').slice(0, 256), quantity: 1, code: input.reference.slice(0, 52) }],
        customer: { name: (input.customer_name || 'Customer').slice(0, 64), email: input.customer_email, type: 'individual' },
        payments: [{
          payment_method: 'checkout', amount: cents,
          checkout: {
            expires_in: 2 * 24 * 60,   // minutes
            accepted_payment_methods: methods.length ? methods : ['credit_card', 'pix'],
            success_url: back(input), customer_editable: true, billing_address_editable: true, skip_checkout_success_page: false,
            ...(methods.includes('pix') ? { pix: { expires_in: 24 * 3600 } } : {}),
            ...(methods.includes('credit_card') ? { credit_card: { installments: [{ number: 1, total: cents }] } } : {})
          }
        }]
      })
    });
    const url = r.json?.checkouts?.[0]?.payment_url;
    if (!r.ok || !r.json?.id || !url) throw pagarmeError(r);
    return { status: 'pending', provider_ref: String(r.json.id), pay_url: String(url), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${PAGARME}/orders/${encodeURIComponent(ref)}`, { headers: { Authorization: basic(secretOf(ctx, 'Pagar.me'), ''), Accept: 'application/json' } });
    if (!r.ok) throw pagarmeError(r);
    const s = String(r.json?.status || '').toLowerCase();
    if (s === 'paid') return { status: 'approved', detail: null };
    if (s === 'canceled' || s === 'cancelled') return { status: 'cancelled', detail: null };
    if (s === 'failed') {
      const charge = (r.json?.charges || [])[0];
      return { status: 'declined', detail: charge?.last_transaction?.acquirer_message || null };
    }
    return pending();
  }
};

// ---- Transbank Webpay Plus (Chile) -------------------------------------------------------------------
// POST /rswebpaytransaction/api/webpay/v1.2/transactions { buy_order, session_id, amount, return_url } -> { token, url }.
// After the customer pays, the merchant must COMMIT (PUT .../transactions/{token}); GET .../transactions/{token} gives status.
// Test mode uses Transbank's published integration commerce code and key unless the company entered its own.
const TBK_INTEGRATION = { code: '597055555532', key: '579B532A7440BB0C9079DED94D31EA1615BACEB56610332264630D42D0A36B1C' };
function tbk(ctx: Ctx) {
  const live = ctx.mode === 'live';
  const code = String(ctx.config?.commerce_code || '').trim();
  const key = String(ctx.secret || '').trim();
  if (live && (!code || !key)) throw new RouteError('Add your Transbank commerce code and secret key (Llave secreta) in Shop settings');
  const creds = !live && (!code || !key) ? TBK_INTEGRATION : { code, key };
  return {
    base: `${live ? 'https://webpay3g.transbank.cl' : 'https://webpay3gint.transbank.cl'}/rswebpaytransaction/api/webpay/v1.2/transactions`,
    headers: json({ 'Tbk-Api-Key-Id': creds.code, 'Tbk-Api-Key-Secret': creds.key })
  };
}
const tbkError = (r: { status: number; json: any }) => providerError('Transbank', { status: r.status, json: { message: r.json?.error_message, ...r.json } });
const tbkResult = (j: any): Checked | null => {
  const s = String(j?.status || '').toUpperCase();
  if ((s === 'AUTHORIZED' || s === 'CAPTURED') && Number(j?.response_code) === 0) return { status: 'approved', detail: null };
  if (s === 'FAILED' || ((s === 'AUTHORIZED' || s === 'CAPTURED') && j?.response_code != null && Number(j.response_code) !== 0)) return { status: 'declined', detail: 'Webpay declined the card' };
  if (s === 'REVERSED' || s === 'NULLIFIED') return { status: 'cancelled', detail: s === 'REVERSED' ? 'Reversed' : 'Refunded' };
  return null;
};
const transbank: ExtraAdapter = {
  async start(ctx, input) {
    needCurrency('Webpay Plus', input.currency, ['CLP']);
    const { base, headers } = tbk(ctx);
    const r = await providerFetch(base, {
      method: 'POST', headers,
      body: JSON.stringify({
        buy_order: input.reference.replace(/[^A-Za-z0-9_-]/g, '').slice(-26) || String(Date.now()),
        session_id: input.reference.slice(0, 61),
        amount: Math.round(input.amount),
        // Webpay comes back with GET (token_ws) or, on abort in integration, POST (TBK_TOKEN); the helper accepts both
        return_url: postBack(input)
      })
    });
    if (!r.ok || !r.json?.token || !r.json?.url) throw tbkError(r);
    // Transbank documents an auto-submitted POST form carrying token_ws, so the link goes through our small
    // auto-post page (/api/paylink/post, Transbank hosts only); it also works as a QR code at the till.
    const pay = `${input.origin}/api/paylink/post?u=${encodeURIComponent(String(r.json.url))}&token_ws=${encodeURIComponent(String(r.json.token))}`;
    return { status: 'pending', provider_ref: String(r.json.token), pay_url: pay, detail: null };
  },
  async check(ctx, ref) {
    const { base, headers } = tbk(ctx);
    const url = `${base}/${encodeURIComponent(ref)}`;
    // Already committed (or finished another way)?
    const s = await providerFetch(url, { headers });
    if (s.ok) {
      const done = tbkResult(s.json);
      if (done) return done;
    } else if (s.status === 401 || s.status === 403) throw tbkError(s);
    // Not final yet: try to commit. Before the customer has paid Webpay answers 422 and nothing changes.
    const c = await providerFetch(url, { method: 'PUT', headers, body: '{}' });
    if (c.ok) return tbkResult(c.json) || { status: 'declined', detail: 'Webpay declined the card' };
    if (c.status === 401 || c.status === 403) throw tbkError(c);
    return pending();
  }
};

// ---- Flow (Chile): payment/create with HMAC-SHA256 signed parameters -----------------------------------
// s = hex(HMAC-SHA256(secretKey, concat(name + value for every param sorted by name))). Redirect to url + "?token=" + token.
// payment/getStatus?token=... -> status 1 pending, 2 paid, 3 rejected, 4 cancelled.
const flowBase = (mode: string) => (mode === 'live' ? 'https://www.flow.cl/api' : 'https://sandbox.flow.cl/api');
const flowSign = (secret: string, params: Record<string, string>) =>
  createHmac('sha256', secret).update(Object.keys(params).sort().map((k) => `${k}${params[k]}`).join('')).digest('hex');
const flowError = (r: { status: number; json: any }) => providerError('Flow', { status: r.status, json: { message: r.json?.message, ...r.json } });
const flow: ExtraAdapter = {
  async start(ctx, input) {
    needCurrency('Flow', input.currency, ['CLP']);
    if (!input.customer_email) throw new RouteError('Flow needs the customer’s email. Add it to the customer first.');
    const params: Record<string, string> = {
      apiKey: cfg(ctx, 'api_key', 'API key', 'Flow'),
      commerceOrder: input.reference.slice(0, 45), subject: (input.description || 'Payment').slice(0, 255),
      currency: 'CLP', amount: String(Math.round(input.amount)), email: input.customer_email,
      // Flow posts the result to urlConfirmation and sends the customer back to urlReturn with a POST
      urlConfirmation: `${input.origin}/api/paylink/back`, urlReturn: postBack(input),
      timeout: String(2 * 24 * 3600)
    };
    params.s = flowSign(secretOf(ctx, 'Flow'), params);
    const r = await providerFetch(`${flowBase(ctx.mode)}/payment/create`, {
      method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' }, body: form(params)
    });
    if (!r.ok || !r.json?.token || !r.json?.url) throw flowError(r);
    return { status: 'pending', provider_ref: String(r.json.token), pay_url: `${r.json.url}?token=${encodeURIComponent(r.json.token)}`, detail: null };
  },
  async check(ctx, ref) {
    const params: Record<string, string> = { apiKey: cfg(ctx, 'api_key', 'API key', 'Flow'), token: ref };
    params.s = flowSign(secretOf(ctx, 'Flow'), params);
    const r = await providerFetch(`${flowBase(ctx.mode)}/payment/getStatus?${form(params)}`, { headers: { Accept: 'application/json' } });
    if (!r.ok) throw flowError(r);
    const s = Number(r.json?.status);
    if (s === 2) return { status: 'approved', detail: null };
    if (s === 3) return { status: 'declined', detail: null };
    if (s === 4) return { status: 'cancelled', detail: null };
    return pending();
  }
};

// ---- Khipu (Chile and others): instant bank-transfer payment, API v3 ----------------------------------------
// POST https://payment-api.khipu.com/v3/payments (x-api-key) -> payment_id, payment_url. GET /v3/payments/{id} -> status
// pending | verifying | done, status_detail. There is no separate sandbox host: test with a Khipu developer (DemoBank) account's key.
const KHIPU = 'https://payment-api.khipu.com/v3';
const KHIPU_CURRENCIES = ['CLP', 'CLF', 'ARS', 'PEN', 'MXN', 'USD', 'EUR', 'BOB', 'COP'];
const khipuError = (r: { status: number; json: any }) => providerError('Khipu', { status: r.status, json: { message: r.json?.message || r.json?.errors?.[0]?.message, ...r.json } });
const khipu: ExtraAdapter = {
  async start(ctx, input) {
    needCurrency('Khipu', input.currency, KHIPU_CURRENCIES);
    const r = await providerFetch(`${KHIPU}/payments`, {
      method: 'POST', headers: json({ 'x-api-key': secretOf(ctx, 'Khipu') }),
      body: JSON.stringify({
        amount: Number(decimal(input.amount, input.currency)), currency: input.currency,
        subject: (input.description || 'Payment').slice(0, 255), transaction_id: input.reference.slice(0, 255),
        return_url: back(input), cancel_url: back(input),
        expires_date: new Date(Date.now() + 2 * 24 * 3600 * 1000).toISOString(),
        ...(input.customer_email ? { payer_email: input.customer_email } : {}),
        ...(input.customer_name ? { payer_name: input.customer_name.slice(0, 100) } : {})
      })
    });
    if (!r.ok || !r.json?.payment_id || !r.json?.payment_url) throw khipuError(r);
    return { status: 'pending', provider_ref: String(r.json.payment_id), pay_url: String(r.json.payment_url), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${KHIPU}/payments/${encodeURIComponent(ref)}`, { headers: { 'x-api-key': secretOf(ctx, 'Khipu'), Accept: 'application/json' } });
    if (!r.ok) throw khipuError(r);
    const s = String(r.json?.status || '');
    const d = String(r.json?.status_detail || '');
    if (d === 'reversed' || d === 'fully-refunded') return { status: 'cancelled', detail: d.replace('-', ' ') };
    if (d === 'rejected-by-payer') return { status: 'cancelled', detail: 'The customer chose not to pay' };
    if (d === 'marked-as-abuse') return { status: 'failed', detail: 'Marked as abuse' };
    if (s === 'done') return { status: 'approved', detail: null };
    if (s === 'verifying') return { status: 'pending', detail: 'Khipu is verifying the transfer' };
    return pending();
  }
};

// ---- Placetopay (Evertec) Checkout redirection --------------------------------------------------------------
// auth = { login, tranKey: base64(sha256(nonce + seed + secretKey)), nonce: base64(nonce), seed: ISO date }.
// POST {base}/api/session -> requestId, processUrl. POST {base}/api/session/{requestId} -> status.status.
const PLACETOPAY_HOSTS: Record<string, string> = {
  co: 'https://checkout.placetopay.com', ec: 'https://checkout.placetopay.ec'
};
function p2p(ctx: Ctx) {
  const login = cfg(ctx, 'login', 'login', 'Placetopay');
  const key = secretOf(ctx, 'Placetopay');
  const base = ctx.mode === 'live' ? (PLACETOPAY_HOSTS[String(ctx.config?.region || 'co')] || PLACETOPAY_HOSTS.co) : 'https://checkout-test.placetopay.com';
  const nonce = randomBytes(16).toString('hex');
  const seed = new Date().toISOString();
  const tranKey = createHash('sha256').update(nonce + seed + key).digest('base64');
  return { base, auth: { login, tranKey, nonce: Buffer.from(nonce).toString('base64'), seed } };
}
const p2pError = (r: { status: number; json: any }) => providerError('Placetopay', { status: r.status, json: { message: r.json?.status?.message, ...r.json } });
const placetopay: ExtraAdapter = {
  async start(ctx, input) {
    const { base, auth } = p2p(ctx);
    const name = input.customer_name ? splitName(input.customer_name) : null;
    const buyer = {
      ...(name ? { name: name.first.slice(0, 60), surname: name.last.slice(0, 60) } : {}),
      ...(input.customer_email ? { email: input.customer_email } : {}),
      ...(input.phone ? { mobile: String(input.phone).replace(/[^\d+]/g, '') } : {})
    };
    const r = await providerFetch(`${base}/api/session`, {
      method: 'POST', headers: json({}),
      body: JSON.stringify({
        auth, locale: String(ctx.config?.locale || 'es_CO'),
        ...(Object.keys(buyer).length ? { buyer } : {}),
        payment: { reference: input.reference.slice(0, 32), description: (input.description || 'Payment').slice(0, 250), amount: { currency: input.currency, total: Number(decimal(input.amount, input.currency)) } },
        expiration: new Date(Date.now() + 24 * 3600 * 1000).toISOString(),
        returnUrl: back(input), cancelUrl: back(input),
        ipAddress: input.ip || '127.0.0.1', userAgent: 'Get-ly ERP'
      })
    });
    if (!r.ok || !r.json?.requestId || !r.json?.processUrl) throw p2pError(r);
    return { status: 'pending', provider_ref: String(r.json.requestId), pay_url: String(r.json.processUrl), detail: null };
  },
  async check(ctx, ref) {
    const { base, auth } = p2p(ctx);
    const r = await providerFetch(`${base}/api/session/${encodeURIComponent(ref)}`, { method: 'POST', headers: json({}), body: JSON.stringify({ auth }) });
    if (!r.ok) throw p2pError(r);
    const s = String(r.json?.status?.status || '').toUpperCase();
    const msg = r.json?.status?.message ? String(r.json.status.message).slice(0, 200) : null;
    if (s === 'APPROVED') return { status: 'approved', detail: null };
    if (s === 'REJECTED') return { status: (r.json?.payment || []).length ? 'declined' : 'cancelled', detail: msg };
    if (s === 'FAILED') return { status: 'failed', detail: msg };
    return pending();   // PENDING, APPROVED_PARTIAL, PARTIAL_EXPIRED
  }
};

// ---- Mobbex (Argentina): checkout ------------------------------------------------------------------------
// POST https://api.mobbex.com/p/checkout (x-api-key + x-access-token) -> data.id, data.url.
// GET https://api.mobbex.com/p/operations/REF:<reference> -> transactions[].status (200 paid, 400s declined, 401 expired, 601 cancelled ...).
const MOBBEX = 'https://api.mobbex.com';
const mobbexHeaders = (ctx: Ctx) => { const { a, b } = twoSecrets(ctx, 'Mobbex', ['api_key', 'access_token']); return json({ 'x-api-key': a, 'x-access-token': b }); };
const mobbexCode = (raw: any): Checked['status'] => {
  const c = Number(raw);
  if ([200, 201, 300, 301, 302].includes(c)) return 'approved';
  if (c === 400 || c === 403 || (c >= 410 && c <= 419) || c === 604) return 'declined';
  if ([401, 402, 601, 602, 605, 610].includes(c)) return 'cancelled';
  if (c === 500) return 'failed';
  return 'pending';
};
const mobbex: ExtraAdapter = {
  async start(ctx, input) {
    needCurrency('Mobbex', input.currency, ['ARS']);
    if (!input.customer_email) throw new RouteError('Mobbex needs the customer’s email. Add it to the customer first.');
    const r = await providerFetch(`${MOBBEX}/p/checkout`, {
      method: 'POST', headers: mobbexHeaders(ctx),
      body: JSON.stringify({
        total: Number(input.amount.toFixed(2)), currency: 'ARS', reference: input.reference.slice(0, 64),
        description: (input.description || 'Payment').slice(0, 255), return_url: back(input), test: ctx.mode !== 'live',
        customer: {
          email: input.customer_email, name: (input.customer_name || 'Customer').slice(0, 100),
          identification: cfg(ctx, 'default_identification', 'default customer DNI', 'Mobbex'),
          ...(input.phone ? { phone: String(input.phone).replace(/[^\d+]/g, '') } : {})
        }
      })
    });
    if (!r.ok || !r.json?.result || !r.json?.data?.url) throw providerError('Mobbex', { status: r.status, json: { message: r.json?.error, ...r.json } });
    return { status: 'pending', provider_ref: input.reference.slice(0, 64), pay_url: String(r.json.data.url), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${MOBBEX}/p/operations/REF:${encodeURIComponent(ref)}`, { headers: mobbexHeaders(ctx) });
    if (r.status === 404) return pending();   // nobody has paid (or tried) yet
    if (!r.ok || r.json?.result === false) {
      if (r.status === 400 || r.status === 404) return pending();
      throw providerError('Mobbex', { status: r.status, json: { message: r.json?.error, ...r.json } });
    }
    const txs: any[] = Array.isArray(r.json?.data?.transactions) ? r.json.data.transactions : [];
    const codes = txs.map((t) => mobbexCode(t?.status?.code ?? t?.status));
    const main = r.json?.data?.transaction?.payment?.status?.code;
    if (main != null) codes.unshift(mobbexCode(main));
    if (codes.includes('approved')) return { status: 'approved', detail: null };
    const first = codes[0];
    if (first === 'declined') return { status: 'pending', detail: 'The last attempt was declined; the customer can try again' };
    if (first === 'cancelled' || first === 'failed') return { status: first, detail: null };
    return pending();
  }
};

// ---- Windcave (New Zealand, Australia): Hosted Payment Page session --------------------------------------
// POST {host}/api/v1/sessions, Basic <REST username>:<REST API key> -> id, links[rel=hpp].href.
// GET {host}/api/v1/sessions/{id} -> state, transactions[0].authorised.
const windcaveBase = (mode: string) => (mode === 'live' ? 'https://sec.windcave.com/api/v1' : 'https://uat.windcave.com/api/v1');
const windcaveHeaders = (ctx: Ctx) => json({ Authorization: basic(cfg(ctx, 'username', 'REST username', 'Windcave'), secretOf(ctx, 'Windcave')) });
const windcaveError = (r: { status: number; json: any }) => providerError('Windcave', { status: r.status, json: { message: r.json?.errors?.[0]?.message || r.json?.errors?.[0]?.target, ...r.json } });
const windcave: ExtraAdapter = {
  async start(ctx, input) {
    const r = await providerFetch(`${windcaveBase(ctx.mode)}/sessions`, {
      method: 'POST', headers: windcaveHeaders(ctx),
      body: JSON.stringify({
        type: 'purchase', amount: decimal(input.amount, input.currency), currency: input.currency,
        merchantReference: input.reference.slice(0, 64), language: 'en',
        callbackUrls: { approved: back(input), declined: back(input), cancelled: back(input) },
        expires: new Date(Date.now() + 2 * 24 * 3600 * 1000).toISOString().replace(/\.\d{3}Z$/, 'Z')
      })
    });
    const url = (r.json?.links || []).find((l: any) => l?.rel === 'hpp')?.href;
    if (!r.ok || !r.json?.id || !url) throw windcaveError(r);
    return { status: 'pending', provider_ref: String(r.json.id), pay_url: String(url), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${windcaveBase(ctx.mode)}/sessions/${encodeURIComponent(ref)}`, { headers: windcaveHeaders(ctx) });
    if (!r.ok) throw windcaveError(r);
    const txs: any[] = Array.isArray(r.json?.transactions) ? r.json.transactions : [];
    if (txs.some((t) => t?.authorised === true && String(t?.type || 'purchase').toLowerCase() === 'purchase')) return { status: 'approved', detail: null };
    const state = String(r.json?.state || '').toLowerCase();
    if (state === 'complete') {
      return txs.length ? { status: 'declined', detail: txs[0]?.responseText ? String(txs[0].responseText) : null } : { status: 'cancelled', detail: null };
    }
    if (state === 'expired' || state === 'cancelled') return { status: 'cancelled', detail: null };
    return pending();   // init, pending, processing
  }
};

// ---- Eway (Australia, New Zealand): Responsive Shared Page -----------------------------------------------
// POST {host}/AccessCodesShared, Basic <API key>:<API password> -> AccessCode, SharedPaymentUrl.
// GET {host}/AccessCode/{AccessCode} -> TransactionStatus (bool), TransactionID, ResponseMessage.
const ewayBase = (mode: string) => (mode === 'live' ? 'https://api.ewaypayments.com' : 'https://api.sandbox.ewaypayments.com');
const ewayHeaders = (ctx: Ctx) => json({ Authorization: basic(cfg(ctx, 'api_key', 'API key', 'Eway'), secretOf(ctx, 'Eway')) });
const ewayError = (r: { status: number; json: any }) => providerError('Eway', { status: r.status, json: { message: r.json?.Errors ? `error ${r.json.Errors}` : r.json?.Message, ...r.json } });
const eway: ExtraAdapter = {
  async start(ctx, input) {
    const name = splitName(input.customer_name || '');
    const r = await providerFetch(`${ewayBase(ctx.mode)}/AccessCodesShared`, {
      method: 'POST', headers: ewayHeaders(ctx),
      body: JSON.stringify({
        Customer: {
          ...(input.customer_name ? { FirstName: name.first.slice(0, 50), LastName: name.last.slice(0, 50) } : {}),
          ...(input.customer_email ? { Email: input.customer_email.slice(0, 50) } : {}),
          ...(input.phone ? { Phone: String(input.phone).replace(/[^\d+ ]/g, '').slice(0, 32) } : {})
        },
        Payment: {
          TotalAmount: minor(input.amount, input.currency), CurrencyCode: input.currency,
          InvoiceNumber: input.reference.slice(0, 12), InvoiceReference: input.reference.slice(0, 50), InvoiceDescription: (input.description || 'Payment').slice(0, 64)
        },
        RedirectUrl: back(input), CancelUrl: back(input), Method: 'ProcessPayment', TransactionType: 'Purchase',
        CustomerReadOnly: false
      })
    });
    if (!r.ok || !r.json?.AccessCode || !r.json?.SharedPaymentUrl || r.json?.Errors) throw ewayError(r);
    return { status: 'pending', provider_ref: String(r.json.AccessCode), pay_url: String(r.json.SharedPaymentUrl), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${ewayBase(ctx.mode)}/AccessCode/${encodeURIComponent(ref)}`, { headers: ewayHeaders(ctx) });
    if (!r.ok) throw ewayError(r);
    if (r.json?.TransactionStatus === true) return { status: 'approved', detail: null };
    // No transaction yet means the customer hasn't paid; a transaction that failed was declined
    if (r.json?.TransactionID) return { status: 'declined', detail: r.json?.ResponseMessage ? `Eway code ${String(r.json.ResponseMessage).slice(0, 100)}` : null };
    return pending();
  }
};

export const ADAPTERS: Record<string, ExtraAdapter> = {
  ebanx, conekta, wompi, pagseguro, asaas, pagarme, transbank, flow_cl: flow, khipu, placetopay, mobbex, windcave, eway
};

