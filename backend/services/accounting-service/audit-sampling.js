// Audit engagements, checklists and audit sampling routes. Sampling and evaluation rules live in
// ./audit-sampling-calc.js; this file validates input, reads populations and stores the results.
// SOX control testing samples stay in ./sox-controls.js; a checklist step can point at a SOX control.
const crypto = require('crypto');
const {
  AUDIT_TEMPLATES,
  METHODS,
  attributeSampleSize,
  musSampleSize,
  drawSample,
  evaluateAttribute,
  evaluateMus,
  evaluateSampleRun,
} = require('./audit-sampling-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const SOURCES = ['journal_entries', 'invoices', 'bills', 'payments'];
const ENGAGEMENT_STATUSES = ['planning', 'fieldwork', 'review', 'closed'];
const STEP_STATUSES = ['open', 'in_progress', 'done', 'not_applicable'];
const TEST_TYPES = ['attribute', 'monetary'];
const PAGE = 1000;
const MAX_SOURCE_ROWS = 50000;
const MAX_SAMPLE_ITEMS = 5000;

module.exports = function registerAuditSampling(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('compliance');
  const engagements = (req) => schema(req).from('audit_engagements');
  const steps = (req) => schema(req).from('audit_engagement_steps');
  const samples = (req) => schema(req).from('audit_samples');
  const sampleItems = (req) => schema(req).from('audit_sample_items');
  const engagementTemplates = (req) => schema(req).from('audit_engagement_templates');
  const ledger = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (what) => Object.assign(new Error(`${what} not found`), { status: 404 });

  // Calc errors are plain Errors with our own wording: they reach people as 400s.
  const calc = (fn) => {
    try {
      return fn();
    } catch (error) {
      throw badRequest(error.message);
    }
  };

  const requireId = (value, what) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${what} id`);
    return value;
  };

  const optionalNumber = (value, name) => {
    if (value === undefined || value === null || value === '') return undefined;
    const number = Number(value);
    if (!Number.isFinite(number)) throw badRequest(`${name} must be a number`);
    return number;
  };

  const optionalMoney = (value, name) => {
    const number = optionalNumber(value, name);
    if (number !== undefined && number < 0) throw badRequest(`${name} must be zero or more`);
    return number === undefined ? null : number;
  };

  const optionalInteger = (value, name) => {
    const number = optionalNumber(value, name);
    if (number !== undefined && (!Number.isInteger(number) || number < 0)) throw badRequest(`${name} must be a whole number, zero or more`);
    return number;
  };

  const optionalDate = (value, name) => {
    if (value === undefined || value === null || value === '') return null;
    if (!DATE.test(value)) throw badRequest(`${name} must be YYYY-MM-DD`);
    return value;
  };

  const text = (value, max = 4000) => (value === undefined || value === null ? null : String(value).trim().slice(0, max) || null);

  const seedFrom = (value) => (value === undefined || value === null || String(value).trim() === ''
    ? String(crypto.randomInt(1, 2 ** 31 - 1))
    : String(value).trim().slice(0, 100));

  // ---- population ----

  const pageThrough = async (buildQuery) => {
    const rows = [];
    for (let from = 0; ; from += PAGE) {
      const { data, error } = await buildQuery().order('id').range(from, from + PAGE - 1);
      if (error) throw error;
      rows.push(...(data || []));
      if (rows.length > MAX_SOURCE_ROWS) throw badRequest(`More than ${MAX_SOURCE_ROWS} records in that range; use a shorter date range`);
      if (!data || data.length < PAGE) return rows;
    }
  };

  // Reads the population from the books. Void invoices and bills and voided payments are left out.
  const loadSource = async (req, source, from, to) => {
    const tenant = req.tenantId;
    if (source === 'journal_entries') {
      const rows = await pageThrough(() => ledger(req).from('journal_entries')
        .select('id, entry_number, entry_date, memo, journal_lines(debit)')
        .eq('tenant_id', tenant).gte('entry_date', from).lte('entry_date', to));
      return rows.map((row) => ({
        id: row.id,
        amount: (row.journal_lines || []).reduce((sum, line) => sum + (Number(line.debit) || 0), 0),
        date: row.entry_date,
        label: `JE ${row.entry_number}${row.memo ? ` ${String(row.memo).slice(0, 80)}` : ''}`,
      }));
    }
    if (source === 'invoices') {
      const rows = await pageThrough(() => ledger(req).from('invoices')
        .select('id, invoice_number, invoice_date, base_amount, status')
        .eq('tenant_id', tenant).neq('status', 'void').gte('invoice_date', from).lte('invoice_date', to));
      return rows.map((row) => ({ id: row.id, amount: Number(row.base_amount) || 0, date: row.invoice_date, label: `Invoice ${row.invoice_number}` }));
    }
    if (source === 'bills') {
      const rows = await pageThrough(() => ledger(req).from('bills')
        .select('id, bill_number, bill_date, base_amount, status')
        .eq('tenant_id', tenant).neq('status', 'void').gte('bill_date', from).lte('bill_date', to));
      return rows.map((row) => ({ id: row.id, amount: Number(row.base_amount) || 0, date: row.bill_date, label: `Bill ${row.bill_number}` }));
    }
    const rows = await pageThrough(() => ledger(req).from('payments')
      .select('id, payment_date, base_amount, reference')
      .eq('tenant_id', tenant).is('voided_at', null).gte('payment_date', from).lte('payment_date', to));
    return rows.map((row) => ({ id: row.id, amount: Number(row.base_amount) || 0, date: row.payment_date, label: `Payment${row.reference ? ` ${row.reference}` : ''}` }));
  };

  // Population comes in the body (source "manual") or is read from the books for a date range.
  const resolvePopulation = async (req, body) => {
    if (Array.isArray(body.population)) return { source: 'manual', from: null, to: null, population: body.population };
    if (!SOURCES.includes(body.source)) throw badRequest(`Give a population list, or a source: ${SOURCES.join(', ')}`);
    const from = optionalDate(body.from, 'from');
    const to = optionalDate(body.to, 'to');
    if (!from || !to) throw badRequest('from and to are required when reading from the books');
    if (to < from) throw badRequest('to must be on or after from');
    return { source: body.source, from, to, population: await loadSource(req, body.source, from, to) };
  };

  const parseDrawSettings = (body) => {
    if (!METHODS.includes(body.method)) throw badRequest(`Sampling method must be one of: ${METHODS.join(', ')}`);
    const sampleSize = optionalInteger(body.sample_size, 'sample_size');
    const interval = optionalNumber(body.interval, 'interval');
    const boundaries = body.boundaries === undefined ? undefined : body.boundaries;
    const sampleSizes = body.sample_sizes === undefined ? undefined : body.sample_sizes;
    if (boundaries !== undefined && !Array.isArray(boundaries)) throw badRequest('boundaries must be a list of amounts');
    if (sampleSizes !== undefined && !Array.isArray(sampleSizes)) throw badRequest('sample_sizes must be a list of whole numbers');
    return {
      method: body.method,
      sampleSize,
      interval,
      boundaries: boundaries && boundaries.map(Number),
      sampleSizes: sampleSizes && sampleSizes.map(Number),
      seed: seedFrom(body.seed),
    };
  };

  const draw = async (req, body) => {
    const settings = parseDrawSettings(body);
    const { source, from, to, population } = await resolvePopulation(req, body);
    const result = calc(() => drawSample({ ...settings, population }));
    if (result.items.length > MAX_SAMPLE_ITEMS) throw badRequest(`A sample can have at most ${MAX_SAMPLE_ITEMS} items`);
    return { settings, source, from, to, result };
  };

  const parseRisk = (body, testType) => {
    const confidence = optionalNumber(body.confidence, 'confidence') ?? 0.95;
    if (!(confidence > 0 && confidence < 1)) throw badRequest('confidence must be between 0 and 1, for example 0.95');
    const tolerableRate = optionalNumber(body.tolerable_rate, 'tolerable_rate');
    const expectedRate = optionalNumber(body.expected_rate, 'expected_rate');
    const tolerableMisstatement = optionalNumber(body.tolerable_misstatement, 'tolerable_misstatement');
    if (testType === 'attribute' && !(tolerableRate > 0 && tolerableRate < 1)) throw badRequest('tolerable_rate must be between 0 and 1 for an attribute test');
    if (expectedRate !== undefined && !(expectedRate >= 0 && expectedRate < 1)) throw badRequest('expected_rate must be from 0 up to 1');
    if (testType === 'monetary' && !(tolerableMisstatement > 0)) throw badRequest('tolerable_misstatement must be more than zero for a monetary test');
    return { confidence, tolerableRate, expectedRate, tolerableMisstatement };
  };

  // ---- calculators (nothing saved) ----

  app.get('/audit-sampling/templates', (req, res) => {
    res.json(AUDIT_TEMPLATES);
  });

  app.post('/audit-sampling/sample-size', (req, res) => {
    try {
      const body = req.body || {};
      if (!TEST_TYPES.includes(body.test_type)) throw badRequest('test_type must be attribute or monetary');
      const confidence = optionalNumber(body.confidence, 'confidence') ?? 0.95;
      if (body.test_type === 'attribute') {
        res.json(calc(() => attributeSampleSize({
          confidence,
          tolerableRate: optionalNumber(body.tolerable_rate, 'tolerable_rate'),
          expectedRate: optionalNumber(body.expected_rate, 'expected_rate') ?? 0,
          populationSize: optionalInteger(body.population_size, 'population_size'),
        })));
        return;
      }
      res.json(calc(() => musSampleSize({
        confidence,
        populationValue: optionalNumber(body.population_value, 'population_value'),
        tolerableMisstatement: optionalNumber(body.tolerable_misstatement, 'tolerable_misstatement'),
        expectedMisstatement: optionalNumber(body.expected_misstatement, 'expected_misstatement') ?? 0,
      })));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Draws a sample without saving it, to see what a set-up would pick.
  app.post('/audit-sampling/preview', async (req, res) => {
    try {
      const { settings, source, from, to, result } = await draw(req, req.body || {});
      res.json({ source, from, to, ...result, seed: settings.seed });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Evaluates results given in the body without saving: attribute (sample_size, deviations) or MUS (interval, items).
  app.post('/audit-sampling/evaluate', (req, res) => {
    try {
      const body = req.body || {};
      if (!TEST_TYPES.includes(body.test_type)) throw badRequest('test_type must be attribute or monetary');
      const risk = parseRisk(body, body.test_type);
      if (body.test_type === 'attribute') {
        res.json(calc(() => evaluateAttribute({
          sampleSize: optionalInteger(body.sample_size, 'sample_size'),
          deviations: optionalInteger(body.deviations, 'deviations') ?? 0,
          confidence: risk.confidence,
          tolerableRate: risk.tolerableRate,
        })));
        return;
      }
      if (!Array.isArray(body.items)) throw badRequest('items must be a list of { id, book_value, audited_value }');
      res.json(calc(() => evaluateMus({
        interval: optionalNumber(body.interval, 'interval'),
        confidence: risk.confidence,
        tolerableMisstatement: risk.tolerableMisstatement,
        items: body.items.map((item) => ({ id: item.id, bookValue: Number(item.book_value), auditedValue: Number(item.audited_value) })),
      })));
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- engagements and checklist ----

  const loadEngagement = async (req) => {
    const id = requireId(req.params.id, 'engagement');
    const { data, error } = await engagements(req).select('*')
      .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Engagement');
    return data;
  };

  const checkSoxControl = async (req, value) => {
    if (value === undefined || value === null || value === '') return null;
    requireId(value, 'SOX control');
    const { data, error } = await schema(req).from('sox_controls').select('id')
      .eq('tenant_id', req.tenantId).eq('id', value).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('SOX control');
    return value;
  };

  const engagementFields = (body, { creating }) => {
    const row = {};
    if (creating || body.name !== undefined) {
      const name = text(body.name, 200);
      if (!name) throw badRequest('Engagement name is required');
      row.name = name;
    }
    if (body.scope !== undefined) row.scope = text(body.scope);
    if (body.conclusion !== undefined) row.conclusion = text(body.conclusion);
    if (body.status !== undefined) {
      if (!ENGAGEMENT_STATUSES.includes(body.status)) throw badRequest(`status must be one of: ${ENGAGEMENT_STATUSES.join(', ')}`);
      row.status = body.status;
    }
    if (body.period_start !== undefined) row.period_start = optionalDate(body.period_start, 'period_start');
    if (body.period_end !== undefined) row.period_end = optionalDate(body.period_end, 'period_end');
    if (row.period_start && row.period_end && row.period_end < row.period_start) throw badRequest('period_end must be on or after period_start');
    if (body.materiality !== undefined) row.materiality = optionalMoney(body.materiality, 'materiality');
    if (body.tolerable_misstatement !== undefined) row.tolerable_misstatement = optionalMoney(body.tolerable_misstatement, 'tolerable_misstatement');
    return row;
  };

  app.get('/audit-engagements', async (req, res) => {
    try {
      let query = engagements(req).select('*').eq('tenant_id', req.tenantId).order('created_at', { ascending: false });
      if (req.query.status) {
        if (!ENGAGEMENT_STATUSES.includes(req.query.status)) throw badRequest('Unknown status');
        query = query.eq('status', req.query.status);
      }
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Looks up a tenant's own saved template (compliance.audit_engagement_templates, migration 6391).
  // Its steps are { title, area, test_type }, the same shape a built-in AUDIT_TEMPLATES step uses.
  const loadEngagementTemplate = async (req, templateId) => {
    requireId(templateId, 'template');
    const { data, error } = await engagementTemplates(req).select('id, steps')
      .eq('tenant_id', req.tenantId).eq('id', templateId).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Template');
    return data;
  };

  // Creates an engagement. template_key fills its checklist from a built-in AUDIT_TEMPLATES entry;
  // template_id fills it from one of the tenant's own saved templates. Give at most one of the two.
  app.post('/audit-engagements', async (req, res) => {
    try {
      const body = req.body || {};
      if (body.template_key && body.template_id) throw badRequest('Give either template_key or template_id, not both');
      const row = engagementFields(body, { creating: true });
      let template = null;
      let savedTemplate = null;
      if (body.template_key) {
        template = AUDIT_TEMPLATES.find((entry) => entry.key === body.template_key);
        if (!template) throw badRequest(`Unknown template. Use one of: ${AUDIT_TEMPLATES.map((entry) => entry.key).join(', ')}`);
      } else if (body.template_id) {
        savedTemplate = await loadEngagementTemplate(req, body.template_id);
      }
      const { data, error } = await engagements(req)
        .insert([{
          ...row,
          tenant_id: req.tenantId,
          template_key: template ? template.key : null,
          template_id: savedTemplate ? savedTemplate.id : null,
        }])
        .select();
      if (error) throw error;
      const engagement = data[0];

      const stepSource = template ? template.steps.map((step) => ({ title: step.title, area: step.area, test_type: step.testType }))
        : savedTemplate ? savedTemplate.steps
        : [];
      let stepRows = [];
      if (stepSource.length) {
        const { data: created, error: stepError } = await steps(req)
          .insert(stepSource.map((step, index) => ({
            tenant_id: req.tenantId,
            engagement_id: engagement.id,
            position: index + 1,
            title: step.title,
            area: step.area || null,
            test_type: step.test_type || null,
          })))
          .select();
        if (stepError) throw stepError;
        stepRows = created || [];
      }
      res.status(201).json({ ...engagement, steps: stepRows });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/audit-engagements/:id', async (req, res) => {
    try {
      const engagement = await loadEngagement(req);
      const [stepResult, sampleResult] = await Promise.all([
        steps(req).select('*').eq('tenant_id', req.tenantId).eq('engagement_id', engagement.id).order('position'),
        samples(req).select('id, step_id, name, source, method, test_type, seed, population_count, population_value, sample_count, sample_value, status, result, evaluated_at, created_at')
          .eq('tenant_id', req.tenantId).eq('engagement_id', engagement.id).order('created_at'),
      ]);
      if (stepResult.error) throw stepResult.error;
      if (sampleResult.error) throw sampleResult.error;
      const stepList = stepResult.data || [];
      const done = stepList.filter((step) => step.status === 'done' || step.status === 'not_applicable').length;
      res.json({
        ...engagement,
        steps: stepList,
        samples: sampleResult.data || [],
        progress: { steps: stepList.length, done, percent: stepList.length ? Math.round((done / stepList.length) * 100) : 0 },
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/audit-engagements/:id', async (req, res) => {
    try {
      const engagement = await loadEngagement(req);
      const row = engagementFields(req.body || {}, { creating: false });
      const start = row.period_start !== undefined ? row.period_start : engagement.period_start;
      const end = row.period_end !== undefined ? row.period_end : engagement.period_end;
      if (start && end && end < start) throw badRequest('period_end must be on or after period_start');
      const { data, error } = await engagements(req)
        .update({ ...row, updated_at: new Date().toISOString() })
        .eq('tenant_id', req.tenantId).eq('id', engagement.id)
        .select();
      if (error) throw error;
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/audit-engagements/:id', async (req, res) => {
    try {
      const engagement = await loadEngagement(req);
      const { error } = await engagements(req).delete().eq('tenant_id', req.tenantId).eq('id', engagement.id);
      if (error) throw error;
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/audit-engagements/:id/steps', async (req, res) => {
    try {
      const engagement = await loadEngagement(req);
      const body = req.body || {};
      const title = text(body.title, 300);
      if (!title) throw badRequest('Step title is required');
      if (body.test_type !== undefined && body.test_type !== null && !TEST_TYPES.includes(body.test_type)) throw badRequest('test_type must be attribute or monetary');
      const position = optionalInteger(body.position, 'position');
      const soxControlId = await checkSoxControl(req, body.sox_control_id);
      let nextPosition = position;
      if (nextPosition === undefined) {
        const { count, error: countError } = await steps(req).select('id', { count: 'exact', head: true })
          .eq('tenant_id', req.tenantId).eq('engagement_id', engagement.id);
        if (countError) throw countError;
        nextPosition = (count || 0) + 1;
      }
      const { data, error } = await steps(req)
        .insert([{
          tenant_id: req.tenantId,
          engagement_id: engagement.id,
          position: nextPosition,
          title,
          area: text(body.area, 100),
          test_type: body.test_type || null,
          sox_control_id: soxControlId,
          notes: text(body.notes),
        }])
        .select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  const loadStep = async (req, engagementId, rawStepId = req.params.stepId) => {
    const stepId = requireId(rawStepId, 'step');
    const { data, error } = await steps(req).select('*')
      .eq('tenant_id', req.tenantId).eq('engagement_id', engagementId).eq('id', stepId).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Step');
    return data;
  };

  app.patch('/audit-engagements/:id/steps/:stepId', async (req, res) => {
    try {
      const engagement = await loadEngagement(req);
      const step = await loadStep(req, engagement.id);
      const body = req.body || {};
      const row = { updated_at: new Date().toISOString() };
      if (body.title !== undefined) {
        row.title = text(body.title, 300);
        if (!row.title) throw badRequest('Step title is required');
      }
      if (body.area !== undefined) row.area = text(body.area, 100);
      if (body.notes !== undefined) row.notes = text(body.notes);
      if (body.position !== undefined) row.position = optionalInteger(body.position, 'position') ?? step.position;
      if (body.test_type !== undefined) {
        if (body.test_type !== null && !TEST_TYPES.includes(body.test_type)) throw badRequest('test_type must be attribute or monetary');
        row.test_type = body.test_type;
      }
      if (body.sox_control_id !== undefined) row.sox_control_id = await checkSoxControl(req, body.sox_control_id);
      if (body.status !== undefined) {
        if (!STEP_STATUSES.includes(body.status)) throw badRequest(`status must be one of: ${STEP_STATUSES.join(', ')}`);
        row.status = body.status;
        const finished = body.status === 'done' || body.status === 'not_applicable';
        row.done_at = finished ? new Date().toISOString() : null;
      }
      const { data, error } = await steps(req).update(row)
        .eq('tenant_id', req.tenantId).eq('id', step.id)
        .select();
      if (error) throw error;
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/audit-engagements/:id/steps/:stepId', async (req, res) => {
    try {
      const engagement = await loadEngagement(req);
      const step = await loadStep(req, engagement.id);
      const { error } = await steps(req).delete().eq('tenant_id', req.tenantId).eq('id', step.id);
      if (error) throw error;
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---- saved samples ----

  const insertItems = async (req, sampleId, items) => {
    const rows = items.map((item) => ({
      tenant_id: req.tenantId,
      sample_id: sampleId,
      item_ref: item.id,
      label: item.label,
      item_date: item.date && DATE.test(item.date.slice(0, 10)) ? item.date.slice(0, 10) : null,
      book_value: item.amount,
      stratum: item.stratum || null,
      hits: item.hits || 1,
      top_stratum: Boolean(item.topStratum),
    }));
    for (let i = 0; i < rows.length; i += PAGE) {
      const { error } = await sampleItems(req).insert(rows.slice(i, i + PAGE));
      if (error) throw error;
    }
  };

  // Draws a sample for the engagement and saves it with every picked record, ready for testing.
  app.post('/audit-engagements/:id/samples', async (req, res) => {
    try {
      const engagement = await loadEngagement(req);
      const body = req.body || {};
      if (!TEST_TYPES.includes(body.test_type)) throw badRequest('test_type must be attribute or monetary');
      const risk = parseRisk({ tolerable_misstatement: engagement.tolerable_misstatement, ...body }, body.test_type);
      let stepId = null;
      if (body.step_id) stepId = (await loadStep(req, engagement.id, body.step_id)).id;
      const { settings, source, from, to, result } = await draw(req, body);

      const { data, error } = await samples(req)
        .insert([{
          tenant_id: req.tenantId,
          engagement_id: engagement.id,
          step_id: stepId,
          name: text(body.name, 200),
          source,
          source_from: from,
          source_to: to,
          method: settings.method,
          test_type: body.test_type,
          seed: settings.seed,
          settings: {
            sample_size: settings.sampleSize ?? null,
            interval: settings.interval ?? null,
            boundaries: settings.boundaries ?? null,
            sample_sizes: settings.sampleSizes ?? null,
            random_start: result.randomStart ?? null,
            zero_value_count: result.zeroValueCount ?? null,
            whole_population: Boolean(result.wholePopulation),
          },
          confidence: risk.confidence,
          tolerable_rate: risk.tolerableRate ?? null,
          expected_rate: risk.expectedRate ?? null,
          tolerable_misstatement: risk.tolerableMisstatement ?? null,
          sampling_interval: result.interval ?? null,
          population_count: result.populationCount,
          population_value: result.populationValue,
          sample_count: result.sampleCount,
          sample_value: result.sampleValue,
          strata: result.strata || [],
        }])
        .select();
      if (error) throw error;
      const sample = data[0];
      try {
        await insertItems(req, sample.id, result.items);
      } catch (itemError) {
        await samples(req).delete().eq('tenant_id', req.tenantId).eq('id', sample.id);
        throw itemError;
      }
      res.status(201).json({ ...sample, items: result.items });
    } catch (error) {
      sendError(res, error);
    }
  });

  const loadSample = async (req) => {
    const id = requireId(req.params.id, 'sample');
    const { data, error } = await samples(req).select('*')
      .eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Sample');
    return data;
  };

  const loadItems = async (req, sampleId) => {
    const rows = [];
    for (let from = 0; ; from += PAGE) {
      const { data, error } = await sampleItems(req).select('*')
        .eq('tenant_id', req.tenantId).eq('sample_id', sampleId)
        .order('item_date', { nullsFirst: true }).order('item_ref')
        .range(from, from + PAGE - 1);
      if (error) throw error;
      rows.push(...(data || []));
      if (!data || data.length < PAGE) return rows;
    }
  };

  app.get('/audit-samples/:id', async (req, res) => {
    try {
      const sample = await loadSample(req);
      const items = await loadItems(req, sample.id);
      res.json({ ...sample, items, tested: items.filter((item) => item.tested).length, exceptions: items.filter((item) => item.is_exception).length });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Records the test result for one picked record. A monetary exception needs the audited value.
  app.patch('/audit-samples/:id/items/:itemId', async (req, res) => {
    try {
      const sample = await loadSample(req);
      const itemId = requireId(req.params.itemId, 'item');
      const { data: item, error: itemError } = await sampleItems(req).select('*')
        .eq('tenant_id', req.tenantId).eq('sample_id', sample.id).eq('id', itemId).maybeSingle();
      if (itemError) throw itemError;
      if (!item) throw notFound('Sample item');

      const body = req.body || {};
      const isException = body.is_exception !== undefined ? body.is_exception === true : item.is_exception;
      const auditedValue = body.audited_value !== undefined ? optionalNumber(body.audited_value, 'audited_value') ?? null : item.audited_value;
      if (sample.test_type === 'monetary' && isException && (auditedValue === null || auditedValue === undefined)) {
        throw badRequest('A monetary exception needs the audited value');
      }
      const tested = body.tested !== undefined ? body.tested === true : true;
      const row = {
        tested,
        is_exception: isException,
        audited_value: isException ? auditedValue : null,
        exception_note: body.exception_note !== undefined ? text(body.exception_note) : item.exception_note,
        tested_at: tested ? new Date().toISOString() : null,
      };
      const { data, error } = await sampleItems(req).update(row)
        .eq('tenant_id', req.tenantId).eq('id', item.id)
        .select();
      if (error) throw error;

      // A changed result makes an earlier evaluation out of date.
      if (sample.status === 'evaluated') {
        const { error: resetError } = await samples(req)
          .update({ status: 'testing', result: null, evaluation: null, evaluated_at: null })
          .eq('tenant_id', req.tenantId).eq('id', sample.id);
        if (resetError) throw resetError;
      }
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Evaluates a fully tested sample: deviation rate and upper limit, or projected misstatement and upper limit.
  app.post('/audit-samples/:id/evaluate', async (req, res) => {
    try {
      const sample = await loadSample(req);
      const items = await loadItems(req, sample.id);
      const toNumber = (value) => (value === null || value === undefined ? undefined : Number(value));
      const evaluation = calc(() => evaluateSampleRun({
        testType: sample.test_type,
        method: sample.method,
        interval: toNumber(sample.sampling_interval),
        confidence: Number(sample.confidence),
        tolerableRate: toNumber(sample.tolerable_rate),
        tolerableMisstatement: toNumber(sample.tolerable_misstatement),
        populationValue: Number(sample.population_value),
        strata: sample.strata,
        items: items.map((item) => ({
          id: item.item_ref,
          tested: item.tested,
          isException: item.is_exception,
          bookValue: Number(item.book_value),
          auditedValue: item.is_exception && item.audited_value !== null ? Number(item.audited_value) : null,
          stratum: item.stratum,
        })),
      }));
      const { data, error } = await samples(req)
        .update({ status: 'evaluated', result: evaluation.result, evaluation, evaluated_at: new Date().toISOString() })
        .eq('tenant_id', req.tenantId).eq('id', sample.id)
        .select();
      if (error) throw error;
      res.json({ sample: data[0], evaluation });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/audit-samples/:id', async (req, res) => {
    try {
      const sample = await loadSample(req);
      const { error } = await samples(req).delete().eq('tenant_id', req.tenantId).eq('id', sample.id);
      if (error) throw error;
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });
};
