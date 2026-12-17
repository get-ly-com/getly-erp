// Pure validation/shaping helpers for the four orphaned channel-campaign tables:
// marketing.sms_campaigns, marketing.wa_campaigns, marketing.mms_campaigns, marketing.push_campaigns.
// No provider integration here -- a "launch"/"send" action only flips the table's own status
// column and timestamp, exactly like the rest of this file; no outbound call to any SMS/WhatsApp/
// push/MMS provider is made anywhere in this module.
//
// Each channel config below mirrors that table's real columns and CHECK constraints (read from
// the live database before writing this file), not an invented shape:
//   - sms_campaigns / wa_campaigns: tenant_id, status in ('draft','sending','sent'), mode in
//     ('test','live'), launched_at, finished_at. wa_campaigns additionally requires template_id
//     (FK to marketing.wa_templates) and has no CHECK on name/body length beyond NOT NULL.
//   - mms_campaigns / push_campaigns: tenant column is named "tenant", not "tenant_id". No CHECK
//     constraints exist on status/name/message at all (today orphaned code never wrote to them),
//     so this module enforces sane limits itself rather than relying on the database to catch
//     mistakes that reached it.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MODES = ['test', 'live'];
const SMS_WA_STATUSES = ['draft', 'sending', 'sent'];

const requireUuid = (value, label) => {
  if (typeof value !== 'string' || !UUID.test(value)) throw new Error(`${label} must be an id`);
  return value;
};

const optionalUuid = (value, label) => {
  if (value === undefined) return undefined;
  if (value === null || value === '') return null;
  return requireUuid(value, label);
};

const requireText = (value, label, max) => {
  if (typeof value !== 'string' || !value.trim() || value.length > max) {
    throw new Error(`${label} must be text up to ${max} characters`);
  }
  return value;
};

const optionalText = (value, label, max) => {
  if (value === undefined) return undefined;
  if (value === null || value === '') return null;
  return requireText(value, label, max);
};

const requireObjectOrArray = (value, label) => {
  if (value === undefined || value === null || typeof value !== 'object') throw new Error(`${label} must be an object or a list`);
  return value;
};

const optionalMode = (value) => {
  if (value === undefined) return undefined;
  if (value === null || value === '') return null;
  if (!MODES.includes(value)) throw new Error("mode must be 'test' or 'live'");
  return value;
};

const optionalStringArray = (value, label, max) => {
  if (value === undefined) return undefined;
  if (!Array.isArray(value) || value.length > max || !value.every((item) => typeof item === 'string')) {
    throw new Error(`${label} must be a list of up to ${max} strings`);
  }
  return value;
};

const compact = (fields) => Object.fromEntries(Object.entries(fields).filter(([, value]) => value !== undefined));

// ---------- sms_campaigns ----------

const smsCreateFields = (body) => compact({
  name: requireText(body.name, 'name', 120),
  body: requireText(body.body, 'body', 1000),
  tag_id: optionalUuid(body.tag_id, 'tag_id'),
  mode: optionalMode(body.mode)
});

const smsUpdateFields = (body) => {
  const fields = compact({
    name: optionalText(body.name, 'name', 120),
    body: optionalText(body.body, 'body', 1000),
    tag_id: optionalUuid(body.tag_id, 'tag_id'),
    mode: optionalMode(body.mode)
  });
  if (!Object.keys(fields).length) throw new Error('Nothing to update');
  return fields;
};

// ---------- wa_campaigns ----------

const waCreateFields = (body) => compact({
  name: requireText(body.name, 'name', 120),
  template_id: requireUuid(body.template_id, 'template_id'),
  tag_id: optionalUuid(body.tag_id, 'tag_id'),
  list_id: optionalUuid(body.list_id, 'list_id'),
  variable_values: body.variable_values === undefined ? [] : optionalStringArray(body.variable_values, 'variable_values', 20),
  mode: optionalMode(body.mode)
});

