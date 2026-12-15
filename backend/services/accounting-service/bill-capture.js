// Bill-capture inbox: list/review/confirm/reject the documents waiting in accounting.bill_captures,
// plus the per-tenant inbox settings (bill_capture_settings) and allowed WhatsApp senders
// (bill_capture_whatsapp_senders). There is no upload or OCR here — a capture is only a reference to a
// file already sitting in the 'bill-inbox' storage bucket; extraction, vendor/PO/account matching and
// duplicate detection all run in the database (accounting.bill_capture_match, money_review_srv, etc.),
// which this file calls into rather than redoing. Confirming a capture builds a accounting.bills row the
// same way POST /bills does (see bill-capture-calc.js), then links it with accounting.bill_capture_link_bill
// — the same function money_autopilot's own auto-post route uses to make that link.
const { buildBillRowFromCapture, checkConfirmPreconditions } = require('./bill-capture-calc');

const STATUSES = ['new', 'extracted', 'needs_review', 'created', 'rejected'];
const SOURCES = ['upload', 'email', 'whatsapp'];
const KINDS = ['bill', 'expense'];
const MAX_PAGE_SIZE = 100;

module.exports = function registerBillCapture(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const paginate = (items, req) => {
    const limit = Math.min(Math.max(parseInt(req.query.limit, 10) || 50, 1), MAX_PAGE_SIZE);
    const offset = Math.max(parseInt(req.query.offset, 10) || 0, 0);
    return { items: items.slice(offset, offset + limit), total: items.length, limit, offset };
  };

  // ---------- captures ----------

  app.get('/bill-captures', async (req, res) => {
    try {
      const { status } = req.query;
      if (status !== undefined && !STATUSES.includes(status)) throw badRequest('Unknown status');
      const { data, error } = await schema(req).rpc('bill_capture_list', { p_tenant: req.tenantId, p_status: status || null });
      if (error) throw error;
      const { items, total, limit, offset } = paginate(data?.items || [], req);
      res.json({ counts: data?.counts || {}, items, total, limit, offset });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/bill-captures/:id', async (req, res) => {
    try {
      const { data, error } = await schema(req).rpc('bill_capture_get', { p_tenant: req.tenantId, p_capture: req.params.id });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Reference-only: the file must already be uploaded to the 'bill-inbox' storage bucket at storage_path.
  // Mime type and size come from that upload's own metadata (checked in the database), never from the caller.
  app.post('/bill-captures', async (req, res) => {
    try {
      const { storage_path: storagePath, file_name: fileName, source, sender, kind } = req.body || {};
      if (!storagePath || typeof storagePath !== 'string') throw badRequest('storage_path is required');
      if (source !== undefined && !SOURCES.includes(source)) throw badRequest('Unknown source');
      if (kind !== undefined && !KINDS.includes(kind)) throw badRequest('Pick bill or expense');

      const needsSender = source === 'email' || source === 'whatsapp';
      const { data, error } = needsSender
        ? await schema(req).rpc('bill_capture_srv_add', {
          p_tenant: req.tenantId, p_path: storagePath, p_name: fileName || null, p_source: source,
          p_sender: typeof sender === 'string' ? sender.slice(0, 320) : null, p_kind: kind || 'bill',
        })
        : await schema(req).rpc('bill_capture_add', {
          p_tenant: req.tenantId, p_path: storagePath, p_name: fileName || null, p_source: source || 'upload',
        });
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Corrects the extracted fields and/or the matched vendor/PO/account, re-runs the matcher, adds a
  // review note, or switches bill/expense. Each is independent, so the caller sends only what changed.
  app.patch('/bill-captures/:id', async (req, res) => {
    try {
      const { fields, vendor_id: vendorId, po_id: poId, account_id: accountId, note, kind } = req.body || {};
      if (vendorId !== undefined && vendorId !== null && !UUID.test(vendorId)) throw badRequest('Invalid vendor_id');
      if (poId !== undefined && poId !== null && !UUID.test(poId)) throw badRequest('Invalid po_id');
      if (accountId !== undefined && accountId !== null && !UUID.test(accountId)) throw badRequest('Invalid account_id');
      if (kind !== undefined && !KINDS.includes(kind)) throw badRequest('Pick bill or expense');
      if (note !== undefined && (typeof note !== 'string' || !note.trim() || note.length > 500)) {
        throw badRequest('note must be text up to 500 characters');
      }

      const db = schema(req);
      if (kind !== undefined) {
        const { error } = await db.rpc('bill_capture_set_kind', { p_tenant: req.tenantId, p_capture: req.params.id, p_kind: kind });
        if (error) throw error;
      }
      if (fields !== undefined) {
        if (fields === null || typeof fields !== 'object' || Array.isArray(fields)) throw badRequest('fields must be an object');
        const { error } = await db.rpc('bill_capture_update', {
          p_tenant: req.tenantId, p_capture: req.params.id, p_fields: fields,
          p_vendor: vendorId || null, p_po: poId || null, p_account: accountId || null,
        });
        if (error) throw error;
      }
      if (note !== undefined) {
        const { error } = await db.rpc('money_review_srv', {
          p_tenant: req.tenantId, p_capture: req.params.id, p_reasons: [note.trim()], p_checks: [], p_lines: null,
        });
        if (error) throw error;
      }

      const { data, error } = await db.rpc('bill_capture_get', { p_tenant: req.tenantId, p_capture: req.params.id });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Builds a real accounting.bills row from the capture's current fields (same shape as POST /bills;
  // the database's own trigger numbers it and works out tax/totals) and links it to the capture with
  // accounting.bill_capture_link_bill, the same function the auto-post path uses for that link.
  app.post('/bill-captures/:id/confirm', async (req, res) => {
    try {
      const override = req.body?.override === true;
      const { data: capture, error: getError } = await schema(req).rpc('bill_capture_get', { p_tenant: req.tenantId, p_capture: req.params.id });
      if (getError) throw getError;
      checkConfirmPreconditions(capture, { override });

      const overrides = {};
      if (req.body?.vendor_id !== undefined) {
        if (!UUID.test(req.body.vendor_id || '')) throw badRequest('Invalid vendor_id');
        overrides.vendor_id = req.body.vendor_id;
      }
      const row = buildBillRowFromCapture(req.tenantId, capture, overrides);

      const { data: created, error: insertError } = await schema(req).from('bills').insert([row]).select();
      if (insertError) throw insertError;
      const bill = created[0];

      const { data: linked, error: linkError } = await schema(req).rpc('bill_capture_link_bill', {
        p_tenant: req.tenantId, p_capture: req.params.id, p_bill: bill.id,
      });
      if (linkError) throw linkError;
      res.status(201).json({ ...linked, bill });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/bill-captures/:id/reject', async (req, res) => {
    try {
      const { reason } = req.body || {};
      if (typeof reason !== 'string' || !reason.trim()) throw badRequest('reason is required');
      const { data, error } = await schema(req).rpc('bill_capture_reject', { p_tenant: req.tenantId, p_capture: req.params.id, p_reason: reason.trim() });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- per-tenant inbox settings ----------

  app.get('/bill-capture-settings', async (req, res) => {
    try {
      const { data, error } = await schema(req).from('bill_capture_settings')
        .select('tenant_id, inbox_token, updated_at')
        .eq('tenant_id', req.tenantId)
        .maybeSingle();
      if (error) throw error;
      res.json(data || { tenant_id: req.tenantId, inbox_token: null });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Owners/admins only (enforced in accounting.bill_capture_new_token itself): issues a fresh inbox token,
  // replacing any existing one.
  app.put('/bill-capture-settings', async (req, res) => {
    try {
      const { data, error } = await schema(req).rpc('bill_capture_new_token', { p_tenant: req.tenantId });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- allowed WhatsApp senders ----------

  app.get('/bill-capture-whatsapp-senders', async (req, res) => {
    try {
      const { data, error } = await schema(req).from('bill_capture_whatsapp_senders')
        .select('phone, created_at')
        .eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: false });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Owners/admins only (enforced in accounting.bill_capture_whatsapp_add).
  app.post('/bill-capture-whatsapp-senders', async (req, res) => {
    try {
      const { phone } = req.body || {};
      if (typeof phone !== 'string' || !phone.trim()) throw badRequest('phone is required');
      const { data, error } = await schema(req).rpc('bill_capture_whatsapp_add', { p_tenant: req.tenantId, p_phone: phone });
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Owners/admins only (enforced in accounting.bill_capture_whatsapp_remove).
  app.delete('/bill-capture-whatsapp-senders/:phone', async (req, res) => {
    try {
      const { data, error } = await schema(req).rpc('bill_capture_whatsapp_remove', { p_tenant: req.tenantId, p_phone: req.params.phone });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });
};
