// Risk "correlation" (gap register item "Risk correlation analysis", LOW priority) -- built
// as the deterministic, honest version the brief calls for.
//
// Checked live before writing this: grc.risks has no link into compliance.* or any other
// module, and no history exists to compute a real statistical correlation (Pearson, etc.)
// against -- with 13 risks total across all tenants in this database, any such number would
// mean nothing anyway. So this groups risks that share a category, or share a control (via
// grc.risk_controls, already surfaced per-risk in grc.risk_register's "controls" array), and
// labels the result plainly as a shared-category / shared-control GROUPING, never as a
// computed correlation coefficient. `statistical: false` is set explicitly so no caller can
// mistake this for the real thing.
//
// Pure function, no I/O -- operates on the same risks[] shape grc.risk_register returns
// (each risk carries its own "controls" array of { control_id, ref, title, ... }).

function groupBy(risks, keyFn) {
  const groups = new Map();
  for (const risk of risks) {
    for (const key of keyFn(risk)) {
      if (key === null || key === undefined || key === '') continue;
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(risk);
    }
  }
  return groups;
}

function buildCorrelation(risks = []) {
  const byCategory = groupBy(risks, (r) => [r.category]);
  const byControl = groupBy(risks, (r) => (r.controls || []).map((c) => c.control_id));

  const controlMeta = new Map();
  for (const risk of risks) {
    for (const control of risk.controls || []) {
      if (control?.control_id) controlMeta.set(control.control_id, control);
    }
  }

  const sharedCategory = [...byCategory.entries()]
    .filter(([, group]) => group.length > 1)
    .map(([category, group]) => ({
      category,
      risk_ids: group.map((r) => r.id),
      risk_refs: group.map((r) => r.ref)
    }))
    .sort((a, b) => b.risk_ids.length - a.risk_ids.length);

  const sharedControl = [...byControl.entries()]
    .filter(([, group]) => group.length > 1)
    .map(([controlId, group]) => ({
      control_id: controlId,
      control_ref: controlMeta.get(controlId)?.ref ?? null,
      control_title: controlMeta.get(controlId)?.title ?? null,
      risk_ids: group.map((r) => r.id),
      risk_refs: group.map((r) => r.ref)
    }))
    .sort((a, b) => b.risk_ids.length - a.risk_ids.length);

  return {
    method: 'shared_category_or_shared_control',
    statistical: false,
    note: 'Deterministic grouping, not a statistical correlation: risks are grouped only '
      + 'because they share a category or an implemented control. No cross-module link '
      + '(e.g. into compliance.*) and no score history exists to compute a real correlation.',
    shared_category: sharedCategory,
    shared_control: sharedControl
  };
}

module.exports = { buildCorrelation };