const waUpdateFields = (body) => {
  const fields = compact({
    name: optionalText(body.name, 'name', 120),
    template_id: body.template_id === undefined ? undefined : requireUuid(body.template_id, 'template_id'),
    tag_id: optionalUuid(body.tag_id, 'tag_id'),
    list_id: optionalUuid(body.list_id, 'list_id'),
    variable_values: optionalStringArray(body.variable_values, 'variable_values', 20),
    mode: optionalMode(body.mode)
  });
  if (!Object.keys(fields).length) throw new Error('Nothing to update');
  return fields;
};

// ---------- mms_campaigns ----------

const mmsCreateFields = (body) => compact({
  name: requireText(body.name, 'name', 120),
  message: requireText(body.message, 'message', 1600),
  media_url: optionalText(body.media_url, 'media_url', 2048),
  media_type: optionalText(body.media_type, 'media_type', 80),
  audience: requireObjectOrArray(body.audience, 'audience')
});

const mmsUpdateFields = (body) => {
  const fields = compact({
    name: optionalText(body.name, 'name', 120),
    message: optionalText(body.message, 'message', 1600),
    media_url: optionalText(body.media_url, 'media_url', 2048),
    media_type: optionalText(body.media_type, 'media_type', 80),
    audience: body.audience === undefined ? undefined : requireObjectOrArray(body.audience, 'audience')
  });
  if (!Object.keys(fields).length) throw new Error('Nothing to update');
  return fields;
};

// ---------- push_campaigns ----------

const pushCreateFields = (body) => compact({
  name: requireText(body.name, 'name', 120),
  title: requireText(body.title, 'title', 120),
  message: requireText(body.message, 'message', 500),
  image_url: optionalText(body.image_url, 'image_url', 2048),
  action_url: optionalText(body.action_url, 'action_url', 2048),
  audience: requireObjectOrArray(body.audience, 'audience')
});

const pushUpdateFields = (body) => {
  const fields = compact({
    name: optionalText(body.name, 'name', 120),
    title: optionalText(body.title, 'title', 120),
    message: optionalText(body.message, 'message', 500),
    image_url: optionalText(body.image_url, 'image_url', 2048),
    action_url: optionalText(body.action_url, 'action_url', 2048),
    audience: body.audience === undefined ? undefined : requireObjectOrArray(body.audience, 'audience')
  });
  if (!Object.keys(fields).length) throw new Error('Nothing to update');
  return fields;
};

// One row per channel the routes use to stay DRY instead of writing four near-identical files.
// tenantColumn differs on purpose: sms/wa use tenant_id, mms/push use tenant (see note above).
const CHANNELS = {
  sms: { table: 'sms_campaigns', tenantColumn: 'tenant_id', createFields: smsCreateFields, updateFields: smsUpdateFields },
  wa: { table: 'wa_campaigns', tenantColumn: 'tenant_id', createFields: waCreateFields, updateFields: waUpdateFields },
  mms: { table: 'mms_campaigns', tenantColumn: 'tenant', createFields: mmsCreateFields, updateFields: mmsUpdateFields },
  push: { table: 'push_campaigns', tenantColumn: 'tenant', createFields: pushCreateFields, updateFields: pushUpdateFields }
};

// Only draft campaigns may be sent; only sms/wa have a distinct "sending" in-flight state before
// "sent" because only they have both launched_at and finished_at columns. mms/push only have
// sent_at, so for them "send" is a single step straight to 'sent'.
const launchFields = (channel, status, now = new Date()) => {
  if (status !== 'draft') throw new Error('Only a draft campaign can be sent');
  if (channel === 'sms' || channel === 'wa') return { status: 'sending', launched_at: now.toISOString() };
  return { status: 'sent', sent_at: now.toISOString() };
};

// Closes out an sms/wa campaign that was launched (status 'sending'). mms/push have no equivalent
// second step, so this is not offered for them.
const finishFields = (status, now = new Date()) => {
  if (status !== 'sending') throw new Error('Only a sending campaign can be marked finished');
  return { status: 'sent', finished_at: now.toISOString() };
};

module.exports = { CHANNELS, launchFields, finishFields };
