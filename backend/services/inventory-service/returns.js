// Customer returns (RMAs) on top of the LIVE inventory.rmas / inventory.rma_lines tables.
// The RMA life cycle and every stock movement go through the existing database functions:
//   inventory.rma_create -> rma_decide (authorise / reject / cancel) -> rma_receive -> rma_dispose -> closed
// (rma_dispose restocks or refurbishes through inventory.adjust_stock, so there is one stock path).
// This module adds, from migration 6310: inspection grading with a rule-based disposition suggestion,
// restocking-fee rules, refund proposals a manager approves, return-window settings and return-reason analytics.
// The live RMA tables are SELECT-only for signed-in users; this module never writes them directly.
// Nothing here moves money. The rules are in ./returns-calc.js.
const {
  DISPOSITIONS,
  DEFAULT_WINDOW_DAYS,
  checkCondition,
  checkReason,
  chooseDisposition,
  normaliseDispositionRule,
  normaliseFeeRule,
  proposeRefund,
  returnAnalytics,
  parseDate,
  daysBetween
} = require('./returns-calc');
const { sendPlanError } = require('./warehouse-route-errors');

const MAX_LINES = 100; // inventory.rma_create accepts up to 100 lines
const MAX_RULES = 1000;
const PAGE = 1000;
const MAX_ANALYTICS_ROWS = 50000;
const MAX_ANALYTICS_DAYS = 3660;
const DEFAULT_ANALYTICS_DAYS = 90;
const IN_CHUNK = 300;
const MONEY_MAX = 1e12;
const LIVE_STATUSES = ['requested', 'authorised', 'received', 'closed', 'rejected', 'cancelled'];
const DECISIONS = ['authorise', 'reject', 'cancel'];

const RMA_COLUMNS = 'id, number, customer_id, invoice_id, order_id, reason, status, location_id, decision_note, '
  + 'authorised_by, authorised_at, received_at, closed_at, created_by, created_at';
const LINE_COLUMNS = 'id, rma_id, item_id, description, quantity, received, unit_cost, disposition, disposition_location_id, '
  + 'vendor_id, stock_change, stock_value, movement_id, note, disposed_by, disposed_at, created_at';
const INSPECTION_COLUMNS = 'line_id, rma_id, condition, return_reason, sold_on, unit_price, amount_paid, already_refunded, '
  + 'missing_parts_deduction, suggested_disposition, disposition_rule_id, notes, inspected_by, inspected_at';
const PROPOSAL_COLUMNS = 'id, rma_id, lines, warnings, return_window_days, total_gross, total_fees, total_deductions, total_paid, '
  + 'total_refund, status, approved_total, decision_note, decided_by, decided_at, created_by, created_at';
const DISPOSITION_RULE_COLUMNS = 'id, condition, category_id, min_days, max_days, disposition, priority, created_at, updated_at';
const FEE_RULE_COLUMNS = 'id, condition, category_id, min_days, max_days, fee_pct, priority, created_at, updated_at';

const userError = (message) => Object.assign(new Error(message), { status: 400 });
const notFound = () => Object.assign(new Error('Not found'), { status: 404 });
const conflict = (message) => Object.assign(new Error(message), { status: 409 });

const todayUtc = () => new Date().toISOString().slice(0, 10);
const dateOf = (timestamp) => (timestamp ? new Date(timestamp).toISOString().slice(0, 10) : null);
const rmaLabel = (rma) => `RMA-${rma.number}`;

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
  return Math.round(n * 10000) / 10000;
};

const chunks = (list, size) => Array.from({ length: Math.ceil(list.length / size) }, (_, i) => list.slice(i * size, (i + 1) * size));

