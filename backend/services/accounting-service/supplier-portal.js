// Supplier (vendor) self-service portal: a vendor-facing read/limited-write surface inside
// accounting-service for the routes a future portal UI would call, scoped to one vendor's own data.
//
// A vendor is external to the tenant: it never gets a public.tenant_members row and never signs in
// through Supabase auth, so it cannot use the normal per-request JWT the rest of this service relies
// on (see the `x-tenant-id` + Authorization middleware in server.js). Instead an owner/admin/accountant
// issues the vendor a time-limited access token; the vendor sends that raw token on every request and
// this file hashes it before any database call. The vendor-facing routes below run with the anon key
// (never the service role key) and reach the database ONLY through the accounting.vendor_portal_*
// SECURITY DEFINER functions from migration 6341 - never through the tenant_members RLS policies that
// protect the same tables for internal users. Those functions re-check the token hash on every call.
//
// Internal routes (issue/list/revoke tokens, review submissions) are registered the normal way, after
// the tenant-auth middleware in server.js, and rely on that middleware's req.db / req.tenantId plus the
// accounting.vendor_portal_* table RLS (owner/admin/accountant can write; viewer can read).
//
// The pure validation (token hashing, line-item totals) lives in ./supplier-portal-calc.js.
const { createClient } = require('@supabase/supabase-js');
const {
  generateRawToken,
  hashToken,
  expiryFromDays,
  normalizeSubmittedLines,
  normalizeVendorRef,
  normalizeNote,
  normalizeMessageBody,
} = require('./supplier-portal-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const DEFAULT_EXPIRY_DAYS = 90;
const TOKEN_HEADER = 'x-portal-token';

let anonDb = null;
// The vendor-facing routes never carry a signed-in user, so they use the low-privilege anon key and
// lean entirely on the SECURITY DEFINER functions for access control (see migration 6341).
const vendorDb = () => {
  if (!anonDb) {
    if (!process.env.SUPABASE_URL || !process.env.SUPABASE_ANON_KEY) return null;
    anonDb = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_ANON_KEY, {
      auth: { persistSession: false, autoRefreshToken: false },
    }).schema('accounting');
  }
  return anonDb;
};

