// Customer self-service AR portal: a customer-facing read/limited-write surface, mirroring
// supplier-portal.js (migration 6341) on the AR side instead of AP.
//
// A customer is external to the tenant: it never gets a public.tenant_members row and never signs in
// through Supabase auth, so it cannot use the normal per-request JWT the rest of this service relies
// on (see the `x-tenant-id` + Authorization middleware in server.js). Instead an owner/admin/accountant
// issues the customer a time-limited access token; the customer sends that raw token on every request
// and this file hashes it before any database call. The customer-facing routes below run with the
// anon key (never the service role key) and reach the database ONLY through the
// accounting.customer_portal_* SECURITY DEFINER functions from migration 6401 - never through the
// tenant_members RLS policies that protect the same tables for internal users. Those functions
// re-check the token hash on every call.
//
// Internal routes (issue/list/revoke tokens, read/post the internal side of a message thread) are
// registered the normal way, after the tenant-auth middleware in server.js, and rely on that
// middleware's req.db / req.tenantId plus the accounting.customer_portal_* table RLS
// (owner/admin/accountant can write; viewer can read).
//
// The pure validation (token hashing, message body limits) lives in ./customer-portal-calc.js.
const { createClient } = require('@supabase/supabase-js');
const { generateRawToken, hashToken, expiryFromDays, normalizeMessageBody } = require('./customer-portal-calc');

const DEFAULT_EXPIRY_DAYS = 90;
const TOKEN_HEADER = 'x-portal-token';

let anonDb = null;
// The customer-facing routes never carry a signed-in user, so they use the low-privilege anon key
// and lean entirely on the SECURITY DEFINER functions for access control (see migration 6401).
const customerDb = () => {
  if (!anonDb) {
    if (!process.env.SUPABASE_URL || !process.env.SUPABASE_ANON_KEY) return null;
    anonDb = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_ANON_KEY, {
      auth: { persistSession: false, autoRefreshToken: false },
    }).schema('accounting');
  }
  return anonDb;
};

// Only our own messages and the database's own raised messages (P0001) reach the customer
const customerError = (res, error, fallback) => {
  if (error?.status) return res.status(error.status).json({ error: error.message });
  if (error?.code === 'P0001') return res.status(400).json({ error: error.message });
  console.error('Customer portal error:', error);
  res.status(400).json({ error: fallback });
};

const tokenFromRequest = (req) => {
  const header = req.headers[TOKEN_HEADER];
  const token = typeof header === 'string' ? header : req.body?.token;
  if (typeof token !== 'string' || !token.trim()) {
    throw Object.assign(new Error('An access link is required'), { status: 401 });
  }
  return token.trim();
};

// ---------- public, customer-token-authed routes ----------
// Call this once, early in server.js (after express.json(), before the tenant-auth middleware), so
// these routes get JSON bodies but skip the tenant-auth middleware entirely.
function registerCustomerPortalPublic(app) {
  const db = () => {
    const client = customerDb();
    if (!client) throw Object.assign(new Error('The customer portal is not set up yet'), { status: 503 });
    return client;
  };

  app.get('/customer-portal/public/whoami', async (req, res) => {
    try {
      const { data, error } = await db().rpc('customer_portal_whoami', { p_token_hash: hashToken(tokenFromRequest(req)) }).maybeSingle();
      if (error) throw error;
      if (!data) return res.status(401).json({ error: 'Invalid or expired access link' });
      res.json(data);
    } catch (error) {
      customerError(res, error, 'That access link is not valid');
    }
  });

  app.get('/customer-portal/public/invoices', async (req, res) => {
    try {
      const { data, error } = await db().rpc('customer_portal_invoices', { p_token_hash: hashToken(tokenFromRequest(req)) });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      customerError(res, error, 'Could not load your invoices right now');
    }
  });

  app.get('/customer-portal/public/receipts', async (req, res) => {
    try {
      const { data, error } = await db().rpc('customer_portal_receipts', { p_token_hash: hashToken(tokenFromRequest(req)) });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      customerError(res, error, 'Could not load your payment history right now');
    }
  });

  app.get('/customer-portal/public/invoices/:invoiceId/messages', async (req, res) => {
    try {
      const { data, error } = await db().rpc('customer_portal_messages_list', {
        p_token_hash: hashToken(tokenFromRequest(req)),
        p_invoice_id: req.params.invoiceId,
      });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      customerError(res, error, 'Could not load those messages right now');
    }
  });

  app.post('/customer-portal/public/invoices/:invoiceId/messages', async (req, res) => {
    try {
      const body = normalizeMessageBody(req.body?.body);
      const { data, error } = await db().rpc('customer_portal_messages_post', {
        p_token_hash: hashToken(tokenFromRequest(req)),
        p_invoice_id: req.params.invoiceId,
        p_body: body,
      });
      if (error) throw error;
      res.status(201).json({ id: data });
    } catch (error) {
      customerError(res, error, 'Could not send that message right now');
    }
  });
}

