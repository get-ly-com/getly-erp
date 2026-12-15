// Returns management endpoints: RMAs with lines, inspection with rule-based disposition, refund proposals a person
// approves, and return-reason analytics. The rules are in ./returns-calc.js; tables are in migration 6310.
// Nothing here moves money. Stock moves only through the explicit apply-disposition endpoint, which reuses the
// existing inventory.adjust_stock function (the same one behind POST /items/:id/adjust).
const crypto = require('crypto');
const {
  DISPOSITIONS,
  DEFAULT_WINDOW_DAYS,
  checkCondition,
  checkReason,
  checkLineQuantities,
  chooseDisposition,
  normaliseDispositionRule,
  normaliseFeeRule,
  proposeRefund,
  returnAnalytics,
  parseDate,
  daysBetween
} = require('./returns-calc');
const { sendPlanError } = require('./warehouse-route-errors');

const MAX_LIST = 500;
const MAX_LINES = 200;
const MAX_RULES = 1000;
const PAGE = 1000;
const MAX_ANALYTICS_ROWS = 50000;
const MAX_ANALYTICS_DAYS = 3660;
const DEFAULT_ANALYTICS_DAYS = 90;
const IN_CHUNK = 300;
const MONEY_MAX = 1e12;
const RESTOCK = ['restock_new', 'restock_open_box'];
// Returns from these sources restock and credit through their own flows (revenue / commerce RPCs).
const APPLY_SOURCES = ['manual'];
const EDITABLE = ['open', 'inspected', 'proposed'];
const SOURCE_TYPES = ['manual', 'sales_return', 'shop_request', 'invoice'];
const STATUSES = ['open', 'inspected', 'proposed', 'approved', 'cancelled'];

const RMA_COLUMNS = 'id, number, source_type, source_id, customer_id, customer_name, sold_on, received_on, status, notes, created_at, updated_at';
const LINE_COLUMNS = 'id, rma_id, item_id, description, reason, qty_sold, qty_returned, already_returned_qty, unit_price, amount_paid, '
  + 'already_refunded, condition, missing_parts_deduction, disposition, disposition_rule_id, disposition_overridden, '
  + 'inspection_notes, inspected_by, inspected_at, applied_by, applied_at, applied_location_id, created_at';
const PROPOSAL_COLUMNS = 'id, rma_id, lines, warnings, total_gross, total_fees, total_deductions, total_paid, total_refund, status, '
  + 'approved_total, decision_note, decided_by, decided_at, created_at';
const DISPOSITION_RULE_COLUMNS = 'id, condition, category_id, min_days, max_days, disposition, priority, created_at, updated_at';
const FEE_RULE_COLUMNS = 'id, condition, category_id, min_days, max_days, fee_pct, priority, created_at, updated_at';

const userError = (message) => Object.assign(new Error(message), { status: 400 });
const notFound = () => Object.assign(new Error('Not found'), { status: 404 });
const conflict = (message) => Object.assign(new Error(message), { status: 409 });

const todayUtc = () => new Date().toISOString().slice(0, 10);

const optionalText = (value, label, max = 500) => {
  if (value == null || value === '') return null;
  if (typeof value !== 'string') throw userError(`${label} must be text`);
  const text = value.trim();
  if (text.length > max) throw userError(`${label} is too long`);
  return text || null;
};

const readDate = (value, label) => {
  if (value == null || value === '') return null;
  parseDate(value, label);
  return value;
};

const readMoney = (value, label, fallback = 0) => {
  if (value == null || value === '') return fallback;
  const n = Number(value);
  if (!Number.isFinite(n) || n < 0 || n > MONEY_MAX) throw userError(`${label} must be an amount of 0 or more`);
  return Math.round(n * 100) / 100;
};

const chunks = (list, size) => Array.from({ length: Math.ceil(list.length / size) }, (_, i) => list.slice(i * size, (i + 1) * size));

