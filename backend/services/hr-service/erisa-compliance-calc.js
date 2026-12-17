// ERISA benefits-compliance deadline rules (pure functions, no database).
// Two deadlines are computed server-side in SQL (compliance.erisa_spd_overdue /
// compliance.erisa_cobra_overdue, migration 6413): SPD distribution (90 days after enrollment) and
// COBRA election notice (14 days after a qualifying termination). This file only ranks and labels
// the rows the route gets back -- the day-count math itself lives in SQL, same split as
// sox-control-calc.js's rankOverdue versus compliance.sox_next_due.
const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;
const NOTICE_TYPES = ['spd', 'cobra'];

const isIsoDate = (value) => ISO_DATE.test(value || '') && !Number.isNaN(Date.parse(`${value}T00:00:00Z`));

const NOTICE_LABELS = {
  spd: 'Summary Plan Description',
  cobra: 'COBRA election notice',
};

// Ranks overdue notices most-overdue-first, same shape as sox-control-calc.js's rankOverdue, so a
// dashboard or the nightly notification can lead with the notice that has waited longest.
const rankOverdue = (rows = [], asOf) => {
  if (!isIsoDate(asOf)) throw new Error('asOf must be YYYY-MM-DD');
  return rows
    .filter((row) => isIsoDate(row?.due_date) && NOTICE_TYPES.includes(row?.notice_type))
    .map((row) => ({
      ...row,
      notice_label: NOTICE_LABELS[row.notice_type],
      days_overdue: Math.round((Date.parse(`${asOf}T00:00:00Z`) - Date.parse(`${row.due_date}T00:00:00Z`)) / 86400000),
    }))
    .sort((a, b) => b.days_overdue - a.days_overdue || String(a.employee_name).localeCompare(String(b.employee_name)));
};

module.exports = {
  NOTICE_TYPES,
  NOTICE_LABELS,
  rankOverdue,
};
