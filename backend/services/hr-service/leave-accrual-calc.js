// Pure request-shaping helpers for the leave accrual rule CRUD and run/undo routes. No database, no
// network. The database (hr.leave_accrual_rule_save / hr.leave_accrual_run / hr.leave_accrual_undo)
// re-checks everything here and is the real source of truth for the check constraints on
// hr.leave_accrual_rules (method, days_per_month, earn_hours, per_hours_worked, full_time_hours,
// waiting_days, max_balance, applies_to, tenure_bands) -- this file only turns a request body into a
// clean payload and gives an early, friendly error for the common mistakes before a round trip.

const METHODS = ['per_month', 'per_hour_worked'];
const APPLIES_TO = ['all', 'full_time', 'part_time'];
const MONTH = /^\d{4}-\d{2}(-\d{2})?$/;

const trimmedText = (value, max) => {
  if (value === null || value === undefined) return '';
  return String(value).slice(0, max).trim();
};

const optionalNumber = (value, label, min, max) => {
  if (value === '' || value === null || value === undefined) return null;
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed < min || parsed > max) {
    throw new Error(`Enter a valid ${label} between ${min} and ${max}`);
  }
  return parsed;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Up to 10 tenure bands, each { after_years: 1-60, days_per_month: 0-31 }. The database enforces the
// same bounds; this just gives a clear message before the round trip and keeps the shape an array.
const tenureBands = (value) => {
  if (value === undefined) return undefined;
  if (value === null) return [];
  if (!Array.isArray(value)) throw new Error('Tenure bands must be a list');
  if (value.length > 10) throw new Error('Add up to 10 tenure bands');
  return value.map((band) => {
    const afterYears = Number(band?.after_years);
    const daysPerMonth = Number(band?.days_per_month);
    if (!Number.isInteger(afterYears) || afterYears < 1 || afterYears > 60) {
      throw new Error('Each tenure band needs years of service between 1 and 60');
    }
    if (!Number.isFinite(daysPerMonth) || daysPerMonth < 0 || daysPerMonth > 31) {
      throw new Error('Each tenure band needs days a month between 0 and 31');
    }
    return { after_years: afterYears, days_per_month: daysPerMonth };
  });
};

// Builds the p_data payload for hr.leave_accrual_rule_save. `body.id` carries through unchanged so an
// update can reuse the same shaping as a create.
const accrualRuleFields = (body) => {
  const name = trimmedText(body.name, 80);
  if (!name) throw new Error('Enter a name for the rule');

  const leaveTypeId = body.leave_type_id;
  if (!UUID.test(leaveTypeId || '')) throw new Error('Choose a leave type');

  const method = body.method;
  if (!METHODS.includes(method)) throw new Error('Choose how leave accrues: a fixed amount a month, or per hour worked');

  const daysPerMonth = optionalNumber(body.days_per_month, 'days a month', 0, 31);
  if (method === 'per_month' && daysPerMonth === null) throw new Error('Enter the days accrued a month');

  const earnHours = optionalNumber(body.earn_hours, 'hours earned', 0.01, 100);
  const perHoursWorked = optionalNumber(body.per_hours_worked, 'hours worked', 0.01, 1000);
  if (method === 'per_hour_worked' && (earnHours === null || perHoursWorked === null)) {
    throw new Error('Enter both the hours earned and the hours worked to earn them');
  }

  const appliesTo = body.applies_to === undefined ? 'all' : body.applies_to;
  if (!APPLIES_TO.includes(appliesTo)) throw new Error('Choose who the rule applies to: everyone, full time, or part time');

  const fields = {
    id: body.id && UUID.test(body.id) ? body.id : undefined,
    leave_type_id: leaveTypeId,
    name,
    method,
    days_per_month: daysPerMonth,
    earn_hours: earnHours,
    per_hours_worked: perHoursWorked,
    pro_rata_part_time: body.pro_rata_part_time === undefined ? true : Boolean(body.pro_rata_part_time),
    full_time_hours: optionalNumber(body.full_time_hours, 'full-time hours a week', 0.01, 80) ?? 40,
    waiting_days: (() => {
      if (body.waiting_days === undefined || body.waiting_days === '') return 0;
      const parsed = Number(body.waiting_days);
      if (!Number.isInteger(parsed) || parsed < 0 || parsed > 730) throw new Error('Waiting days must be a whole number between 0 and 730');
      return parsed;
    })(),
    max_balance: optionalNumber(body.max_balance, 'maximum balance', 0.01, 366),
    applies_to: appliesTo,
    is_active: body.is_active === undefined ? true : Boolean(body.is_active)
  };
  const bands = tenureBands(body.tenure_bands);
  if (bands !== undefined) fields.tenure_bands = bands;
  return fields;
};

// Accepts 'YYYY-MM' or 'YYYY-MM-DD' and returns the first of that month as 'YYYY-MM-DD', the shape
// hr.leave_accrual_run/undo (p_month date) expects. Never defaults silently: a missing or malformed
// month is always a clear error, not "whatever month it happens to be" on the server.
const parseMonth = (value) => {
  if (typeof value !== 'string' || !MONTH.test(value)) throw new Error('Choose a month to run, like 2026-12');
  const [year, month] = value.split('-');
  const y = Number(year);
  const m = Number(month);
  if (m < 1 || m > 12) throw new Error('Choose a month to run, like 2026-12');
  return `${year}-${month}-01`;
};

module.exports = { METHODS, APPLIES_TO, accrualRuleFields, parseMonth };