module.exports = function register(app, { sendError, UUID }) {
  const fail = (res, error) => sendPlanError(res, sendError, error);
  const inv = (req, table) => req.db.schema('inventory').from(table);
  const optionalId = (value, label) => {
    if (value == null || value === '') return null;
    if (!UUID.test(value)) throw userError(`Choose a valid ${label}`);
    return value;
  };
  const checkId = (id) => {
    if (!UUID.test(id || '')) throw notFound();
  };

  // ---------------------------------------------------------------- loaders

  const loadSettings = async (req) => {
    const { data, error } = await inv(req, 'rma_settings').select('return_window_days, updated_at')
      .eq('tenant_id', req.tenantId).maybeSingle();
    if (error) throw error;
    return data || { return_window_days: DEFAULT_WINDOW_DAYS, updated_at: null };
  };

  const loadRules = async (req, table, columns) => {
    const { data, error } = await inv(req, table).select(columns).eq('tenant_id', req.tenantId)
      .order('priority').order('created_at').limit(MAX_RULES);
    if (error) throw error;
    return data || [];
  };

  const loadRma = async (req, id) => {
    checkId(id);
    const { data, error } = await inv(req, 'rmas').select(RMA_COLUMNS).eq('id', id).eq('tenant_id', req.tenantId).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound();
    return data;
  };

  const loadLines = async (req, rmaId) => {
    const { data, error } = await inv(req, 'rma_lines').select(LINE_COLUMNS)
      .eq('rma_id', rmaId).eq('tenant_id', req.tenantId).order('created_at').limit(MAX_LINES);
    if (error) throw error;
    return data || [];
  };

  const loadItems = async (req, ids, columns = 'id, name, category_id, vendor_id') => {
    const unique = [...new Set(ids.filter(Boolean))];
    const results = await Promise.all(chunks(unique, IN_CHUNK).map(async (part) => {
      const { data, error } = await req.db.schema('inventory').from('items').select(columns)
        .eq('tenant_id', req.tenantId).in('id', part);
      if (error) throw error;
      return data || [];
    }));
    return new Map(results.flat().map((item) => [item.id, item]));
  };

  const setRmaStatus = async (req, id, status) => {
    const { error } = await inv(req, 'rmas').update({ status, updated_at: new Date().toISOString() })
      .eq('id', id).eq('tenant_id', req.tenantId);
    if (error) throw error;
  };

  const supersedeOpenProposals = async (req, rmaId) => {
    const { error } = await inv(req, 'rma_refund_proposals').update({ status: 'superseded' })
      .eq('rma_id', rmaId).eq('tenant_id', req.tenantId).eq('status', 'proposed');
    if (error) throw error;
  };

  // ---------------------------------------------------------------- body -> rows

  const lineRow = (body, index) => {
    const label = `Line ${index + 1}`;
    if (!body || typeof body !== 'object') throw userError(`${label} is missing`);
    let quantities;
    try {
      quantities = checkLineQuantities(body);
      checkReason(body.reason);
    } catch (error) {
      throw userError(`${label}: ${error.message}`);
    }
    const itemId = optionalId(body.item_id, 'item');
    const description = optionalText(body.description, `${label} description`, 300);
    if (!itemId && !description) throw userError(`${label} needs an item or a description`);
    const unitPrice = readMoney(body.unit_price, `${label} unit price`, null);
    if (unitPrice == null) throw userError(`${label} needs a unit price`);
    return {
      item_id: itemId,
      description,
      reason: body.reason,
      ...quantities,
      unit_price: unitPrice,
      amount_paid: readMoney(body.amount_paid, `${label} amount paid`, Math.round(unitPrice * quantities.qty_sold * 100) / 100),
      already_refunded: readMoney(body.already_refunded, `${label} already refunded`)
    };
  };

  const rmaRow = (body) => {
    const soldOn = readDate(body.sold_on, 'Sale date');
    if (!soldOn) throw userError('Enter the sale date');
    const receivedOn = readDate(body.received_on, 'Received date') || todayUtc();
    if (receivedOn < soldOn) throw userError('Received date cannot be before the sale date');
    if (receivedOn > todayUtc()) throw userError('Received date cannot be in the future');
    const sourceType = body.source_type || 'manual';
    if (!SOURCE_TYPES.includes(sourceType)) throw userError(`Source must be one of: ${SOURCE_TYPES.join(', ')}`);
    const sourceId = optionalId(body.source_id, 'source record');
    if (sourceType !== 'manual' && !sourceId) throw userError('Choose the source record for this return');
    return {
      number: optionalText(body.number, 'RMA number', 40) || `RMA-${receivedOn.replace(/-/g, '')}-${crypto.randomBytes(3).toString('hex').toUpperCase()}`,
      source_type: sourceType,
      source_id: sourceId,
      customer_id: optionalId(body.customer_id, 'customer'),
      customer_name: optionalText(body.customer_name, 'Customer name', 200),
      sold_on: soldOn,
      received_on: receivedOn,
      notes: optionalText(body.notes, 'Notes', 2000)
    };
  };

  // ---------------------------------------------------------------- settings

  app.get('/returns/settings', async (req, res) => {
    try {
      res.json(await loadSettings(req));
    } catch (error) {
      fail(res, error);
    }
  });

  app.put('/returns/settings', async (req, res) => {
    try {
      const days = Number(req.body?.return_window_days);
      if (!Number.isInteger(days) || days < 0 || days > 36500) throw userError('Return window must be a whole number of days');
      const { data, error } = await inv(req, 'rma_settings')
        .upsert({ tenant_id: req.tenantId, return_window_days: days, updated_at: new Date().toISOString() }, { onConflict: 'tenant_id' })
        .select('return_window_days, updated_at').single();
      if (error) throw error;
      res.json(data);
    } catch (error) {
      fail(res, error);
    }
  });

  // ---------------------------------------------------------------- rules (disposition and fee)

  const registerRules = (path, table, columns, normalise) => {
    app.get(path, async (req, res) => {
      try {
        res.json(await loadRules(req, table, columns));
      } catch (error) {
        fail(res, error);
      }
    });

    app.post(path, async (req, res) => {
      try {
        const row = normalise(req.body || {});
        optionalId(row.category_id, 'category');
        const { data, error } = await inv(req, table).insert({ ...row, tenant_id: req.tenantId }).select(columns).single();
        if (error) throw error;
        res.status(201).json(data);
      } catch (error) {
        fail(res, error);
      }
    });

    app.put(`${path}/:id`, async (req, res) => {
      try {
        checkId(req.params.id);
        const row = normalise(req.body || {});
        optionalId(row.category_id, 'category');
        const { data, error } = await inv(req, table).update({ ...row, updated_at: new Date().toISOString() })
          .eq('id', req.params.id).eq('tenant_id', req.tenantId).select(columns).maybeSingle();
        if (error) throw error;
        if (!data) throw notFound();
        res.json(data);
      } catch (error) {
        fail(res, error);
      }
    });

    app.delete(`${path}/:id`, async (req, res) => {
      try {
        checkId(req.params.id);
        const { data, error } = await inv(req, table).delete().eq('id', req.params.id).eq('tenant_id', req.tenantId).select('id');
        if (error) throw error;
        if (!data?.length) throw notFound();
        res.status(204).end();
      } catch (error) {
        fail(res, error);
      }
    });
  };

  registerRules('/returns/disposition-rules', 'rma_disposition_rules', DISPOSITION_RULE_COLUMNS, normaliseDispositionRule);
  registerRules('/returns/fee-rules', 'rma_fee_rules', FEE_RULE_COLUMNS, normaliseFeeRule);

  // ---------------------------------------------------------------- analytics

  const pageAll = async (build) => {
    const rows = [];
    for (let from = 0; from < MAX_ANALYTICS_ROWS; from += PAGE) {
      const { data, error } = await build().range(from, from + PAGE - 1);
      if (error) throw error;
      rows.push(...(data || []));
      if (!data || data.length < PAGE) return { rows, truncated: false };
    }
    return { rows, truncated: true };
  };

  const analyticsRange = (query) => {
    const to = readDate(query.to, 'To date') || todayUtc();
    const fallbackFrom = new Date(Date.parse(`${to}T00:00:00Z`) - DEFAULT_ANALYTICS_DAYS * 86400000).toISOString().slice(0, 10);
    const from = readDate(query.from, 'From date') || fallbackFrom;
    if (from > to) throw userError('From date must be on or before to date');
    if (daysBetween(from, to) > MAX_ANALYTICS_DAYS) throw userError('Choose a period of at most 10 years');
    return { from, to };
  };

  // Counts and value (price x qty returned) by reason, item, supplier and month, plus top return-rate items.
  // Sold quantity = stock that left on an invoice (inventory.movements with invoice_id and a negative change) in the period.
  app.get('/returns/analytics', async (req, res) => {
    try {
      const { from, to } = analyticsRange(req.query);
      const top = req.query.top == null ? 10 : Number(req.query.top);
      if (!Number.isInteger(top) || top < 1 || top > 500) throw userError('Top must be a whole number from 1 to 500');
      const toExclusive = new Date(Date.parse(`${to}T00:00:00Z`) + 86400000).toISOString();

      const [returnedPage, soldPage] = await Promise.all([
        pageAll(() => inv(req, 'rma_lines')
          .select('id, item_id, reason, qty_returned, unit_price, rmas!inner(received_on, status)')
          .eq('tenant_id', req.tenantId)
          .gte('rmas.received_on', from).lte('rmas.received_on', to).neq('rmas.status', 'cancelled')
          .order('id')),
        pageAll(() => inv(req, 'movements').select('id, item_id, change')
          .eq('tenant_id', req.tenantId).lt('change', 0).not('invoice_id', 'is', null)
          .gte('created_at', `${from}T00:00:00Z`).lt('created_at', toExclusive)
          .order('id'))
      ]);

      const items = await loadItems(req, returnedPage.rows.map((r) => r.item_id));
      const returned = returnedPage.rows.map((r) => ({
        reason: r.reason,
        item_id: r.item_id,
        supplier_id: items.get(r.item_id)?.vendor_id ?? null,
        date: r.rmas?.received_on,
        qty: r.qty_returned,
        value: Math.round(Number(r.unit_price) * r.qty_returned * 100) / 100
      }));
      const sold = soldPage.rows.map((m) => ({ item_id: m.item_id, qty: -Number(m.change) }));
      const result = returnAnalytics({ returned, sold, top });

      const vendorIds = [...new Set(returned.map((r) => r.supplier_id).filter(Boolean))];
      const vendors = new Map();
      await Promise.all(chunks(vendorIds, IN_CHUNK).map(async (part) => {
        const { data, error } = await req.db.schema('accounting').from('vendors').select('id, name')
          .eq('tenant_id', req.tenantId).in('id', part);
        if (error) throw error;
        (data || []).forEach((v) => vendors.set(v.id, v.name));
      }));
      const itemName = (id) => items.get(id)?.name ?? null;

      res.json({
        from,
        to,
        ...result,
        by_item: result.by_item.map((r) => ({ ...r, name: itemName(r.key) })),
        by_supplier: result.by_supplier.map((r) => ({ ...r, name: r.key ? vendors.get(r.key) ?? null : null })),
        top_return_rate: result.top_return_rate.map((r) => ({ ...r, name: itemName(r.item_id) })),
        truncated: returnedPage.truncated || soldPage.truncated
      });
    } catch (error) {
      fail(res, error);
    }
  });

  // ---------------------------------------------------------------- RMAs

  app.get('/returns', async (req, res) => {
    try {
      let query = inv(req, 'rmas').select(RMA_COLUMNS).eq('tenant_id', req.tenantId);
      if (req.query.status) {
        if (!STATUSES.includes(req.query.status)) throw userError(`Status must be one of: ${STATUSES.join(', ')}`);
        query = query.eq('status', req.query.status);
      }
      const from = readDate(req.query.from, 'From date');
      const to = readDate(req.query.to, 'To date');
      if (from) query = query.gte('received_on', from);
      if (to) query = query.lte('received_on', to);
      const { data, error } = await query.order('received_on', { ascending: false }).order('created_at', { ascending: false }).limit(MAX_LIST);
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      fail(res, error);
    }
  });

  app.post('/returns', async (req, res) => {
    try {
      const body = req.body || {};
      const header = rmaRow(body);
      if (!Array.isArray(body.lines) || body.lines.length === 0) throw userError('Add at least one line');
      if (body.lines.length > MAX_LINES) throw userError(`A return can have at most ${MAX_LINES} lines`);
      const lines = body.lines.map(lineRow);
      const items = await loadItems(req, lines.map((l) => l.item_id), 'id, name');
      const unknown = lines.findIndex((l) => l.item_id && !items.has(l.item_id));
      if (unknown >= 0) throw userError(`Line ${unknown + 1}: item not found`);

      const { data: rma, error } = await inv(req, 'rmas').insert({ ...header, tenant_id: req.tenantId }).select(RMA_COLUMNS).single();
      if (error) throw error;
      const rows = lines.map((l) => ({ ...l, description: l.description || items.get(l.item_id).name, tenant_id: req.tenantId, rma_id: rma.id }));
      const { data: saved, error: lineError } = await inv(req, 'rma_lines').insert(rows).select(LINE_COLUMNS);
      if (lineError) {
        // No transaction across two inserts: remove the header so a half-made RMA is not left behind.
        await inv(req, 'rmas').delete().eq('id', rma.id).eq('tenant_id', req.tenantId);
        throw lineError;
      }
      res.status(201).json({ ...rma, lines: saved || [], proposals: [] });
    } catch (error) {
      fail(res, error);
    }
  });

  app.get('/returns/:id', async (req, res) => {
    try {
      const rma = await loadRma(req, req.params.id);
      const [lines, proposals] = await Promise.all([
        loadLines(req, rma.id),
        inv(req, 'rma_refund_proposals').select(PROPOSAL_COLUMNS).eq('rma_id', rma.id).eq('tenant_id', req.tenantId)
          .order('created_at', { ascending: false }).limit(50)
          .then(({ data, error }) => {
            if (error) throw error;
            return data || [];
          })
      ]);
      res.json({ ...rma, lines, proposals });
    } catch (error) {
      fail(res, error);
    }
  });

  app.post('/returns/:id/cancel', async (req, res) => {
    try {
      const rma = await loadRma(req, req.params.id);
      if (!EDITABLE.includes(rma.status)) throw conflict(`This return is ${rma.status} and cannot be cancelled`);
      const lines = await loadLines(req, rma.id);
      if (lines.some((l) => l.applied_at)) throw conflict('Stock has already been moved for this return; it cannot be cancelled');
      await supersedeOpenProposals(req, rma.id);
      await setRmaStatus(req, rma.id, 'cancelled');
      res.json({ ...rma, status: 'cancelled' });
    } catch (error) {
      fail(res, error);
    }
  });

  // ---------------------------------------------------------------- inspection

  // Grade one line. The disposition comes from the company's rules (condition x days since sale x category),
  // unless the inspector names one; then it is kept and marked as overridden.
  app.put('/returns/:id/lines/:lineId/inspect', async (req, res) => {
    try {
      const body = req.body || {};
      const rma = await loadRma(req, req.params.id);
      checkId(req.params.lineId);
      if (!EDITABLE.includes(rma.status)) throw conflict(`This return is ${rma.status}; inspection is closed`);
      const condition = checkCondition(body.condition);
      if (body.disposition != null && !DISPOSITIONS.includes(body.disposition)) {
        throw userError(`Disposition must be one of: ${DISPOSITIONS.join(', ')}`);
      }

      const lines = await loadLines(req, rma.id);
      const line = lines.find((l) => l.id === req.params.lineId);
      if (!line) throw notFound();
      if (line.applied_at) throw conflict('Stock has already been moved for this line; it cannot be inspected again');

      const [rules, items] = await Promise.all([
        loadRules(req, 'rma_disposition_rules', DISPOSITION_RULE_COLUMNS),
        loadItems(req, [line.item_id])
      ]);
      const days = daysBetween(rma.sold_on, rma.received_on);
      const decided = chooseDisposition({ condition, days, category_id: items.get(line.item_id)?.category_id ?? null }, rules);
      const overridden = body.disposition != null && body.disposition !== decided.disposition;

      const { data, error } = await inv(req, 'rma_lines').update({
        condition,
        missing_parts_deduction: readMoney(body.missing_parts_deduction, 'Missing parts deduction'),
        disposition: overridden ? body.disposition : decided.disposition,
        disposition_rule_id: overridden ? null : decided.rule_id,
        disposition_overridden: overridden,
        inspection_notes: optionalText(body.notes, 'Inspection notes', 2000),
        inspected_at: new Date().toISOString()
      }).eq('id', line.id).eq('tenant_id', req.tenantId).is('applied_at', null).select(LINE_COLUMNS).maybeSingle();
      if (error) throw error;
      if (!data) throw conflict('This line changed while you were inspecting it; reload and try again');

      // Any earlier refund proposal no longer matches the inspection.
      await supersedeOpenProposals(req, rma.id);
      const allInspected = lines.every((l) => (l.id === line.id ? true : Boolean(l.condition)));
      const status = allInspected ? 'inspected' : 'open';
      if (status !== rma.status) await setRmaStatus(req, rma.id, status);
      res.json({ line: data, days_since_sale: days, suggested_disposition: decided.disposition, rma_status: status });
    } catch (error) {
      fail(res, error);
    }
  });

  // ---------------------------------------------------------------- refund proposal

  app.post('/returns/:id/refund-proposal', async (req, res) => {
    try {
      const rma = await loadRma(req, req.params.id);
      if (!['inspected', 'proposed'].includes(rma.status)) throw conflict('Inspect every line before proposing a refund');
      const [lines, settings, feeRules] = await Promise.all([
        loadLines(req, rma.id),
        loadSettings(req),
        loadRules(req, 'rma_fee_rules', FEE_RULE_COLUMNS)
      ]);
      const items = await loadItems(req, lines.map((l) => l.item_id));
      const proposal = proposeRefund({
        lines: lines.map((l) => ({
          ...l,
          unit_price: Number(l.unit_price),
          amount_paid: Number(l.amount_paid),
          already_refunded: Number(l.already_refunded),
          missing_parts_deduction: Number(l.missing_parts_deduction),
          sold_on: rma.sold_on,
          category_id: items.get(l.item_id)?.category_id ?? null
        })),
        settings,
        feeRules,
        receivedOn: rma.received_on
      });

      await supersedeOpenProposals(req, rma.id);
      const { data, error } = await inv(req, 'rma_refund_proposals').insert({
        tenant_id: req.tenantId,
        rma_id: rma.id,
        lines: proposal.lines,
        warnings: proposal.warnings,
        total_gross: proposal.total_gross,
        total_fees: proposal.total_fees,
        total_deductions: proposal.total_deductions,
        total_paid: proposal.total_paid,
        total_refund: proposal.total_refund
      }).select(PROPOSAL_COLUMNS).single();
      if (error) throw error;
      if (rma.status !== 'proposed') await setRmaStatus(req, rma.id, 'proposed');
      res.status(201).json({ ...data, return_window_days: proposal.return_window_days });
    } catch (error) {
      fail(res, error);
    }
  });

  const decideProposal = (decision) => async (req, res) => {
    try {
      const body = req.body || {};
      const rma = await loadRma(req, req.params.id);
      checkId(req.params.proposalId);
      const { data: proposal, error: readError } = await inv(req, 'rma_refund_proposals').select(PROPOSAL_COLUMNS)
        .eq('id', req.params.proposalId).eq('rma_id', rma.id).eq('tenant_id', req.tenantId).maybeSingle();
      if (readError) throw readError;
      if (!proposal) throw notFound();
      if (proposal.status !== 'proposed') throw conflict(`This proposal is already ${proposal.status}`);

      const change = {
        status: decision,
        decision_note: optionalText(body.note, 'Note', 2000),
        decided_at: new Date().toISOString()
      };
      if (decision === 'approved') {
        const approved = readMoney(body.approved_total, 'Approved amount', Number(proposal.total_refund));
        if (approved > Number(proposal.total_paid)) throw userError(`The refund cannot be more than ${proposal.total_paid} paid`);
        change.approved_total = approved;
      }
      const { data, error } = await inv(req, 'rma_refund_proposals').update(change)
        .eq('id', proposal.id).eq('tenant_id', req.tenantId).eq('status', 'proposed').select(PROPOSAL_COLUMNS).maybeSingle();
      if (error) throw error;
      if (!data) throw conflict('This proposal was changed by someone else; reload and try again');
      await setRmaStatus(req, rma.id, decision === 'approved' ? 'approved' : 'inspected');
      res.json(data);
    } catch (error) {
      fail(res, error);
    }
  };

  // Approval records the decision only. Paying the refund / raising the credit note stays in Accounting or the shop.
  app.post('/returns/:id/refund-proposals/:proposalId/approve', decideProposal('approved'));
  app.post('/returns/:id/refund-proposals/:proposalId/reject', decideProposal('rejected'));

  // ---------------------------------------------------------------- apply disposition (explicit stock movement)

  // Put a restock line back on the shelf through inventory.adjust_stock. Needs confirm: true, runs once per line,
  // and only for manual returns (sales-order and shop returns restock through their own flows).
  app.post('/returns/:id/lines/:lineId/apply-disposition', async (req, res) => {
    try {
      const body = req.body || {};
      if (body.confirm !== true) throw userError('Send confirm: true to move stock for this line');
      const rma = await loadRma(req, req.params.id);
      checkId(req.params.lineId);
      if (rma.status === 'cancelled') throw conflict('This return is cancelled');
      if (!APPLY_SOURCES.includes(rma.source_type)) {
        throw conflict('This return came from another module, which restocks it there; nothing was moved');
      }
      const locationId = optionalId(body.location_id, 'place');
      const line = (await loadLines(req, rma.id)).find((l) => l.id === req.params.lineId);
      if (!line) throw notFound();
      if (!line.disposition) throw conflict('Inspect this line first');
      if (!RESTOCK.includes(line.disposition)) {
        throw conflict(`Disposition ${line.disposition} does not put stock back; nothing to apply`);
      }
      if (!line.item_id) throw conflict('This line has no stock item');
      if (line.applied_at) throw conflict('Stock was already moved for this line');

      // Claim the line first so two clicks cannot move stock twice; release it if the stock move fails.
      const { data: claimed, error: claimError } = await inv(req, 'rma_lines').update({
        applied_at: new Date().toISOString(), applied_location_id: locationId
      }).eq('id', line.id).eq('tenant_id', req.tenantId).is('applied_at', null).select('id').maybeSingle();
      if (claimError) throw claimError;
      if (!claimed) throw conflict('Stock was already moved for this line');

      const label = line.disposition === 'restock_open_box' ? 'open box' : 'as new';
      const { data, error } = await req.db.schema('inventory').rpc('adjust_stock', {
        p_tenant: req.tenantId,
        p_item: line.item_id,
        p_change: line.qty_returned,
        p_reason: `Return ${rma.number}: restock ${label}`,
        p_unit_cost: null,
        p_opening: false,
        p_location: locationId
      });
      if (error) {
        await inv(req, 'rma_lines').update({ applied_at: null, applied_by: null, applied_location_id: null })
          .eq('id', line.id).eq('tenant_id', req.tenantId);
        throw error;
      }
      res.json({ line_id: line.id, moved_qty: line.qty_returned, disposition: line.disposition, item: data });
    } catch (error) {
      fail(res, error);
    }
  });
};
