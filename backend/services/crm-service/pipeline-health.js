// Pipeline health scoring: a deterministic report over existing crm.deals/stages/deal_history/
// activities, plus an optional point-in-time snapshot (crm.pipeline_health_snapshots, migration
// 6377). No new read policy is needed for the live report: it only reads rows the signed-in user
// could already read through each table's own RLS. See pipeline-health-calc.js for the rules and
// their documented limitations.
const { lastActivityTouch, hasOpenActivity, closeDatePushCount, pipelineHealthReport } = require('./pipeline-health-calc');

const PAGE = 1000;
const MAX_ROWS = 50000;

const httpError = (status, message) => Object.assign(new Error(message), { status });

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

module.exports = function register(app, { sendError }) {
  const crm = (req) => req.db.schema('crm');

  const route = (handler) => async (req, res) => {
    try {
      await handler(req, res);
    } catch (error) {
      sendError(res, error);
    }
  };

  // Every open deal, with the stage fields the calc needs and nothing else.
  const loadOpenDeals = (req) => fetchAll(() => crm(req).from('deals')
    .select('id, title, value, stage_id, created_at, stage_changed_at, expected_close, stage:stages!inner(name, kind, rot_days)')
    .eq('tenant_id', req.tenantId)
    .eq('stage.kind', 'open')
    .order('id'));

  const loadHistoryByDeal = async (req, dealIds) => {
    if (!dealIds.length) return new Map();
    const rows = await fetchAll(() => crm(req).from('deal_history')
      .select('deal_id, from_close, to_close, changed_at')
      .eq('tenant_id', req.tenantId)
      .in('deal_id', dealIds)
      .order('changed_at', { ascending: true }));
    const byDeal = new Map();
    for (const row of rows) {
      if (!byDeal.has(row.deal_id)) byDeal.set(row.deal_id, []);
      byDeal.get(row.deal_id).push(row);
    }
    return byDeal;
  };

  const loadActivitiesByDeal = async (req, dealIds) => {
    if (!dealIds.length) return new Map();
    const rows = await fetchAll(() => crm(req).from('activities')
      .select('deal_id, done_at, created_at, automation_id')
      .eq('tenant_id', req.tenantId)
      .in('deal_id', dealIds)
      .order('id'));
    const byDeal = new Map();
    for (const row of rows) {
      if (!byDeal.has(row.deal_id)) byDeal.set(row.deal_id, []);
      byDeal.get(row.deal_id).push(row);
    }
    return byDeal;
  };

  const buildReport = async (req, options) => {
    const openDeals = await loadOpenDeals(req);
    const dealIds = openDeals.map((deal) => deal.id);
    const [historyByDeal, activitiesByDeal] = await Promise.all([
      loadHistoryByDeal(req, dealIds),
      loadActivitiesByDeal(req, dealIds)
    ]);

    const deals = openDeals.map((deal) => {
      const activities = activitiesByDeal.get(deal.id) || [];
      const history = historyByDeal.get(deal.id) || [];
      return {
        id: deal.id,
        title: deal.title,
        value: deal.value,
        stage_id: deal.stage_id,
        stage_name: deal.stage?.name ?? null,
        rot_days: deal.stage?.rot_days ?? null,
        created_at: deal.created_at,
        stage_changed_at: deal.stage_changed_at,
        expected_close: deal.expected_close,
        last_touch: lastActivityTouch(activities),
        has_open_activity: hasOpenActivity(activities),
        close_date_pushes: closeDatePushCount(history)
      };
    });

    return pipelineHealthReport(deals, options);
  };

  // GET /pipeline-health -> live report, computed fresh every call. Readable by anyone who can
  // already read crm.deals (RLS on deals/stages/deal_history/activities decides that, unchanged).
  app.get('/pipeline-health', route(async (req, res) => {
    res.json(await buildReport(req, {}));
  }));

  // POST /pipeline-health/snapshots -> computes the live report and saves it.
  // crm.save_pipeline_health_snapshot re-checks the caller's role itself (owner/admin/accountant);
  // a viewer gets a 403 from the database, not from this route.
  app.post('/pipeline-health/snapshots', route(async (req, res) => {
    const report = await buildReport(req, {});
    const { data, error } = await crm(req).rpc('save_pipeline_health_snapshot', {
      p_tenant: req.tenantId,
      p_summary: { generated_at: report.generated_at, thresholds: report.thresholds, summary: report.summary },
      p_deal_flags: report.deals
    });
    if (error) throw error;
    res.status(201).json({ id: data, ...report });
  }));

  // GET /pipeline-health/snapshots -> saved snapshots, most recent first.
  app.get('/pipeline-health/snapshots', route(async (req, res) => {
    const rows = await fetchAll(() => crm(req).from('pipeline_health_snapshots')
      .select('id, taken_at, taken_by, summary')
      .eq('tenant_id', req.tenantId)
      .order('taken_at', { ascending: false }));
    res.json(rows);
  }));

  // GET /pipeline-health/snapshots/:id -> one saved snapshot, including its per-deal flags.
  app.get('/pipeline-health/snapshots/:id', route(async (req, res) => {
    const { data, error } = await crm(req).from('pipeline_health_snapshots')
      .select('id, taken_at, taken_by, summary, deal_flags')
      .eq('id', req.params.id)
      .eq('tenant_id', req.tenantId)
      .maybeSingle();
    if (error) throw error;
    if (!data) throw httpError(404, 'Snapshot not found');
    res.json(data);
  }));
};
