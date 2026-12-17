// Win/loss analysis (Sales Pipeline gap register, migration 6376): win rate overall and by
// segment, average sales-cycle length for won vs lost, and the most common lost reasons.
// Reads crm.deals joined to crm.stages (for kind) and crm.companies (for industry) directly —
// no new table or column. crm.deals already has lost_reason (free text; crm.lost_reasons is the
// tenant's own suggestion list for it), created_at and closed_at. Every field this report needs
// was already live.
// RLS already covers this: crm.deals/companies/stages are selectable by every tenant member
// (owner, admin, accountant, viewer are the only roles that exist), so no new policy is added.
// Prefix /reports/win-loss is not used anywhere else in this service.
const { buildWinLossReport } = require('./win-loss-calc');

const PAGE = 1000;
const MAX_ROWS = 50000;
const DEAL_FIELDS = 'id, value, source, owner_id, lost_reason, created_at, closed_at, company:companies(industry), stage:stages(kind)';

const httpError = (status, message) => Object.assign(new Error(message), { status });

// Reads every row for the tenant in pages (PostgREST caps a single read)
const fetchAll = async (build) => {
  const rows = [];
  for (let from = 0; ; from += PAGE) {
    const { data, error } = await build().range(from, from + PAGE - 1);
    if (error) throw error;
    rows.push(...(data || []));
    if (!data || data.length < PAGE) return rows;
    if (rows.length >= MAX_ROWS) throw httpError(422, `More than ${MAX_ROWS} rows; narrow the request`);
  }
};

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const asDate = (value, label) => {
  if (value === undefined || value === '') return null;
  if (typeof value !== 'string' || !DATE.test(value)) throw new Error(`${label} must be a date (YYYY-MM-DD)`);
  return value;
};

module.exports = function register(app, { sendError }) {
  const crm = (req) => req.db.schema('crm');

  const route = (handler) => async (req, res) => {
    try {
      await handler(req, res);
    } catch (error) {
      sendError(res, error);
    }
  };

  // GET /reports/win-loss?from=YYYY-MM-DD&to=YYYY-MM-DD
  // Both bounds filter on closed_at and are optional. Only closed deals (stage kind won/lost) count.
  app.get('/reports/win-loss', route(async (req, res) => {
    const from = asDate(req.query.from, 'from');
    const to = asDate(req.query.to, 'to');
    if (from && to && from > to) throw new Error('from must not be after to');

    const rows = await fetchAll(() => {
      let query = crm(req).from('deals')
        .select(DEAL_FIELDS)
        .eq('tenant_id', req.tenantId)
        .not('closed_at', 'is', null)
        .order('id');
      if (from) query = query.gte('closed_at', from);
      if (to) query = query.lte('closed_at', `${to}T23:59:59.999`);
      return query;
    });

    const deals = rows.map((row) => ({
      value: row.value,
      source: row.source,
      owner_id: row.owner_id,
      lost_reason: row.lost_reason,
      created_at: row.created_at,
      closed_at: row.closed_at,
      industry: row.company?.industry ?? null,
      stage_kind: row.stage?.kind ?? null
    }));

    res.json({ from: from || null, to: to || null, ...buildWinLossReport(deals) });
  }));
};
