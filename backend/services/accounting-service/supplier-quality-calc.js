// Supplier quality management (Quality Management gap register, MEDIUM priority).
//
// What this adds, and why it is narrow: procure.supplier_scorecard/supplier_360 ARE already live
// (confirmed directly; they're functions, not tables, which an earlier check missed) and already
// give on-time/quality/price scoring and a full per-vendor drill-down (see the note at the top of
// migration 6390_supplier_quality.sql for the full findings). Neither tracks a corrective-action
// lifecycle. The quality-inspection module (accounting-service/quality-inspection.js, live) is a
// generic lot/SPC sampling tool with no supplier link at all. So the one genuine gap this file
// covers is: a corrective action request (CAPA) raised against a specific supplier, and a record
// of supplier quality audits/certifications. Everything else a "supplier scorecard" would show
// (on-time %, return value) is left where it already lives (procure.supplier_scorecard,
// core_automation.supplier_performance, inventory.supplier_returns) -- accounting.supplier_quality_summary
// (see the migration) reads the returns signal rather than copying it.
//
// This file only holds client-side input validation, so the API returns a friendly 400 before a
// round trip to the database. The database (RLS + CHECK constraints) remains the source of truth
// and re-validates independently.

const CAPA_SOURCES = ['receiving_rejection', 'return', 'audit', 'customer_complaint', 'other'];
const CAPA_SEVERITIES = ['low', 'medium', 'high', 'critical'];
const CAPA_STATUSES = ['open', 'investigating', 'corrective_action', 'verifying', 'closed'];
const AUDIT_RESULTS = ['pass', 'conditional', 'fail'];
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

class SupplierQualityError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.status = status;
  }
}

function requireId(value, label) {
  if (!UUID_RE.test(value || '')) throw new SupplierQualityError(`Choose ${label}`);
  return value;
}

function optionalDate(value, label) {
  if (value === undefined || value === null || value === '') return null;
  if (!DATE_RE.test(String(value))) throw new SupplierQualityError(`${label} must be a date (YYYY-MM-DD)`);
  return value;
}

function requiredDate(value, label) {
  const date = optionalDate(value, label);
  if (!date) throw new SupplierQualityError(`${label} is required`);
  return date;
}

function optionalText(value, label, max) {
  if (value === undefined || value === null || value === '') return null;
  const text = String(value).trim();
  if (!text) return null;
  if (text.length > max) throw new SupplierQualityError(`${label} must be ${max} characters or fewer`);
  return text;
}

function validateCapaInput(data = {}) {
  const vendorId = requireId(data.vendor_id, 'a supplier');
  const title = String(data.title || '').trim();
  if (title.length < 1 || title.length > 200) throw new SupplierQualityError('Describe the issue in up to 200 characters');
  const source = data.source || 'other';
  if (!CAPA_SOURCES.includes(source)) throw new SupplierQualityError('Choose where this issue came from');
  const severity = data.severity || 'medium';
  if (!CAPA_SEVERITIES.includes(severity)) throw new SupplierQualityError('Choose a severity');
  const status = data.status || 'open';
  if (!CAPA_STATUSES.includes(status)) throw new SupplierQualityError('Choose a status');
  const dueOn = optionalDate(data.due_on, 'The due date');
  return {
    vendor_id: vendorId,
    title,
    source,
    severity,
    status,
    description: optionalText(data.description, 'Description', 4000),
    root_cause: optionalText(data.root_cause, 'Root cause', 4000),
    corrective_action: optionalText(data.corrective_action, 'Corrective action', 4000),
    preventive_action: optionalText(data.preventive_action, 'Preventive action', 4000),
    due_on: dueOn,
    owner_id: data.owner_id ? requireId(data.owner_id, 'an owner') : null
  };
}

// Only the fields a CAPA update is allowed to touch -- vendor_id and source never change after creation.
function validateCapaUpdate(data = {}) {
  const out = {};
  if (data.title !== undefined) {
    const title = String(data.title || '').trim();
    if (title.length < 1 || title.length > 200) throw new SupplierQualityError('Describe the issue in up to 200 characters');
    out.title = title;
  }
  if (data.severity !== undefined) {
    if (!CAPA_SEVERITIES.includes(data.severity)) throw new SupplierQualityError('Choose a severity');
    out.severity = data.severity;
  }
  if (data.status !== undefined) {
    if (!CAPA_STATUSES.includes(data.status)) throw new SupplierQualityError('Choose a status');
    out.status = data.status;
  }
  if (data.due_on !== undefined) out.due_on = optionalDate(data.due_on, 'The due date');
  if (data.description !== undefined) out.description = optionalText(data.description, 'Description', 4000);
  if (data.root_cause !== undefined) out.root_cause = optionalText(data.root_cause, 'Root cause', 4000);
  if (data.corrective_action !== undefined) out.corrective_action = optionalText(data.corrective_action, 'Corrective action', 4000);
  if (data.preventive_action !== undefined) out.preventive_action = optionalText(data.preventive_action, 'Preventive action', 4000);
  if (data.owner_id !== undefined) out.owner_id = data.owner_id ? requireId(data.owner_id, 'an owner') : null;
  if (Object.keys(out).length === 0) throw new SupplierQualityError('Nothing to update');
  return out;
}

function validateAuditInput(data = {}) {
  const vendorId = requireId(data.vendor_id, 'a supplier');
  const auditedOn = requiredDate(data.audited_on, 'The audit date');
  const expiresOn = optionalDate(data.certificate_expires_on, 'The certificate expiry date');
  if (expiresOn && expiresOn < auditedOn) throw new SupplierQualityError('The certificate expiry date must be on or after the audit date');
  const result = data.result || 'pass';
  if (!AUDIT_RESULTS.includes(result)) throw new SupplierQualityError('Choose an audit result');
  let score = null;
  if (data.score !== undefined && data.score !== null && data.score !== '') {
    score = Number(data.score);
    if (!Number.isFinite(score) || score < 0 || score > 100) throw new SupplierQualityError('Score must be between 0 and 100');
    score = Math.round(score * 100) / 100;
  }
  return {
    vendor_id: vendorId,
    audited_on: auditedOn,
    auditor_name: optionalText(data.auditor_name, 'Auditor name', 200),
    certification: optionalText(data.certification, 'Certification', 120),
    certificate_expires_on: expiresOn,
    score,
    result,
    notes: optionalText(data.notes, 'Notes', 4000)
  };
}

module.exports = {
  SupplierQualityError,
  requireId,
  optionalDate,
  requiredDate,
  validateCapaInput,
  validateCapaUpdate,
  validateAuditInput,
  CAPA_SOURCES,
  CAPA_SEVERITIES,
  CAPA_STATUSES,
  AUDIT_RESULTS
};
