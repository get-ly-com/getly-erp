// Equity management: employee stock option, RSU and share grants, their vesting, and a plain
// summary. Grants live in comp.equity_grants (migration 6363, already live in production before
// this file existed -- see that migration's header). Writes go through comp.save_grant and
// comp.cancel_grant, which already restrict themselves to owners and admins (comp.require_hr);
// this service never re-checks that in code, same as every other route here -- the database
// decides who can write. Reading the raw list depends on the same RLS the rest of comp uses
// (owners, admins, and accountants when the tenant lets accountants run payroll); everyone else,
// including a plain viewer, still gets /equity/overview, which is aggregate-only by design and
// open to any tenant member.
const calc = require('./equity-calc');

const KINDS = ['options', 'rsu', 'shares'];
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const MAX_UNITS = 1e9;
const MAX_PRICE = 1e9;
const MAX_SHARES_OUTSTANDING = 1e15;
const DEFAULT_CLIFF_MONTHS = 12;
const DEFAULT_VESTING_MONTHS = 48;

module.exports = function register(app, { sendError, UUID }) {
  const comp = (req) => req.db.schema('comp');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const uuid = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(message);
    return value;
  };

  const dateStr = (value, message) => {
    if (typeof value !== 'string' || !DATE.test(value)) throw badRequest(message);
    return value;
  };

  const optionalDateStr = (value, message) => (value === null || value === undefined || value === '' ? null : dateStr(value, message));

  const positiveNumber = (value, label, max) => {
    const n = Number(value);
    if (!Number.isFinite(n) || n <= 0 || n >= max) throw badRequest(`Enter a valid ${label}`);
    return n;
  };

  const nonNegativeNumber = (value, label, max) => {
    const n = Number(value);
    if (!Number.isFinite(n) || n < 0 || n >= max) throw badRequest(`Enter a valid ${label}`);
    return n;
  };

  const positiveInt = (value, fallback, label) => {
    if (value === undefined || value === null || value === '') return fallback;
    const n = Number(value);
    if (!Number.isInteger(n) || n < 0) throw badRequest(label);
    return n;
  };

  const toUtcDate = (value) => new Date(`${value}T00:00:00Z`);

  const sharePriceOf = async (req) => {
    const { data, error } = await comp(req).from('settings').select('share_price, share_price_date')
      .eq('tenant_id', req.tenantId).maybeSingle();
    if (error) throw error;
    return { sharePrice: data?.share_price ?? null, sharePriceDate: data?.share_price_date ?? null };
  };

  const toGrant = (row) => ({
    units: Number(row.units),
    vestingStart: toUtcDate(row.vesting_start),
    cliffMonths: row.cliff_months,
    vestingMonths: row.vesting_months,
    kind: row.kind,
    strikePrice: Number(row.strike_price || 0),
    status: row.status,
    cancelledOn: row.cancelled_on ? toUtcDate(row.cancelled_on) : null
  });

  const decorate = (row, sharePrice, asOf) => {
    const grant = toGrant(row);
    const { vested, unvested, forfeited, fullyVestedOn } = calc.grantVesting(grant, asOf);
    const perUnit = calc.perUnitValue(grant, sharePrice);
    return {
      id: row.id,
      employee_id: row.employee_id,
      kind: row.kind,
      units: grant.units,
      strike_price: row.strike_price,
      grant_date: row.grant_date,
      vesting_start: row.vesting_start,
      cliff_months: row.cliff_months,
      vesting_months: row.vesting_months,
      status: row.status,
      cancelled_on: row.cancelled_on,
      note: row.note,
      vested_units: vested,
      unvested_units: unvested,
      forfeited_units: forfeited,
      fully_vested_on: calc.toDateStr(fullyVestedOn),
      vested_value: perUnit === null ? null : Math.round(perUnit * vested * 100) / 100,
      unvested_value: perUnit === null ? null : Math.round(perUnit * unvested * 100) / 100
    };
  };

  // Full detail, one row per grant -- RLS decides whether this signed-in user gets any rows at
  // all. Vested/unvested/value are worked out here from the raw columns so the figure shown
  // always matches the tested vesting calc.
  app.get('/equity/grants', async (req, res) => {
    try {
      const { data, error } = await comp(req).from('equity_grants').select('*')
        .eq('tenant_id', req.tenantId).order('grant_date', { ascending: false });
      if (error) throw error;
      const { sharePrice } = await sharePriceOf(req);
      const asOf = new Date();
      res.json((data || []).map((row) => decorate(row, sharePrice === null ? null : Number(sharePrice), asOf)));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Aggregate totals only -- open to every tenant member, viewers and accountants included.
  // No employee, no strike price, no individual grant; optionally a rough fully-diluted
  // overhang if the caller says how many shares the company has outstanding.
  app.get('/equity/overview', async (req, res) => {
    try {
      const raw = req.query.shares_outstanding;
      const sharesOutstanding = raw === undefined || raw === '' ? null : positiveNumber(raw, 'number of shares outstanding', MAX_SHARES_OUTSTANDING);
      const { data, error } = await comp(req).rpc('equity_overview', { p_tenant: req.tenantId, p_shares_outstanding: sharesOutstanding });
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Owners and admins only (comp.save_grant enforces this; anyone else gets a 403 from Postgres).
  app.post('/equity/grants', async (req, res) => {
    try {
      const body = req.body || {};
      if (!KINDS.includes(body.kind)) throw badRequest(`Choose a grant type: ${KINDS.join(', ')}`);
      const kind = body.kind;
      const units = positiveNumber(body.units, 'number of units', MAX_UNITS);
      if (kind === 'options' && (body.strike_price === undefined || body.strike_price === null || body.strike_price === '')) {
        throw badRequest('Options need a strike price');
      }
      const strike = body.strike_price === undefined || body.strike_price === null || body.strike_price === ''
        ? null : nonNegativeNumber(body.strike_price, 'strike price', MAX_PRICE);
      const grantDate = dateStr(body.grant_date, 'Enter a grant date');
      const vestingStart = optionalDateStr(body.vesting_start, 'Enter a valid vesting start date') || grantDate;
      const cliffMonths = positiveInt(body.cliff_months, DEFAULT_CLIFF_MONTHS, 'Cliff months must be zero or more');
      const vestingMonths = positiveInt(body.vesting_months, DEFAULT_VESTING_MONTHS, 'Vesting months must be zero or more');
      if (vestingMonths === 0 || vestingMonths < cliffMonths) throw badRequest('Vesting months must be positive and at least the cliff');
      const employeeId = uuid(body.employee_id, 'Choose an employee');
      const note = body.note === undefined || body.note === null ? null : String(body.note).trim().slice(0, 500) || null;

      const { data, error } = await comp(req).rpc('save_grant', {
        p_tenant: req.tenantId,
        p_employee: employeeId,
        p_kind: kind,
        p_units: units,
        p_strike: strike,
        p_grant_date: grantDate,
        p_vesting_start: vestingStart,
        p_cliff: cliffMonths,
        p_months: vestingMonths,
        p_note: note
      });
      if (error) throw error;
      res.status(201).json({ id: data });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Forfeits whatever has not vested yet, as of the given date (defaults to today). Owners and
  // admins only (comp.cancel_grant enforces this).
  app.post('/equity/grants/:id/cancel', async (req, res) => {
    try {
      const grantId = uuid(req.params.id, 'Grant not found');
      const effectiveDate = optionalDateStr((req.body || {}).effective_date, 'Enter a valid cancellation date');
      const { error } = await comp(req).rpc('cancel_grant', { p_tenant: req.tenantId, p_grant: grantId, p_date: effectiveDate });
      if (error) throw error;
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/equity/share-price', async (req, res) => {
    try {
      res.json(await sharePriceOf(req));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Owners and admins only (comp.save_share_price enforces this).
  app.post('/equity/share-price', async (req, res) => {
    try {
      const body = req.body || {};
      const price = nonNegativeNumber(body.price, 'share price', MAX_PRICE);
      const date = optionalDateStr(body.date, 'Enter a valid date');
      const { error } = await comp(req).rpc('save_share_price', { p_tenant: req.tenantId, p_price: price, p_date: date });
      if (error) throw error;
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });
};
