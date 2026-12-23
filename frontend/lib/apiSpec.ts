// One description of the public developer API (api-gateway /api/v1 and integrations.api_* in
// the database). The public docs page and /api/openapi both come from this, so they never drift.

export type Field = { name: string; type: 'string' | 'number' | 'boolean' | 'uuid' | 'date' | 'datetime'; note?: string };
export type Resource = { name: string; label: string; writable: boolean; fields: Field[] };

const f = (name: string, type: Field['type'] = 'string', note?: string): Field => ({ name, type, note });
const stamps = [f('created_at', 'datetime'), f('updated_at', 'datetime')];

export const RESOURCES: Resource[] = [
  {
    name: 'contacts', label: 'CRM contacts', writable: true,
    fields: [f('id', 'uuid'), f('name'), f('email'), f('phone'), f('job_title'), f('company_id', 'uuid'), f('source'), ...stamps]
  },
  {
    name: 'invoices', label: 'Invoices', writable: false,
    fields: [f('id', 'uuid'), f('invoice_number'), f('status', 'string', 'draft, sent, partial, paid, void'), f('customer_id', 'uuid'),
      f('customer_name'), f('invoice_date', 'date'), f('due_date', 'date'), f('currency'), f('subtotal', 'number'),
      f('tax_amount', 'number'), f('amount', 'number'), f('amount_paid', 'number'), f('amount_credited', 'number'),
      f('paid_at', 'datetime'), ...stamps]
  },
  {
    name: 'items', label: 'Stock items', writable: false,
    fields: [f('id', 'uuid'), f('sku'), f('name'), f('quantity', 'number'), f('price', 'number'), f('reorder_level', 'number'), ...stamps]
  },
  {
    name: 'leads', label: 'Leads', writable: true,
    fields: [f('id', 'uuid'), f('name'), f('email'), f('phone'), f('company_name'), f('job_title'), f('source'), f('campaign'),
      f('status', 'string', 'new, working, disqualified, converted'), f('score', 'number'), f('converted_contact_id', 'uuid'),
      f('converted_at', 'datetime'), ...stamps]
  },
  {
    name: 'deals', label: 'Deals', writable: false,
    fields: [f('id', 'uuid'), f('title'), f('value', 'number'), f('stage'), f('status', 'string', 'open, won, lost'),
      f('contact_id', 'uuid'), f('company_id', 'uuid'), f('expected_close', 'date'), f('closed_at', 'datetime'), ...stamps]
  },
  {
    name: 'bookings', label: 'Bookings', writable: false,
    fields: [f('id', 'uuid'), f('status', 'string', 'booked, cancelled'), f('starts_at', 'datetime'), f('ends_at', 'datetime'), f('service'),
      f('staff_id', 'uuid'), f('customer_name'), f('customer_email'), f('customer_phone'), f('location_type'), f('attendance', 'string', 'attended, no_show'),
      f('contact_id', 'uuid'), f('invoice_id', 'uuid'), f('source'), f('created_at', 'datetime')]
  }
];

export const WRITE_FIELDS: Record<string, Field[]> = {
  contacts: [f('name', 'string', 'or first_name and last_name'), f('email'), f('phone'), f('job_title'), f('source')],
  leads: [f('name', 'string', 'or first_name and last_name'), f('email', 'string', 'email or phone needed'), f('phone'),
    f('company'), f('job_title'), f('message'), f('source'), f('campaign')]
};

export const LIST_PARAMS = [
  { name: 'limit', note: '1 to 100, default 25' },
  { name: 'offset', note: 'Skip this many records; use next_offset from the last page' }
];

export const ERRORS = [
  [400, 'The body isn’t valid JSON'],
  [401, 'The key is missing, wrong, expired or revoked'],
  [402, 'Payment needed (paid plans, not live yet)'],
  [403, 'The key can only read, or can’t use that resource'],
  [404, 'No such resource or record'],
  [405, 'That resource can’t be changed through the API'],
  [422, 'A field is missing or not valid; the message says which'],
  [429, 'Too many requests. Wait a minute (or until tomorrow for the daily limit)']
] as const;

export const EVENTS = [
  { name: 'invoice.created', when: 'An invoice is created', fields: 'id, invoice_number, status, customer_id, amount, currency, invoice_date, due_date' },
  { name: 'invoice.paid', when: 'An invoice is paid in full', fields: 'The invoice fields plus amount_paid, paid_at' },
  { name: 'bill.created', when: 'A supplier bill is recorded', fields: 'id, bill_number, vendor_id, vendor_ref, status, amount, currency, bill_date, due_date' },
  { name: 'agent.proposal', when: 'A ErpJoy agent proposes an action for approval', fields: 'id, title, category, summary, expected_impact, effort, source, status, expires_at, created_at' },
  { name: 'contact.created', when: 'A CRM contact is added', fields: 'id, name, email, company_id, source' },
  { name: 'lead.created', when: 'A lead is added', fields: 'id, name, email, company_name, source, status, from_form' },
  { name: 'deal.won', when: 'A deal moves to a won stage', fields: 'id, title, value, stage_id, stage, contact_id, company_id, closed_at' },
  { name: 'deal.lost', when: 'A deal moves to a lost stage', fields: 'The deal fields plus lost_reason' },
  { name: 'leave.approved', when: 'Leave is approved', fields: 'id, employee_id, leave_type_id, start_date, end_date, half_day, days' },
  { name: 'payrun.approved', when: 'A pay run is approved', fields: 'id, run_number, period_start, period_end, pay_date, gross, deductions, net, employer_costs' },
  { name: 'booking.created', when: 'A booking is made', fields: 'id, service_id, service, staff_id, starts_at, ends_at, status, source, contact_id, customer_name, customer_email' },
  { name: 'booking.cancelled', when: 'A booking is cancelled', fields: 'The booking fields (without customer name and email) plus cancelled_at' },
  { name: 'chat.started', when: 'A website visitor starts a chat', fields: 'id, status, started_on, created_at, lead_id, contact_id, campaign' },
  { name: 'chat.handed_over', when: 'A chat first asks for a person', fields: 'The chat fields plus assigned_to, handed_over_at' },
  { name: 'social.posted', when: 'A social post is posted on every account', fields: 'id, title, campaign, tags, link_url, scheduled_at, posted_at, targets' }
];

