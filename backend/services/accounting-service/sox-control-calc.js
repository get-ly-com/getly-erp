// SOX key-control library and control testing rules (pure functions, no database).
// A sample fails when its evidence is missing, dated outside the test period, or approved by its preparer.
// The route file (./sox-controls.js) loads rows and stores results; the rules live here.

const FREQUENCIES = ['daily', 'weekly', 'monthly', 'quarterly', 'annually', 'per_event'];
const CONTROL_TYPES = ['preventive', 'detective'];

// Default minimum sample sizes by frequency (common internal-audit guidance; a reviewer may raise them).
const MIN_SAMPLE_SIZE = {
  daily: 20,
  weekly: 5,
  monthly: 2,
  quarterly: 2,
  annually: 1,
  per_event: 25,
};

const REASON_MESSAGES = {
  evidence_missing: 'No evidence reference or evidence date on the sample',
  outside_period: 'Evidence is dated outside the test period',
  sod_violation: 'Preparer also approved the sample (segregation of duties)',
  approval_missing: 'No approver recorded for a control that requires approval',
  preparer_missing: 'No preparer recorded for a control that requires approval',
  insufficient_sample_size: 'Fewer in-period samples than the minimum for this frequency',
};

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

const isIsoDate = (value) => ISO_DATE.test(value || '') && !Number.isNaN(Date.parse(`${value}T00:00:00Z`));

const normalizePerson = (value) => String(value || '').trim().toLowerCase();

const reason = (code) => ({ code, message: REASON_MESSAGES[code] });

const KEY_CONTROLS = [
  {
    code: 'P2P-01', name: 'Vendor master changes approved', process: 'Procure to pay', controlType: 'preventive',
    objective: 'Only approved vendors and bank details exist in the vendor master', frequency: 'per_event',
    ownerRole: 'AP manager', requiresApproval: true,
    evidenceRequirement: 'Change request with requester, approver and before/after bank details',
  },
  {
    code: 'P2P-02', name: 'Three-way match before payment', process: 'Procure to pay', controlType: 'preventive',
    objective: 'Payments are made only for goods or services received at the ordered price', frequency: 'per_event',
    ownerRole: 'AP supervisor', requiresApproval: false,
    evidenceRequirement: 'Matched purchase order, goods receipt and supplier invoice in the AP system',
  },
  {
    code: 'P2P-03', name: 'Payment run approved by authorised signatory', process: 'Procure to pay', controlType: 'preventive',
    objective: 'Cash leaves the company only for approved payments', frequency: 'weekly',
    ownerRole: 'Treasury manager', requiresApproval: true,
    evidenceRequirement: 'Signed payment run approval showing preparer, approver and total paid',
  },
  {
    code: 'O2C-01', name: 'Credit limit approved before order release', process: 'Order to cash', controlType: 'preventive',
    objective: 'Orders are released only within approved customer credit limits', frequency: 'per_event',
    ownerRole: 'Credit manager', requiresApproval: true,
    evidenceRequirement: 'Credit check record and approval for orders above the customer limit',
  },
  {
    code: 'O2C-02', name: 'Customer invoices agreed to shipping documents', process: 'Order to cash', controlType: 'detective',
    objective: 'Revenue is recorded only for goods shipped and invoiced at agreed prices', frequency: 'monthly',
    ownerRole: 'Revenue accountant', requiresApproval: true,
    evidenceRequirement: 'Sample of invoices agreed to delivery note and price list, with reviewer sign-off',
  },
  {
    code: 'R2R-01', name: 'Manual journal entries approved before posting', process: 'Record to report', controlType: 'preventive',
    objective: 'Manual entries are authorised and supported', frequency: 'per_event',
    ownerRole: 'Financial controller', requiresApproval: true,
    evidenceRequirement: 'Journal entry with support attached and approver different from preparer',
  },
  {
    code: 'R2R-02', name: 'Monthly bank reconciliation reviewed', process: 'Record to report', controlType: 'detective',
    objective: 'Bank balances agree to the ledger and differences are explained', frequency: 'monthly',
    ownerRole: 'Financial controller', requiresApproval: true,
    evidenceRequirement: 'Signed bank reconciliation with bank statement and reviewed differences',
  },
  {
    code: 'R2R-03', name: 'Balance sheet account reconciliations reviewed', process: 'Record to report', controlType: 'detective',
    objective: 'Material balance sheet accounts are supported by reconciled detail', frequency: 'monthly',
    ownerRole: 'Controller', requiresApproval: true,
    evidenceRequirement: 'Reconciliation with supporting detail and reviewer sign-off dated in the close period',
  },
  {
    code: 'INV-01', name: 'Physical inventory count reconciled to ledger', process: 'Inventory', controlType: 'detective',
    objective: 'Inventory on the ledger exists and is valued correctly', frequency: 'quarterly',
    ownerRole: 'Operations controller', requiresApproval: true,
    evidenceRequirement: 'Count sheets, reconciliation to ledger and approved variance write-off',
  },
  {
    code: 'PAY-01', name: 'Payroll master data changes approved', process: 'Payroll', controlType: 'preventive',
    objective: 'Only approved employees and pay rates are paid', frequency: 'per_event',
    ownerRole: 'HR manager', requiresApproval: true,
    evidenceRequirement: 'Change form with approval for pay rate or bank detail changes',
  },
  {
    code: 'PAY-02', name: 'Payroll register reviewed before disbursement', process: 'Payroll', controlType: 'detective',
    objective: 'Payroll totals are accurate before money is paid', frequency: 'monthly',
    ownerRole: 'Payroll manager', requiresApproval: true,
    evidenceRequirement: 'Payroll register with variance review against the prior run and sign-off',
  },
  {
    code: 'ITGC-01', name: 'Quarterly user access review', process: 'IT general controls', controlType: 'detective',
    objective: 'Users have only the access their role needs', frequency: 'quarterly',
    ownerRole: 'IT manager', requiresApproval: true,
    evidenceRequirement: 'Access listing per system with reviewer sign-off and removals actioned',
  },
  {
    code: 'ITGC-02', name: 'Annual segregation of duties review', process: 'IT general controls', controlType: 'detective',
    objective: 'Conflicting duties are identified and mitigated', frequency: 'annually',
    ownerRole: 'CFO', requiresApproval: true,
    evidenceRequirement: 'SoD conflict report with mitigation decisions signed by the CFO',
  },
  {
    code: 'ITGC-03', name: 'Production changes approved and tested', process: 'IT general controls', controlType: 'preventive',
    objective: 'Only tested, approved changes reach production', frequency: 'per_event',
    ownerRole: 'Engineering lead', requiresApproval: true,
    evidenceRequirement: 'Change ticket with test evidence and approval by someone other than the developer',
  },
  {
    code: 'FIN-01', name: 'Management review of results against budget', process: 'Financial reporting', controlType: 'detective',
    objective: 'Material variances are identified and explained before reporting', frequency: 'monthly',
    ownerRole: 'CFO', requiresApproval: true,
    evidenceRequirement: 'Variance analysis pack with explanations and reviewer sign-off',
  },
];