// ---------- internal, tenant-member routes ----------
// Call this the normal way, alongside the other require('./x')(app, { sendError, UUID }) calls at
// the bottom of server.js, after the tenant-auth middleware. RLS (owner/admin/accountant write,
// viewer read) does the access control; req.db is the signed-in user's own client.
module.exports = function registerCustomerPortal(app, { sendError, UUID }) {
  const tokens = (req) => req.db.schema('accounting').from('customer_portal_tokens');
  const messages = (req) => req.db.schema('accounting').from('customer_portal_messages');
  const invoices = (req) => req.db.schema('accounting').from('invoices');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  // List a customer's tokens (never the raw token, never the hash - only metadata)
  app.get('/customer-portal/customers/:id/tokens', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Choose a customer');
      const { data, error } = await tokens(req)
        .select('id, label, created_at, expires_at, revoked_at, last_used_at')
        .eq('tenant_id', req.tenantId)
        .eq('customer_id', req.params.id)
        .order('created_at', { ascending: false });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Issue a new token. The raw token is returned once, here, and never stored.
  app.post('/customer-portal/customers/:id/tokens', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Choose a customer');
      const token = generateRawToken();
      const tokenHash = hashToken(token);
      const expiresAt = expiryFromDays(req.body?.expires_in_days ?? DEFAULT_EXPIRY_DAYS);
      const label = req.body?.label ? String(req.body.label).slice(0, 120) : null;

      const { data, error } = await tokens(req)
        .insert([{
          tenant_id: req.tenantId,
          customer_id: req.params.id,
          token_hash: tokenHash,
          label,
          expires_at: expiresAt.toISOString(),
        }])
        .select('id, label, created_at, expires_at');
      if (error) throw error;
      res.status(201).json({ ...data[0], token });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Revoke a token (soft-delete: keep the audit trail, just make it unusable)
  app.post('/customer-portal/tokens/:id/revoke', async (req, res) => {
    try {
      const { data, error } = await tokens(req)
        .update({ revoked_at: new Date().toISOString() })
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .select('id');
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Token not found' });
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Internal side of an invoice's message thread
  app.get('/customer-portal/invoices/:id/messages', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Choose an invoice');
      const { data, error } = await messages(req)
        .select('*')
        .eq('tenant_id', req.tenantId)
        .eq('invoice_id', req.params.id)
        .order('created_at');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/customer-portal/invoices/:id/messages', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Choose an invoice');
      const body = normalizeMessageBody(req.body?.body);
      const { data: invoiceRows, error: invoiceError } = await invoices(req)
        .select('id, customer_id')
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (invoiceError) throw invoiceError;
      if (!invoiceRows) return res.status(404).json({ error: 'Invoice not found' });

      const { data, error } = await messages(req)
        .insert([{
          tenant_id: req.tenantId,
          invoice_id: req.params.id,
          customer_id: invoiceRows.customer_id,
          author_type: 'internal',
          body,
        }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });
};

module.exports.registerCustomerPortalPublic = registerCustomerPortalPublic;