export const apiBase = () => `${process.env.NEXT_PUBLIC_API_BASE_URL || 'https://app.erpjoy.com'}/api/v1`;

const schemaOf = (fields: Field[]) => ({
  type: 'object',
  properties: Object.fromEntries(fields.map((x) => [x.name, {
    type: x.type === 'uuid' || x.type === 'date' || x.type === 'datetime' ? 'string' : x.type,
    ...(x.type === 'uuid' ? { format: 'uuid' } : x.type === 'date' ? { format: 'date' } : x.type === 'datetime' ? { format: 'date-time' } : {}),
    ...(x.note ? { description: x.note } : {})
  }]))
});

const errorResponses = Object.fromEntries(ERRORS.map(([code, text]) => [String(code), { description: text, content: { 'application/json': { schema: { $ref: '#/components/schemas/Error' } } } }]));

// OpenAPI 3.1 document for the same API
export function openApi() {
  const paths: Record<string, any> = {};
  for (const r of RESOURCES) {
    const ref = { $ref: `#/components/schemas/${r.name}` };
    paths[`/${r.name}`] = {
      get: {
        summary: `List ${r.label.toLowerCase()}`, tags: [r.label], operationId: `list_${r.name}`,
        parameters: LIST_PARAMS.map((p) => ({ name: p.name, in: 'query', required: false, description: p.note, schema: { type: 'integer' } })),
        responses: {
          200: { description: 'A page of records', content: { 'application/json': { schema: { type: 'object', properties: {
            object: { const: 'list' }, resource: { const: r.name }, data: { type: 'array', items: ref },
            limit: { type: 'integer' }, offset: { type: 'integer' }, has_more: { type: 'boolean' }, next_offset: { type: ['integer', 'null'] } } } } } },
          ...errorResponses
        }
      },
      ...(r.writable ? {
        post: {
          summary: `Add ${r.label.toLowerCase().replace(/s$/, '')}`, tags: [r.label], operationId: `create_${r.name}`,
          description: 'Needs a read-and-write key. Sending the same person twice is safe: you get 200 with created false and the existing record. Send an Idempotency-Key header to make retries safe.',
          parameters: [{ name: 'Idempotency-Key', in: 'header', required: false, schema: { type: 'string' } }],
          requestBody: { required: true, content: { 'application/json': { schema: schemaOf(WRITE_FIELDS[r.name]) } } },
          responses: {
            201: { description: 'Created', content: { 'application/json': { schema: { type: 'object', properties: { created: { const: true }, data: ref } } } } },
            200: { description: 'Already there', content: { 'application/json': { schema: { type: 'object', properties: { created: { const: false }, data: ref } } } } },
            ...errorResponses
          }
        }
      } : {})
    };
    paths[`/${r.name}/{id}`] = {
      get: {
        summary: `Get one ${r.label.toLowerCase().replace(/s$/, '')}`, tags: [r.label], operationId: `get_${r.name}`,
        parameters: [{ name: 'id', in: 'path', required: true, schema: { type: 'string', format: 'uuid' } }],
        responses: { 200: { description: 'The record', content: { 'application/json': { schema: ref } } }, ...errorResponses }
      }
    };
  }
  return {
    openapi: '3.1.0',
    info: { title: 'ErpJoy API', version: '1.0.0', description: 'Read a company’s records and add contacts and leads. Each key belongs to one company; a sandbox key belongs to its own empty sandbox company.' },
    servers: [{ url: apiBase() }],
    security: [{ bearer: [] }],
    paths,
    webhooks: Object.fromEntries(EVENTS.map((e) => [e.name, {
      post: {
        summary: e.when, description: `data: ${e.fields}. Signed with X-Webhook-Signature: sha256=hex(HMAC_SHA256(secret, "<X-Webhook-Timestamp>.<raw body>")).`,
        requestBody: { content: { 'application/json': { schema: { $ref: '#/components/schemas/Event' } } } },
        responses: { 200: { description: 'Any 2xx marks the delivery done; anything else is retried' } }
      }
    }])),
    components: {
      securitySchemes: { bearer: { type: 'http', scheme: 'bearer', description: 'An API key that starts gk_' } },
      schemas: {
        ...Object.fromEntries(RESOURCES.map((r) => [r.name, schemaOf(r.fields)])),
        Error: { type: 'object', properties: { error: { type: 'string' } } },
        Event: { type: 'object', properties: { id: { type: 'string', format: 'uuid' }, event: { type: 'string' }, company_id: { type: 'string', format: 'uuid' }, created_at: { type: 'string', format: 'date-time' }, data: { type: 'object' } } }
      }
    }
  };
}
