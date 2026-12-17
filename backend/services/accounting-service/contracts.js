// Contract management routes: contract repository, clause library, clauses attached to a contract and
// obligations due soon. Contracts, clauses and obligations live in the existing revenue schema
// (revenue.contracts, revenue.clauses, revenue.contract_obligations); they are read directly and written
// through the existing revenue.* database functions, which check membership and keep versions and events.
// Clause links live in accounting.contract_clause_links (migration 6200).
// Status, window and validation rules live in ./contract-calc.js.
const {
  parseWindowDays,
  parseAsOf,
  withDateStatus,
  nextClausePosition,
  obligationWindow,
  resolveContractClauses,
  validateClause,
  validateContract,
  validateStatusAction,
  validateDecideNote,
} = require('./contract-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const KINDS = ['customer', 'vendor', 'nda', 'partner', 'employment', 'other'];
const REPEATS = ['none', 'monthly', 'quarterly', 'yearly'];
const PARTIES = ['us', 'them'];
const CONTRACT_FIELDS = 'id, number, title, kind, counterparty, customer_id, vendor_id, deal_id, template_id, status, value, currency, '
  + 'start_date, end_date, notice_days, auto_renew, renewal_months, alert_days, owner_id, signed_at, terminated_on, termination_note, '
  + 'renewed_count, version, created_at, updated_at';
const MAX_APPROVERS = 10;
const MAX_ALERT_DAYS = 365;
const MAX_NOTICE_DAYS = 730;

const todayIso = () => new Date().toISOString().slice(0, 10);

module.exports = function registerContracts(app, { sendError, UUID }) {
  const revenue = (req) => req.db.schema('revenue');
  const contracts = (req) => revenue(req).from('contracts');
  const clauses = (req) => revenue(req).from('clauses');
  const obligations = (req) => revenue(req).from('contract_obligations');
  const links = (req) => req.db.schema('accounting').from('contract_clause_links');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (what) => Object.assign(new Error(`${what} not found`), { status: 404 });

  // Calc and database functions raise plain messages; those are the caller's mistake, so 400.
  const asBadRequest = (fn) => {
    try {
      return fn();
    } catch (error) {
      throw badRequest(error.message);
    }
  };

  // A database function saying "... not found" becomes a 404.
  const fromRpcError = (error) => {
    if (error?.code === 'P0001' && /not found$/i.test(error.message || '')) {
      return Object.assign(new Error(error.message), { status: 404 });
    }
    return error;
  };

  const callRpc = async (req, name, params) => {
    const { data, error } = await revenue(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw fromRpcError(error);
    return data;
  };

  const requireId = (value, label) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${label} id`);
    return value;
  };

  const optionalUuid = (value, label) => {
    if (value === undefined || value === null || value === '') return null;
    if (!UUID.test(String(value))) throw badRequest(`Invalid ${label}`);
    return value;
  };

  const optionalDayCount = (value, label, max) => {
    if (value === undefined || value === null || value === '') return undefined;
    const days = Number(value);
    if (!Number.isInteger(days) || days < 0 || days > max) throw badRequest(`${label} must be a whole number from 0 to ${max}`);
    return days;
  };

  // Shared rules from the calc, plus the fields only the revenue schema has.
  const toContractData = (body) => {
    const checked = asBadRequest(() => {
      try {
        return validateContract({ ...body, party: body.counterparty ?? body.party });
      } catch (error) {
        throw new Error(error.message.replace(/^party /, 'counterparty '));
      }
    });
    const kind = body.kind || 'customer';
    if (!KINDS.includes(kind)) throw badRequest(`kind must be one of ${KINDS.join(', ')}`);
    if (checked.currency && !/^[A-Z]{3}$/.test(checked.currency)) throw badRequest('currency must be a 3-letter code');
    const alertDays = optionalDayCount(body.alert_days, 'alert_days', MAX_ALERT_DAYS);
    if (alertDays === 0) throw badRequest(`alert_days must be a whole number from 1 to ${MAX_ALERT_DAYS}`);
    return {
      title: checked.title,
      counterparty: checked.party,
      kind,
      start_date: checked.start_date,
      end_date: checked.end_date,
      value: checked.value,
      currency: checked.currency,
      customer_id: optionalUuid(body.customer_id, 'customer_id'),
      vendor_id: optionalUuid(body.vendor_id, 'vendor_id'),
      template_id: optionalUuid(body.template_id, 'template_id'),
      owner_id: optionalUuid(body.owner_id, 'owner_id'),
      body: typeof body.body === 'string' ? body.body : undefined,
      notice_days: optionalDayCount(body.notice_days, 'notice_days', MAX_NOTICE_DAYS),
      alert_days: alertDays,
      auto_renew: typeof body.auto_renew === 'boolean' ? body.auto_renew : undefined,
      version_note: typeof body.version_note === 'string' ? body.version_note : undefined,
    };
  };

  const loadContract = async (req, id) => {
    const { data, error } = await contracts(req).select(CONTRACT_FIELDS)
      .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Contract');
    return data;
  };

  const loadLinkedClauses = async (req, contractId) => {
    const { data: linkRows, error } = await links(req).select('clause_id, position')
      .eq('tenant_id', req.tenantId).eq('contract_id', contractId)
      .order('position');
    if (error) throw error;
    const ids = (linkRows || []).map((row) => row.clause_id);
    if (!ids.length) return { clauses: [], missing_ids: [] };
    const { data: library, error: clauseError } = await clauses(req).select('id, title, category, body, is_active')
      .eq('tenant_id', req.tenantId).in('id', ids);
    if (clauseError) throw clauseError;
    return resolveContractClauses({ clause_ids: ids }, library || []);
  };

  // ---- Clause library (registered before /contracts/:id so the paths don't collide) ----

  app.get('/contracts/clauses', async (req, res) => {
    try {
      let query = clauses(req).select('id, title, category, body, is_active, created_at, updated_at')
        .eq('tenant_id', req.tenantId);
      if (req.query.category) query = query.eq('category', String(req.query.category));
      const { data, error } = await query.order('category').order('title');
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/contracts/clauses', async (req, res) => {
    try {
      const body = req.body || {};
      const checked = asBadRequest(() => validateClause({ ...body, name: body.title ?? body.name }));
      if (!checked.body.trim()) throw badRequest('body is required');
      const id = await callRpc(req, 'save_clause', {
        p_id: null,
        p_data: { title: checked.name, category: checked.category, body: checked.body, is_active: body.is_active !== false },
      });
      const { data, error } = await clauses(req).select('*').eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Obligations across all contracts ----

  // Open obligations that are overdue or due within window_days of as_of (default today, 30 days).
  app.get('/contracts/obligations', async (req, res) => {
    try {
      const windowDays = asBadRequest(() => parseWindowDays(req.query.window_days));
      const asOf = asBadRequest(() => parseAsOf(req.query.as_of, todayIso()));
      const { data, error } = await obligations(req)
        .select('id, contract_id, title, party, owner_id, due_date, repeat, status, notes')
        .eq('tenant_id', req.tenantId).eq('status', 'open')
        .order('due_date');
      if (error) throw error;
      res.json({ as_of: asOf, window_days: windowDays, ...obligationWindow(data || [], asOf, windowDays) });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/contracts/obligations/:id/complete', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'obligation');
      await callRpc(req, 'complete_contract_obligation', { p_id: id });
      res.json({ completed: id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/contracts/obligations/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'obligation');
      await callRpc(req, 'delete_contract_obligation', { p_id: id });
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Contract repository ----

  // ?status= filters by the date-derived status: upcoming, active, expiring, expired or terminated.
  app.get('/contracts', async (req, res) => {
    try {
      const asOf = asBadRequest(() => parseAsOf(req.query.as_of, todayIso()));
      const { data, error } = await contracts(req).select(CONTRACT_FIELDS)
        .eq('tenant_id', req.tenantId)
        .order('number', { ascending: false });
      if (error) throw error;
      res.json(asBadRequest(() => withDateStatus(data || [], asOf, req.query.status || undefined)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/contracts', async (req, res) => {
    try {
      const data = toContractData(req.body || {});
      const id = await callRpc(req, 'save_contract', { p_id: null, p_data: data });
      const row = await loadContract(req, id);
      res.status(201).json(withDateStatus([row], todayIso())[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/contracts/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const asOf = asBadRequest(() => parseAsOf(req.query.as_of, todayIso()));
      const contract = await loadContract(req, id);
      const { data: obligationRows, error } = await obligations(req)
        .select('id, title, party, owner_id, due_date, repeat, status, done_at, notes')
        .eq('tenant_id', req.tenantId).eq('contract_id', id)
        .order('due_date');
      if (error) throw error;
      const linked = await loadLinkedClauses(req, id);
      res.json({
        ...withDateStatus([contract], asOf)[0],
        clauses: linked.clauses,
        missing_clause_ids: linked.missing_ids,
        obligations: obligationRows || [],
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Full replace of the editable fields. The database only lets the wording change while in draft.
  app.put('/contracts/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const data = toContractData(req.body || {});
      await loadContract(req, id);
      await callRpc(req, 'save_contract', { p_id: id, p_data: data });
      const row = await loadContract(req, id);
      res.json(withDateStatus([row], todayIso())[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Only drafts can be deleted; the database refuses anything else.
  app.delete('/contracts/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      await loadContract(req, id);
      await callRpc(req, 'delete_contract', { p_id: id });
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Approval workflow ----

  // Sends a draft for approval. With no approvers, the first owner/admin to act decides it.
  app.post('/contracts/:id/submit', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const approversInput = req.body?.approvers;
      if (approversInput !== undefined && !Array.isArray(approversInput)) {
        throw badRequest('approvers must be an array of user ids');
      }
      const approvers = approversInput || [];
      if (approvers.length > MAX_APPROVERS) throw badRequest(`approvers can have at most ${MAX_APPROVERS} people`);
      const approverIds = approvers.map((value) => requireId(value, 'approver'));
      await loadContract(req, id);
      await callRpc(req, 'submit_contract', { p_id: id, p_approvers: approverIds });
      const row = await loadContract(req, id);
      res.json(withDateStatus([row], todayIso())[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // The current approver accepts or rejects the pending round.
  app.post('/contracts/:id/decide', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const approve = Boolean(req.body?.approve);
      const note = asBadRequest(() => validateDecideNote(approve, req.body?.note));
      await loadContract(req, id);
      await callRpc(req, 'decide_contract', { p_id: id, p_approve: approve, p_note: note || null });
      const row = await loadContract(req, id);
      res.json(withDateStatus([row], todayIso())[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Lifecycle actions once approved: draft (undo), link_signature (attach an e-sign
  // request from docs.sign_requests, which then syncs status automatically), signed
  // (mark signed outside the e-sign flow), terminate, renew.
  app.post('/contracts/:id/status', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const body = req.body || {};
      const checked = asBadRequest(() => validateStatusAction(body.action, body));
      const data = { note: checked.note, date: checked.date };
      if (checked.action === 'link_signature') {
        data.sign_request_id = requireId(body.sign_request_id, 'sign_request_id');
      }
      await loadContract(req, id);
      await callRpc(req, 'set_contract_status', { p_id: id, p_action: checked.action, p_data: data });
      const row = await loadContract(req, id);
      res.json(withDateStatus([row], todayIso())[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Version history ----

  app.get('/contracts/:id/versions', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      await loadContract(req, id);
      const { data, error } = await revenue(req).from('contract_versions')
        .select('version, title, note, created_by, created_at')
        .eq('tenant_id', req.tenantId).eq('contract_id', id)
        .order('version', { ascending: false });
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Restoring copies an old version's wording into a new version; only drafts can be restored.
  app.post('/contracts/:id/versions/:version/restore', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const version = Number(req.params.version);
      if (!Number.isInteger(version) || version < 1) throw badRequest('version must be a whole number of 1 or more');
      await loadContract(req, id);
      await callRpc(req, 'restore_contract_version', { p_id: id, p_version: version });
      const row = await loadContract(req, id);
      res.json(withDateStatus([row], todayIso())[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Clauses attached to a contract ----

  app.get('/contracts/:id/clauses', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      await loadContract(req, id);
      res.json(await loadLinkedClauses(req, id));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/contracts/:id/clauses', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const clauseId = requireId(req.body?.clause_id, 'clause');
      await loadContract(req, id);
      const { data: clause, error: clauseError } = await clauses(req).select('id')
        .eq('tenant_id', req.tenantId).eq('id', clauseId).maybeSingle();
      if (clauseError) throw clauseError;
      if (!clause) throw notFound('Clause');

      const { data: existing, error: linkError } = await links(req).select('position')
        .eq('tenant_id', req.tenantId).eq('contract_id', id);
      if (linkError) throw linkError;
      const position = req.body?.position === undefined
        ? nextClausePosition(existing || [])
        : Number(req.body.position);
      if (!Number.isInteger(position) || position < 1) throw badRequest('position must be a whole number of 1 or more');

      const { data, error } = await links(req)
        .insert([{ tenant_id: req.tenantId, contract_id: id, clause_id: clauseId, position }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/contracts/:id/clauses/:clauseId', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const clauseId = requireId(req.params.clauseId, 'clause');
      const { data, error } = await links(req).delete()
        .eq('tenant_id', req.tenantId).eq('contract_id', id).eq('clause_id', clauseId)
        .select('id');
      if (error) throw error;
      if (!data || !data.length) throw notFound('Clause link');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- Obligations on one contract ----

  app.get('/contracts/:id/obligations', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const windowDays = asBadRequest(() => parseWindowDays(req.query.window_days));
      const asOf = asBadRequest(() => parseAsOf(req.query.as_of, todayIso()));
      await loadContract(req, id);
      const { data, error } = await obligations(req)
        .select('id, title, party, owner_id, due_date, repeat, status, done_at, notes')
        .eq('tenant_id', req.tenantId).eq('contract_id', id)
        .order('due_date');
      if (error) throw error;
      res.json({ all: data || [], as_of: asOf, window_days: windowDays, ...obligationWindow(data || [], asOf, windowDays) });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/contracts/:id/obligations', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const body = req.body || {};
      const title = typeof body.title === 'string' ? body.title.trim() : '';
      if (!title) throw badRequest('title is required');
      if (!DATE.test(body.due_date || '')) throw badRequest('due_date must be YYYY-MM-DD');
      asBadRequest(() => parseAsOf(body.due_date, body.due_date));
      const repeat = body.repeat || 'none';
      if (!REPEATS.includes(repeat)) throw badRequest(`repeat must be one of ${REPEATS.join(', ')}`);
      const party = body.party || 'us';
      if (!PARTIES.includes(party)) throw badRequest('party must be us or them');

      await loadContract(req, id);
      const obligationId = await callRpc(req, 'save_contract_obligation', {
        p_id: null,
        p_data: {
          contract_id: id,
          title,
          due_date: body.due_date,
          repeat,
          party,
          owner_id: optionalUuid(body.owner_id, 'owner_id'),
          notes: typeof body.notes === 'string' ? body.notes : null,
        },
      });
      const { data, error } = await obligations(req).select('*')
        .eq('tenant_id', req.tenantId).eq('id', obligationId).maybeSingle();
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });
};