const validateControl = (control = {}) => {
  const errors = [];
  if (!String(control.code || '').trim()) errors.push('Control code is required');
  if (!String(control.name || '').trim()) errors.push('Control name is required');
  if (!String(control.ownerRole || control.ownerName || '').trim()) errors.push('Control owner is required');
  if (!FREQUENCIES.includes(control.frequency)) errors.push(`Frequency must be one of: ${FREQUENCIES.join(', ')}`);
  if (control.controlType !== undefined && !CONTROL_TYPES.includes(control.controlType)) {
    errors.push(`Control type must be one of: ${CONTROL_TYPES.join(', ')}`);
  }
  if (!String(control.evidenceRequirement || '').trim()) errors.push('Evidence requirement is required');
  return errors;
};

const evidenceReasons = (sample) => {
  const reasons = [];
  if (!String(sample.evidenceRef || '').trim() || !isIsoDate(sample.evidenceDate)) {
    reasons.push(reason('evidence_missing'));
  }
  return reasons;
};

const periodReasons = (sample, period) => {
  if (!isIsoDate(sample.evidenceDate)) return [];
  const inPeriod = sample.evidenceDate >= period.start && sample.evidenceDate <= period.end;
  return inPeriod ? [] : [reason('outside_period')];
};

const approvalReasons = (sample, control) => {
  const preparer = normalizePerson(sample.preparer);
  const approver = normalizePerson(sample.approver);
  if (preparer && approver && preparer === approver) return [reason('sod_violation')];
  if (!control.requiresApproval) return [];
  const reasons = [];
  if (!preparer) reasons.push(reason('preparer_missing'));
  if (!approver) reasons.push(reason('approval_missing'));
  return reasons;
};

const evaluateSample = (sample, control, period) => {
  const reasons = [
    ...evidenceReasons(sample),
    ...periodReasons(sample, period),
    ...approvalReasons(sample, control),
  ];
  return { sampleId: sample.sampleId, passed: reasons.length === 0, reasons };
};

const assertPeriod = (period = {}) => {
  if (!isIsoDate(period.start) || !isIsoDate(period.end)) throw new Error('period start and end must be YYYY-MM-DD');
  if (period.end < period.start) throw new Error('period end must be on or after period start');
};

const testControl = ({ control, samples = [], period }) => {
  assertPeriod(period);
  const minimumSampleSize = MIN_SAMPLE_SIZE[control.frequency];
  if (minimumSampleSize === undefined) throw new Error(`Unknown frequency: ${control.frequency}`);

  const evaluated = samples.map((sample) => evaluateSample(sample, control, period));
  const exceptions = evaluated
    .filter((item) => !item.passed)
    .map((item) => ({ sampleId: item.sampleId, reasons: item.reasons }));
  const sampleSize = evaluated.filter(
    (item) => !item.reasons.some((entry) => entry.code === 'outside_period'),
  ).length;

  const controlReasons = sampleSize < minimumSampleSize ? ['insufficient_sample_size'] : [];
  const result = exceptions.length === 0 && controlReasons.length === 0 ? 'pass' : 'fail';

  return {
    controlCode: control.code,
    period,
    frequency: control.frequency,
    sampleSize,
    minimumSampleSize,
    exceptionCount: exceptions.length,
    exceptions,
    controlReasons,
    result,
  };
};

// Postgres unique_violation (23505) means the sample id already exists for this control.
function conflictFromDatabaseError(error) {
  if (!error || error.code !== '23505') return null;
  return Object.assign(new Error('A sample with this id already exists for this control'), { status: 409 });
}

module.exports = {
  conflictFromDatabaseError,
  FREQUENCIES,
  CONTROL_TYPES,
  MIN_SAMPLE_SIZE,
  REASON_MESSAGES,
  KEY_CONTROLS,
  assertPeriod,
  validateControl,
  evaluateSample,
  testControl,
};