// Only our own messages and the database's own raised messages (P0001) reach the vendor
const vendorError = (res, error, fallback) => {
  if (error?.status) return res.status(error.status).json({ error: error.message });
  if (error?.code === 'P0001') return res.status(400).json({ error: error.message });
  console.error('Supplier portal error:', error);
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

// ---------- public, vendor-token-authed routes ----------
// Call this once, early in server.js (after express.json(), before the tenant-auth middleware), so
// these routes get JSON bodies but skip the tenant-auth middleware entirely.
function registerSupplierPortalPublic(app) {
  const db = () => {
    const client = vendorDb();
    if (!client) throw Object.assign(new Error('The supplier portal is not set up yet'), { status: 503 });
    return client;
  };

  app.get('/supplier-portal/public/whoami', async (req, res) => {
    try {
      const { data, error } = await db().rpc('vendor_portal_whoami', { p_token_hash: hashToken(tokenFromRequest(req)) }).maybeSingle();
      if (error) throw error;
      if (!data) return res.status(401).json({ error: 'Invalid or expired access link' });
      res.json(data);
    } catch (error) {
      vendorError(res, error, 'That access link is not valid');
    }
  });

  app.get('/supplier-portal/public/bills', async (req, res) => {
    try {
      const { data, error } = await db().rpc('vendor_portal_bills', { p_token_hash: hashToken(tokenFromRequest(req)) });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      vendorError(res, error, 'Could not load your bills right now');
    }
  });

  app.get('/supplier-portal/public/payments', async (req, res) => {
    try {
      const { data, error } = await db().rpc('vendor_portal_payments', { p_token_hash: hashToken(tokenFromRequest(req)) });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      vendorError(res, error, 'Could not load your payment history right now');
    }
  });

  app.post('/supplier-portal/public/invoices', async (req, res) => {
    try {
      const body = req.body || {};
      const { lines, amount } = normalizeSubmittedLines(body.line_items);
      const vendorRef = normalizeVendorRef(body.vendor_ref);
      const notes = normalizeNote(body.notes, 'Notes');
      const currency = body.currency === undefined || body.currency === null || body.currency === ''
        ? null : String(body.currency).toUpperCase();
      if (currency !== null && !/^[A-Z]{3}$/.test(currency)) throw Object.assign(new Error('currency must be a 3-letter code'), { status: 400 });
      const billDate = body.bill_date || null;
      const dueDate = body.due_date || null;
      if (billDate && !DATE.test(billDate)) throw Object.assign(new Error('bill_date must be YYYY-MM-DD'), { status: 400 });
      if (dueDate && !DATE.test(dueDate)) throw Object.assign(new Error('due_date must be YYYY-MM-DD'), { status: 400 });

      const { data, error } = await db().rpc('vendor_portal_submit_invoice', {
        p_token_hash: hashToken(tokenFromRequest(req)),
        p_vendor_ref: vendorRef,
        p_bill_date: billDate,
        p_due_date: dueDate,
        p_currency: currency,
        p_line_items: lines,
        p_amount: amount,
        p_notes: notes,
      });
      if (error) throw error;
      res.status(201).json({ id: data, amount, status: 'pending_review' });
    } catch (error) {
      vendorError(res, error, 'Could not submit that invoice right now');
    }
  });

  app.get('/supplier-portal/public/bills/:billId/messages', async (req, res) => {
    try {
      const { data, error } = await db().rpc('vendor_portal_messages_list', {
        p_token_hash: hashToken(tokenFromRequest(req)),
        p_bill_id: req.params.billId,
      });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      vendorError(res, error, 'Could not load those messages right now');
    }
  });

  app.post('/supplier-portal/public/bills/:billId/messages', async (req, res) => {
    try {
      const body = normalizeMessageBody(req.body?.body);
      const { data, error } = await db().rpc('vendor_portal_messages_post', {
        p_token_hash: hashToken(tokenFromRequest(req)),
        p_bill_id: req.params.billId,
        p_body: body,
      });
      if (error) throw error;
      res.status(201).json({ id: data });
    } catch (error) {
      vendorError(res, error, 'Could not send that message right now');
    }
  });

  // The vendor's one general thread: not tied to any bill, so it exists before a vendor's first
  // bill (onboarding) and for anything that isn't about a bill (migration 6427).
  app.get('/supplier-portal/public/messages', async (req, res) => {
    try {
      const { data, error } = await db().rpc('vendor_portal_messages_list_general', {
        p_token_hash: hashToken(tokenFromRequest(req)),
      });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      vendorError(res, error, 'Could not load those messages right now');
    }
  });

  app.post('/supplier-portal/public/messages', async (req, res) => {
    try {
      const body = normalizeMessageBody(req.body?.body);
      const { data, error } = await db().rpc('vendor_portal_messages_post_general', {
        p_token_hash: hashToken(tokenFromRequest(req)),
        p_body: body,
      });
      if (error) throw error;
      res.status(201).json({ id: data });
    } catch (error) {
      vendorError(res, error, 'Could not send that message right now');
    }
  });
}

// ---------- internal, tenant-member routes ----------
// Call this the normal way, alongside the other require('./x')(app, { sendError, UUID }) calls at
// the bottom of server.js, after the tenant-auth middleware. RLS (owner/admin/accountant write,
// viewer read) does the access control; req.db is the signed-in user's own client.
module.exports = function registerSupplierPortal(app, { sendError, UUID }) {
  const tokens = (req) => req.db.schema('accounting').from('vendor_portal_tokens');
  const submissions = (req) => req.db.schema('accounting').from('vendor_portal_submissions');
  const messages = (req) => req.db.schema('accounting').from('vendor_portal_messages');
  const bills = (req) => req.db.schema('accounting').from('bills');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  // List a vendor's tokens (never the raw token, never the hash - only metadata)
  app.get('/supplier-portal/vendors/:id/tokens', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Choose a vendor');
      const { data, error } = await tokens(req)
        .select('id, label, created_at, expires_at, revoked_at, last_used_at')
        .eq('tenant_id', req.tenantId)
        .eq('vendor_id', req.params.id)
        .order('created_at', { ascending: false });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Issue a new token. The raw token is returned once, here, and never stored.
  app.post('/supplier-portal/vendors/:id/tokens', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Choose a vendor');
      const token = generateRawToken();
      const tokenHash = hashToken(token);
      const expiresAt = expiryFromDays(req.body?.expires_in_days ?? DEFAULT_EXPIRY_DAYS);
      const label = req.body?.label ? String(req.body.label).slice(0, 120) : null;

      const { data, error } = await tokens(req)
        .insert([{
          tenant_id: req.tenantId,
          vendor_id: req.params.id,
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
  app.post('/supplier-portal/tokens/:id/revoke', async (req, res) => {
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

  // Submissions awaiting review (or any status, with ?status=)
  app.get('/supplier-portal/submissions', async (req, res) => {
    try {
      const { status } = req.query;
      if (status !== undefined && !['pending_review', 'approved', 'rejected'].includes(status)) {
        throw badRequest('Unknown status');
      }
      let query = submissions(req)
        .select('*, vendor:vendors(id, name)')
        .eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: false });
      if (status) query = query.eq('status', status);
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Reject a submission with a reason
  app.post('/supplier-portal/submissions/:id/reject', async (req, res) => {
    try {
      const note = String(req.body?.review_note || '').trim();
      if (!note) throw badRequest('A reason is required');
      const { data, error } = await submissions(req)
        .update({ status: 'rejected', review_note: note.slice(0, 2000) })
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .eq('status', 'pending_review')
        .select('id');
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Submission not found or already reviewed' });
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Approve a submission: the reviewer maps each line to a real account, which creates the bill.
  // line_items here are the vendor's submitted lines, carried over with an account_id added to each.
  app.post('/supplier-portal/submissions/:id/approve', async (req, res) => {
    try {
      const { data: rows, error: findError } = await submissions(req)
        .select('*')
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .eq('status', 'pending_review');
      if (findError) throw findError;
      if (!rows.length) return res.status(404).json({ error: 'Submission not found or already reviewed' });
      const submission = rows[0];

      const mapped = Array.isArray(req.body?.line_items) ? req.body.line_items : null;
      if (!mapped || mapped.length === 0) throw badRequest('Map each line to an account before approving');
      const lineItems = mapped.map((line, index) => {
        const source = submission.line_items[index] || {};
        if (!UUID.test(line?.account_id || '')) throw badRequest('Each line needs an account');
        return {
          description: source.description || null,
          account_id: line.account_id,
          amount: Number(source.amount),
          tax_rate_id: line.tax_rate_id || null,
          cost_center_id: line.cost_center_id || null,
        };
      });

      const { data: billRows, error: billError } = await bills(req)
        .insert([{
          tenant_id: req.tenantId,
          vendor_id: submission.vendor_id,
          vendor_ref: submission.vendor_ref,
          bill_date: submission.bill_date || new Date().toISOString().slice(0, 10),
          due_date: submission.due_date,
          notes: submission.notes,
          currency: submission.currency,
          line_items: lineItems,
          from_portal: true,
        }])
        .select('id');
      if (billError) throw billError;
      const billId = billRows[0].id;

      const { error: updateError } = await submissions(req)
        .update({ status: 'approved', bill_id: billId })
        .eq('id', submission.id)
        .eq('tenant_id', req.tenantId);
      if (updateError) throw updateError;

      res.status(201).json({ bill_id: billId });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Internal side of a bill's message thread
  app.get('/supplier-portal/bills/:id/messages', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Choose a bill');
      const { data, error } = await messages(req)
        .select('*')
        .eq('tenant_id', req.tenantId)
        .eq('bill_id', req.params.id)
        .order('created_at');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/supplier-portal/bills/:id/messages', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Choose a bill');
      const body = normalizeMessageBody(req.body?.body);
      const { data: billRows, error: billError } = await bills(req)
        .select('id, vendor_id')
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (billError) throw billError;
      if (!billRows) return res.status(404).json({ error: 'Bill not found' });

      const { data, error } = await messages(req)
        .insert([{
          tenant_id: req.tenantId,
          bill_id: req.params.id,
          vendor_id: billRows.vendor_id,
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

  // Internal side of a vendor's one general thread: not tied to any bill (migration 6427), so it
  // works before a vendor's first bill exists and for anything that isn't about a bill. RLS does
  // the access control (owner/admin/accountant write, any member read) once bill_id accepts NULL.
  app.get('/supplier-portal/vendors/:id/messages', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Choose a vendor');
      const { data, error } = await messages(req)
        .select('*')
        .eq('tenant_id', req.tenantId)
        .eq('vendor_id', req.params.id)
        .is('bill_id', null)
        .order('created_at');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/supplier-portal/vendors/:id/messages', async (req, res) => {
    try {
      if (!UUID.test(req.params.id)) throw badRequest('Choose a vendor');
      const body = normalizeMessageBody(req.body?.body);
      const { data: vendorRows, error: vendorLookupError } = await req.db.schema('accounting').from('vendors')
        .select('id')
        .eq('id', req.params.id)
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (vendorLookupError) throw vendorLookupError;
      if (!vendorRows) return res.status(404).json({ error: 'Vendor not found' });

      const { data, error } = await messages(req)
        .insert([{
          tenant_id: req.tenantId,
          bill_id: null,
          vendor_id: req.params.id,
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

module.exports.registerSupplierPortalPublic = registerSupplierPortalPublic;
