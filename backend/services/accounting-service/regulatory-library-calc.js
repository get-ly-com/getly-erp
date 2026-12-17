// Regulatory requirements library (pure functions, no database).
//
// grc.framework_library / grc.framework_library_items already hold the catalogue of regulations
// a company can adopt (GDPR, SOC 2, ISO 27001, HIPAA, PCI DSS v4, Saudi PDPL+GDPR), each with
// clause-level items. grc.adopt_framework copies the catalogue into a tenant's own
// grc.company_frameworks / grc.framework_items; grc.save_item marks one clause as applicable (or
// not, with a reason) and maps it to the tenant's internal controls (grc.compliance_controls) via
// grc.control_items; grc.xf_overview reports readiness per framework; grc.xf_audit_pack exports
// one framework as an evidence pack. This module validates the two write inputs (which library key
// to adopt, and how to update one requirement) the same way the SQL functions do, so the checks are
// unit-testable without a live database, and reshapes grc.xf_overview's JSON for the frontend.

const KEY_PATTERN = /^[a-z0-9_]{1,64}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

class RegulatoryLibraryError extends Error {
  constructor(message, status = 400) {
    super(message);
    this.status = status;
  }
}

const requireId = (value, label) => {
  if (!UUID.test(value || '')) throw new RegulatoryLibraryError(`Invalid ${label}`);
  return value;
};

// Mirrors grc.adopt_framework's own guard (`v_lib.key` lookup fails with a clear message if the
// key isn't in the library) by rejecting an obviously malformed key before it reaches the database.
const parseAdoptInput = (data) => {
  const body = data && typeof data === 'object' ? data : {};
  const key = (body.key ?? '').toString().trim();
  if (!KEY_PATTERN.test(key)) {
    throw new RegulatoryLibraryError('key must be a lowercase framework key, e.g. "gdpr" or "iso27001"');
  }
  return { key };
};

// Mirrors grc.save_item's own guard ("Say why this doesn't apply. Auditors ask.") and the shape it
// expects for p_data: { applicable, note, controls: [uuid, ...] }. controls is optional -- omitting
// it leaves the existing control mapping untouched (grc.save_item only rewrites it when the key is
// present at all), matching the `p_data ? 'controls'` check in the SQL function.
const parseItemInput = (data) => {
  const body = data && typeof data === 'object' ? data : {};
  const applicable = body.applicable === undefined ? true : Boolean(body.applicable);
  const note = (body.note ?? '').toString().trim().slice(0, 1000);
  if (!applicable && note === '') {
    throw new RegulatoryLibraryError("Say why this doesn't apply. Auditors ask.");
  }
  const result = { applicable, note };
  if (Object.prototype.hasOwnProperty.call(body, 'controls')) {
    const controls = Array.isArray(body.controls) ? body.controls : [];
    result.controls = controls.map((id, index) => requireId(id, `controls[${index}]`));
  }
  return result;
};

// grc.xf_overview already returns the shape the frontend wants (library/frameworks/collectors);
// this just guards against a null/short-circuited RPC result so the route always returns an object.
const shapeOverview = (raw) => {
  const overview = raw && typeof raw === 'object' ? raw : {};
  return {
    role: overview.role ?? null,
    canEdit: Boolean(overview.can_edit),
    canManage: Boolean(overview.can_manage),
    library: Array.isArray(overview.library) ? overview.library : [],
    frameworks: Array.isArray(overview.frameworks) ? overview.frameworks : [],
    collectors: Array.isArray(overview.collectors) ? overview.collectors : [],
  };
};

module.exports = {
  RegulatoryLibraryError,
  KEY_PATTERN,
  UUID,
  requireId,
  parseAdoptInput,
  parseItemInput,
  shapeOverview,
};