module.exports = function register(app, { sendError, UUID }) {
  const fail = (res, error) => sendPlanError(res, sendError, error);
  const schema = (req) => req.db.schema('inventory');
  const inv = (req, table) => schema(req).from(table);
  const rpc = async (req, name, args) => {
    const { data, error } = await schema(req).rpc(name, { p_tenant: req.tenantId, ...args });
    if (error) throw error;
    return data;
  };
  const optionalId = (value, label) => {
    if (value == null || value === '') return null;
    if (typeof value !== 'string' || !UUID.test(value)) throw userError(`Choose a valid ${label}`);
    return value;
  };
  const checkId = (id) => {
    if (!UUID.test(id || '')) throw notFound();
  };
  const handle = (fn) => async (req, res) => {
    try {
      await fn(req, res);
    } catch (error) {
      fail(res, error);
    }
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

  // Live tables: read-only for signed-in users, row access by tenant
  const loadRma = async (req, id) => {
    checkId(id);
    const { data, error } = await inv(req, 'rmas').select(RMA_COLUMNS).eq('id', id).eq('tenant_id', req.tenantId).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound();
    return data;
  };

  const loadLines = async (req, rmaId) => {
    const { data, error } = await inv(req, 'rma_lines').select(LINE_COLUMNS)
      .eq('rma_id', rmaId).eq('tenant_id', req.tenantId).order('created_at').order('id').limit(MAX_LINES);
    if (error) throw error;
    return data || [];
  };

  const loadInspections = async (req, rmaId) => {
    const { data, error } = await inv(req, 'rma_line_inspections').select(INSPECTION_COLUMNS)
      .eq('rma_id', rmaId).eq('tenant_id', req.tenantId).limit(MAX_LINES);
    if (error) throw error;
    return new Map((data || []).map((row) => [row.line_id, row]));
  };

  const loadProposals = async (req, rmaId) => {
    const { data, error } = await inv(req, 'rma_refund_proposals').select(PROPOSAL_COLUMNS)
      .eq('rma_id', rmaId).eq('tenant_id', req.tenantId).order('created_at', { ascending: false }).limit(50);
    if (error) throw error;
    return data || [];
  };

  const loadItems = async (req, ids, columns = 'id, name, price, category_id, vendor_id') => {
    const unique = [...new Set(ids.filter(Boolean))];
    const results = await Promise.all(chunks(unique, IN_CHUNK).map(async (part) => {
      const { data, error } = await inv(req, 'items').select(columns).eq('tenant_id', req.tenantId).in('id', part);
      if (error) throw error;
      return data || [];
    }));
    return new Map(results.flat().map((item) => [item.id, item]));
  };

  // Sale date for the return window: the linked invoice, else the linked sales order, else the day the RMA was raised
  const saleDate = async (req, rma) => {
    if (rma.invoice_id) {
      const { data, error } = await req.db.schema('accounting').from('invoices').select('invoice_date')
        .eq('id', rma.invoice_id).eq('tenant_id', req.tenantId).maybeSingle();
      if (error) throw error;
      if (data?.invoice_date) return data.invoice_date;
    }
    if (rma.order_id) {
      const { data, error } = await req.db.schema('revenue').from('orders').select('order_date')
        .eq('id', rma.order_id).eq('tenant_id', req.tenantId).maybeSingle();
      if (error) throw error;
      if (data?.order_date) return data.order_date;
    }
    return dateOf(rma.created_at);
  };

  const supersedeOpenProposals = async (req, rmaId) => {
    const { error } = await inv(req, 'rma_refund_proposals').update({ status: 'superseded' })
      .eq('rma_id', rmaId).eq('tenant_id', req.tenantId).eq('status', 'proposed');
    if (error) throw error;
  };

  const rmaDetail = async (req, rma) => {
    const [lines, inspections, proposals, settings] = await Promise.all([
      loadLines(req, rma.id), loadInspections(req, rma.id), loadProposals(req, rma.id), loadSettings(req)
    ]);
    const receivedOn = dateOf(rma.received_at) || todayUtc();
    return {
      ...rma,
      label: rmaLabel(rma),
      return_window_days: settings.return_window_days,
      lines: lines.map((line) => {
        const inspection = inspections.get(line.id) || null;
        const days = inspection?.sold_on ? daysBetween(inspection.sold_on, receivedOn) : null;
        return {
          ...line,
          inspection,
          days_since_sale: days,
          outside_window: days == null ? null : days > settings.return_window_days
        };
      }),
      proposals
    };
  };

  // ---------------------------------------------------------------- settings

  app.get('/returns/settings', handle(async (req, res) => {
    res.json(await loadSettings(req));
  }));

  app.put('/returns/settings', handle(async (req, res) => {
    const days = Number(req.body?.return_window_days);
    if (!Number.isInteger(days) || days < 0 || days > 36500) throw userError('Return window must be a whole number of days');
    const { data, error } = await inv(req, 'rma_settings')
      .upsert({ tenant_id: req.tenantId, return_window_days: days, updated_at: new Date().toISOString() }, { onConflict: 'tenant_id' })
      .select('return_window_days, updated_at').single();
    if (error) throw error;
    res.json(data);
  }));

  // ---------------------------------------------------------------- rules (disposition and fee)

  const registerRules = (path, table, columns, normalise) => {
    app.get(path, handle(async (req, res) => {
      res.json(await loadRules(req, table, columns));
    }));

    app.post(path, handle(async (req, res) => {
      const row = normalise(req.body || {});
      optionalId(row.category_id, 'category');
      const { data, error } = await inv(req, table).insert({ ...row, tenant_id: req.tenantId }).select(columns).single();
      if (error) throw error;
      res.status(201).json(data);
    }));

    app.put(`${path}/:id`, handle(async (req, res) => {
      checkId(req.params.id);
      const row = normalise(req.body || {});
      optionalId(row.category_id, 'category');
      const { data, error } = await inv(req, table).update({ ...row, updated_at: new Date().toISOString() })
        .eq('id', req.params.id).eq('tenant_id', req.tenantId).select(columns).maybeSingle();
      if (error) throw error;
      if (!data) throw notFound();
      res.json(data);
    }));

    app.delete(`${path}/:id`, handle(async (req, res) => {
      checkId(req.params.id);
      const { data, error } = await inv(req, table).delete().eq('id', req.params.id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data?.length) throw notFound();
      res.status(204).end();
    }));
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

  // Returns raised in the period (live RMAs, not rejected or cancelled) by reason code, item, supplier and month,
  // plus top return-rate items. Quantity is what came back (or what was asked for, before receipt).
  // Value = quantity x inspected sale price, else the line's unit cost. Lines not yet inspected count as 'not_inspected'.
  // Sold quantity = stock that left on an invoice (inventory.movements with invoice_id and a negative change) in the period.
  app.get('/returns/analytics', handle(async (req, res) => {
    const { from, to } = analyticsRange(req.query);
    const top = req.query.top == null ? 10 : Number(req.query.top);
    if (!Number.isInteger(top) || top < 1 || top > 500) throw userError('Top must be a whole number from 1 to 500');
    const toExclusive = new Date(Date.parse(`${to}T00:00:00Z`) + 86400000).toISOString();

    const [linePage, inspectionPage, soldPage] = await Promise.all([
      pageAll(() => inv(req, 'rma_lines')
        .select('id, item_id, quantity, received, unit_cost, rmas!inner(created_at, status)')
        .eq('tenant_id', req.tenantId)
        .gte('rmas.created_at', `${from}T00:00:00Z`).lt('rmas.created_at', toExclusive)
        .not('rmas.status', 'in', '(rejected,cancelled)')
        .order('id')),
      pageAll(() => inv(req, 'rma_line_inspections').select('line_id, return_reason, unit_price')
        .eq('tenant_id', req.tenantId).order('line_id')),
      pageAll(() => inv(req, 'movements').select('id, item_id, change')
        .eq('tenant_id', req.tenantId).lt('change', 0).not('invoice_id', 'is', null)
        .gte('created_at', `${from}T00:00:00Z`).lt('created_at', toExclusive)
        .order('id'))
    ]);

    const inspections = new Map(inspectionPage.rows.map((row) => [row.line_id, row]));
    const items = await loadItems(req, linePage.rows.map((r) => r.item_id));
    const returned = linePage.rows.map((r) => {
      const inspection = inspections.get(r.id);
      const qty = Number(r.received) > 0 ? Number(r.received) : Number(r.quantity);
      const price = inspection?.unit_price != null ? Number(inspection.unit_price) : Number(r.unit_cost || 0);
      return {
        reason: inspection?.return_reason ?? 'not_inspected',
        item_id: r.item_id,
        supplier_id: items.get(r.item_id)?.vendor_id ?? null,
        date: dateOf(r.rmas?.created_at),
        qty,
        value: Math.round(price * qty * 100) / 100
      };
    });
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
      truncated: linePage.truncated || inspectionPage.truncated || soldPage.truncated
    });
  }));

  // ---------------------------------------------------------------- RMAs (live functions)

  // GET /returns?status= -> inventory.rma_overview (latest 300 RMAs with lines, plus pick lists)
  app.get('/returns', handle(async (req, res) => {
    const status = req.query.status;
    if (status != null && !LIVE_STATUSES.includes(status)) throw userError(`Status must be one of: ${LIVE_STATUSES.join(', ')}`);
    const overview = await rpc(req, 'rma_overview', {});
    const rmas = (overview?.rmas || []).filter((r) => !status || r.status === status);
    res.json({ ...overview, rmas });
  }));

  // POST /returns -> inventory.rma_create
  // body { customer_id, invoice_id?, order_id?, location_id?, reason, lines: [{ item_id, quantity, unit_cost?, description? }] }
  app.post('/returns', handle(async (req, res) => {
    const body = req.body || {};
    if (!Array.isArray(body.lines) || body.lines.length === 0) throw userError('Add at least one line');
    if (body.lines.length > MAX_LINES) throw userError(`A return can have at most ${MAX_LINES} lines`);
    const data = {
      customer_id: optionalId(body.customer_id, 'customer'),
      invoice_id: optionalId(body.invoice_id, 'invoice'),
      order_id: optionalId(body.order_id, 'sales order'),
      location_id: optionalId(body.location_id, 'warehouse'),
      reason: optionalText(body.reason, 'Reason', 300),
      lines: body.lines.map((line, index) => {
        if (!line || typeof line !== 'object') throw userError(`Line ${index + 1} is missing`);
        const quantity = Number(line.quantity);
        if (!Number.isInteger(quantity) || quantity < 1 || quantity > 9999999) {
          throw userError(`Line ${index + 1}: quantity must be a whole number above 0`);
        }
        return {
          item_id: optionalId(line.item_id, 'item'),
          quantity: String(quantity),
          unit_cost: line.unit_cost == null || line.unit_cost === '' ? '' : String(readMoney(line.unit_cost, `Line ${index + 1} unit cost`)),
          description: optionalText(line.description, `Line ${index + 1} description`, 200) || ''
        };
      })
    };
    const created = await rpc(req, 'rma_create', { p_data: data });
    res.status(201).json(await rmaDetail(req, await loadRma(req, created.id)));
  }));

  app.get('/returns/:id', handle(async (req, res) => {
    res.json(await rmaDetail(req, await loadRma(req, req.params.id)));
  }));

  // POST /returns/:id/decide  body { action: 'authorise' | 'reject' | 'cancel', note? } -> inventory.rma_decide
  app.post('/returns/:id/decide', handle(async (req, res) => {
    const body = req.body || {};
    if (!DECISIONS.includes(body.action)) throw userError(`Action must be one of: ${DECISIONS.join(', ')}`);
    const rma = await loadRma(req, req.params.id);
    await rpc(req, 'rma_decide', { p_rma: rma.id, p_action: body.action, p_note: optionalText(body.note, 'Note', 500) });
    res.json(await rmaDetail(req, await loadRma(req, rma.id)));
  }));

  // POST /returns/:id/receive  body { lines: [{ id, received }] } -> inventory.rma_receive
  app.post('/returns/:id/receive', handle(async (req, res) => {
    const lines = req.body?.lines;
    if (!Array.isArray(lines) || lines.length === 0 || lines.length > MAX_LINES) throw userError('Enter what came back on each line');
    const payload = lines.map((line, index) => {
      checkIdOrBad(line?.id, `Line ${index + 1}`);
      const received = Number(line.received);
      if (!Number.isInteger(received) || received < 0 || received > 9999999) {
        throw userError(`Line ${index + 1}: received must be a whole number of 0 or more`);
      }
      return { id: line.id, received: String(received) };
    });
    const rma = await loadRma(req, req.params.id);
    await rpc(req, 'rma_receive', { p_rma: rma.id, p_lines: payload });
    res.json(await rmaDetail(req, await loadRma(req, rma.id)));
  }));

  function checkIdOrBad(id, label) {
    if (typeof id !== 'string' || !UUID.test(id)) throw userError(`${label}: choose a valid line`);
  }

  // ---------------------------------------------------------------- inspection

  // PUT /returns/:id/lines/:lineId/inspect
  // body { condition, return_reason, sold_on?, unit_price?, amount_paid?, already_refunded?, missing_parts_deduction?, notes? }
  // Grades a received line and stores the rule-based disposition suggestion (condition x days since sale x category).
  // The goods must be received and the line not yet disposed of; the database guard checks both again.
  app.put('/returns/:id/lines/:lineId/inspect', handle(async (req, res) => {
    const body = req.body || {};
    const rma = await loadRma(req, req.params.id);
    checkId(req.params.lineId);
    if (rma.status !== 'received') throw conflict('Receive the goods before inspecting them');
    const condition = checkCondition(body.condition);
    const returnReason = checkReason(body.return_reason);

    const line = (await loadLines(req, rma.id)).find((l) => l.id === req.params.lineId);
    if (!line) throw notFound();
    if (line.disposition) throw conflict('This line has already been dealt with');

    const [rules, items, inspections] = await Promise.all([
      loadRules(req, 'rma_disposition_rules', DISPOSITION_RULE_COLUMNS),
      loadItems(req, [line.item_id]),
      loadInspections(req, rma.id)
    ]);
    const previous = inspections.get(line.id);
    const soldOn = readDate(body.sold_on, 'Sale date') || previous?.sold_on || await saleDate(req, rma);
    const receivedOn = dateOf(rma.received_at) || todayUtc();
    if (soldOn > receivedOn) throw userError('Sale date cannot be after the goods came back');
    const days = daysBetween(soldOn, receivedOn);
    const item = items.get(line.item_id);
    const decided = chooseDisposition({ condition, days, category_id: item?.category_id ?? null }, rules);

    const row = {
      line_id: line.id,
      tenant_id: req.tenantId,
      rma_id: rma.id,
      condition,
      return_reason: returnReason,
      sold_on: soldOn,
      unit_price: readMoney(body.unit_price, 'Unit price', previous?.unit_price ?? (item?.price != null ? Number(item.price) : null)),
      amount_paid: readMoney(body.amount_paid, 'Amount paid', previous?.amount_paid ?? null),
      already_refunded: readMoney(body.already_refunded, 'Already refunded', previous?.already_refunded ?? 0),
      missing_parts_deduction: readMoney(body.missing_parts_deduction, 'Missing parts deduction', 0),
      suggested_disposition: decided.disposition,
      disposition_rule_id: decided.rule_id,
      notes: optionalText(body.notes, 'Inspection notes', 2000)
    };
    const { data, error } = await inv(req, 'rma_line_inspections').upsert(row, { onConflict: 'line_id' })
      .select(INSPECTION_COLUMNS).single();
    if (error) throw error;

    // Any earlier refund proposal no longer matches the inspection
    await supersedeOpenProposals(req, rma.id);
    res.json({ line_id: line.id, inspection: data, days_since_sale: days, suggested_disposition: decided.disposition });
  }));

  // ---------------------------------------------------------------- disposal (live stock path)

  // POST /returns/:id/dispose  body { lines: [{ id, disposition?, location_id?, vendor_id?, note? }] }
  // A line without a disposition takes its inspection's suggestion. Runs inventory.rma_dispose, which restocks or
  // refurbishes through inventory.adjust_stock and closes the RMA once every line is done.
  app.post('/returns/:id/dispose', handle(async (req, res) => {
    const lines = req.body?.lines;
    if (!Array.isArray(lines) || lines.length === 0 || lines.length > MAX_LINES) throw userError('Choose what to do with each line');
    const rma = await loadRma(req, req.params.id);
    const inspections = await loadInspections(req, rma.id);
    const payload = lines.map((line, index) => {
      checkIdOrBad(line?.id, `Line ${index + 1}`);
      const disposition = line.disposition == null || line.disposition === ''
        ? inspections.get(line.id)?.suggested_disposition
        : line.disposition;
      if (!DISPOSITIONS.includes(disposition)) {
        throw userError(`Line ${index + 1}: choose ${DISPOSITIONS.join(', ')} (or inspect it first to use the suggestion)`);
      }
      const out = { id: line.id, disposition };
      const locationId = optionalId(line.location_id, 'warehouse');
      const vendorId = optionalId(line.vendor_id, 'supplier');
      const note = optionalText(line.note, `Line ${index + 1} note`, 300);
      if (locationId) out.location_id = locationId;
      if (vendorId) out.vendor_id = vendorId;
      if (note) out.note = note;
      return out;
    });
    const result = await rpc(req, 'rma_dispose', { p_rma: rma.id, p_lines: payload });
    const followed = payload.map((p) => ({
      id: p.id,
      suggested: inspections.get(p.id)?.suggested_disposition ?? null,
      followed_suggestion: inspections.has(p.id) ? inspections.get(p.id).suggested_disposition === p.disposition : null
    }));
    res.json({ ...result, suggestions: followed });
  }));

  // ---------------------------------------------------------------- refund proposal

  app.post('/returns/:id/refund-proposal', handle(async (req, res) => {
    const rma = await loadRma(req, req.params.id);
    if (!['received', 'closed'].includes(rma.status)) throw conflict('Receive the goods before proposing a refund');
    const [lines, inspections, settings, feeRules] = await Promise.all([
      loadLines(req, rma.id),
      loadInspections(req, rma.id),
      loadSettings(req),
      loadRules(req, 'rma_fee_rules', FEE_RULE_COLUMNS)
    ]);
    const missing = lines.filter((l) => Number(l.received) > 0 && !inspections.has(l.id));
    if (missing.length) throw conflict(`Inspect every received line first (${missing.length} left)`);
    const noPrice = lines.filter((l) => Number(l.received) > 0 && inspections.get(l.id).unit_price == null);
    if (noPrice.length) throw conflict('Enter the sale price on every inspected line');
    const items = await loadItems(req, lines.map((l) => l.item_id));
    const proposal = proposeRefund({
      lines: lines.map((l) => {
        const inspection = inspections.get(l.id);
        return {
          id: l.id,
          item_id: l.item_id,
          received: Number(l.received),
          condition: inspection?.condition ?? null,
          reason: inspection?.return_reason ?? null,
          unit_price: inspection ? Number(inspection.unit_price) : 0,
          amount_paid: inspection?.amount_paid == null ? null : Number(inspection.amount_paid),
          already_refunded: Number(inspection?.already_refunded ?? 0),
          missing_parts_deduction: Number(inspection?.missing_parts_deduction ?? 0),
          sold_on: inspection?.sold_on ?? dateOf(rma.created_at),
          category_id: items.get(l.item_id)?.category_id ?? null
        };
      }),
      settings,
      feeRules,
      receivedOn: dateOf(rma.received_at) || todayUtc()
    });

    await supersedeOpenProposals(req, rma.id);
    const { data, error } = await inv(req, 'rma_refund_proposals').insert({
      tenant_id: req.tenantId,
      rma_id: rma.id,
      lines: proposal.lines,
      warnings: proposal.warnings,
      return_window_days: proposal.return_window_days,
      total_gross: proposal.total_gross,
      total_fees: proposal.total_fees,
      total_deductions: proposal.total_deductions,
      total_paid: proposal.total_paid,
      total_refund: proposal.total_refund
    }).select(PROPOSAL_COLUMNS).single();
    if (error) throw error;
    res.status(201).json(data);
  }));

  // Approve / reject: owners and admins only (enforced by the database guard). Records the decision only;
  // paying the refund or raising the credit note stays in Accounting.
  const decideProposal = (decision) => handle(async (req, res) => {
    const body = req.body || {};
    const rma = await loadRma(req, req.params.id);
    checkId(req.params.proposalId);
    const { data: proposal, error: readError } = await inv(req, 'rma_refund_proposals').select(PROPOSAL_COLUMNS)
      .eq('id', req.params.proposalId).eq('rma_id', rma.id).eq('tenant_id', req.tenantId).maybeSingle();
    if (readError) throw readError;
    if (!proposal) throw notFound();
    if (proposal.status !== 'proposed') throw conflict(`This proposal is already ${proposal.status}`);

    const change = { status: decision, decision_note: optionalText(body.note, 'Note', 2000) };
    if (decision === 'approved') {
      const approved = readMoney(body.approved_total, 'Approved amount', Number(proposal.total_refund));
      if (approved > Number(proposal.total_paid)) throw userError(`The refund cannot be more than ${proposal.total_paid} paid`);
      change.approved_total = Math.round(approved * 100) / 100;
    }
    const { data, error } = await inv(req, 'rma_refund_proposals').update(change)
      .eq('id', proposal.id).eq('tenant_id', req.tenantId).eq('status', 'proposed').select(PROPOSAL_COLUMNS).maybeSingle();
    if (error) throw error;
    if (!data) throw conflict('This proposal was changed by someone else; reload and try again');
    res.json(data);
  });

  app.post('/returns/:id/refund-proposals/:proposalId/approve', decideProposal('approved'));
  app.post('/returns/:id/refund-proposals/:proposalId/reject', decideProposal('rejected'));
};
