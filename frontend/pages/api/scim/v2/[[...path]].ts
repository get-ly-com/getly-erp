import type { NextApiRequest, NextApiResponse } from 'next';

// SCIM 2.0 endpoint for identity providers (Google Workspace, Microsoft Entra ID, Okta).
//   Base URL: https://<host>/api/scim/v2      Auth: Authorization: Bearer gly_scim_...
//   /ServiceProviderConfig, /ResourceTypes, /Schemas   discovery (no token needed)
//   /Users                GET (filter userName eq / externalId eq, startIndex, count), POST
//   /Users/<id>           GET, PUT, PATCH, DELETE
//   /Groups               not supported (an empty list, 501 for changes)
// Every user call goes to public.scim_call (migration 922f), which checks the hashed token and provisions people
// through the existing invite and remove functions. Nothing here creates a login or any outside account.

export const config = { api: { bodyParser: false } };

const BASE = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
const KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';
const MAX_BODY = 512 * 1024;
const TOKEN = /^Bearer\s+(gly_scim_[0-9a-f]{64})\s*$/i;
const ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ERROR_SCHEMA = 'urn:ietf:params:scim:api:messages:2.0:Error';

const send = (res: NextApiResponse, status: number, body?: unknown) => {
  res.setHeader('Cache-Control', 'no-store');
  if (status === 204 || body === undefined || body === null) return res.status(status).end();
  res.setHeader('Content-Type', 'application/scim+json; charset=utf-8');
  return res.status(status).send(JSON.stringify(body));
};
const fail = (res: NextApiResponse, status: number, detail: string, scimType?: string) =>
  send(res, status, { schemas: [ERROR_SCHEMA], status: String(status), detail, ...(scimType ? { scimType } : {}) });

const readBody = (req: NextApiRequest) => new Promise<string>((resolve, reject) => {
  let size = 0;
  const chunks: Buffer[] = [];
  req.on('data', (c: Buffer) => {
    size += c.length;
    if (size > MAX_BODY) { reject(new Error('too_large')); req.destroy(); return; }
    chunks.push(c);
  });
  req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
  req.on('error', reject);
});

const baseUrl = (req: NextApiRequest) => {
  const proto = String(req.headers['x-forwarded-proto'] || '').split(',')[0].trim() || (process.env.NODE_ENV === 'production' ? 'https' : 'http');
  const host = String(req.headers['x-forwarded-host'] || req.headers.host || '').split(',')[0].trim();
  return /^[a-z0-9.:-]+$/i.test(host) ? `${proto === 'http' ? 'http' : 'https'}://${host}/api/scim/v2` : '';
};

async function scimCall(token: string, op: string, id: string | null, data: Record<string, unknown>) {
  if (!BASE || !KEY) return { status: 503, body: { schemas: [ERROR_SCHEMA], status: '503', detail: 'Provisioning isn’t set up on this server' } };
  try {
    const response = await fetch(`${BASE}/rest/v1/rpc/scim_call`, {
      method: 'POST',
      headers: {
        apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json',
        'Content-Profile': 'public', 'Accept-Profile': 'public', Accept: 'application/json'
      },
      body: JSON.stringify({ p_token: token, p_op: op, p_id: id, p_data: data }),
      signal: AbortSignal.timeout(15000)
    });
    if (!response.ok) return { status: 502, body: { schemas: [ERROR_SCHEMA], status: '502', detail: 'Provisioning is busy. Try again.' } };
    const result = await response.json();
    return { status: Number(result?.status) || 500, body: result?.body ?? null };
  } catch {
    return { status: 502, body: { schemas: [ERROR_SCHEMA], status: '502', detail: 'Provisioning is busy. Try again.' } };
  }
}

const SERVICE_CONFIG = (base: string) => ({
  schemas: ['urn:ietf:params:scim:schemas:core:2.0:ServiceProviderConfig'],
  documentationUri: base ? base.replace(/\/api\/scim\/v2$/, '/dashboard/setup/provisioning') : undefined,
  patch: { supported: true }, bulk: { supported: false, maxOperations: 0, maxPayloadSize: 0 },
  filter: { supported: true, maxResults: 200 }, changePassword: { supported: false }, sort: { supported: false }, etag: { supported: false },
  authenticationSchemes: [{ type: 'oauthbearertoken', name: 'Bearer token', description: 'The provisioning token made in Get-ly under Setup > User provisioning', primary: true }],
  meta: { resourceType: 'ServiceProviderConfig', location: `${base}/ServiceProviderConfig` }
});
const USER_RESOURCE = (base: string) => ({
  schemas: ['urn:ietf:params:scim:schemas:core:2.0:ResourceType'], id: 'User', name: 'User', endpoint: '/Users',
  description: 'A person in the company', schema: 'urn:ietf:params:scim:schemas:core:2.0:User',
  meta: { resourceType: 'ResourceType', location: `${base}/ResourceTypes/User` }
});
const USER_SCHEMA = (base: string) => ({
  schemas: ['urn:ietf:params:scim:schemas:core:2.0:Schema'], id: 'urn:ietf:params:scim:schemas:core:2.0:User', name: 'User', description: 'A person in the company',
  attributes: [
    { name: 'userName', type: 'string', multiValued: false, required: true, caseExact: false, mutability: 'readWrite', returned: 'default', uniqueness: 'server', description: 'Work email address' },
    { name: 'externalId', type: 'string', multiValued: false, required: false, caseExact: true, mutability: 'readWrite', returned: 'default', uniqueness: 'none' },
    { name: 'name', type: 'complex', multiValued: false, required: false, mutability: 'readWrite', returned: 'default', subAttributes: [
      { name: 'givenName', type: 'string', multiValued: false, required: false, mutability: 'readWrite', returned: 'default' },
      { name: 'familyName', type: 'string', multiValued: false, required: false, mutability: 'readWrite', returned: 'default' }] },
    { name: 'displayName', type: 'string', multiValued: false, required: false, mutability: 'readWrite', returned: 'default' },
    { name: 'active', type: 'boolean', multiValued: false, required: false, mutability: 'readWrite', returned: 'default', description: 'Turning this off removes the person from the company' },
    { name: 'emails', type: 'complex', multiValued: true, required: false, mutability: 'readWrite', returned: 'default', subAttributes: [
      { name: 'value', type: 'string', multiValued: false, required: false, mutability: 'readWrite', returned: 'default' },
      { name: 'type', type: 'string', multiValued: false, required: false, mutability: 'readWrite', returned: 'default' },
      { name: 'primary', type: 'boolean', multiValued: false, required: false, mutability: 'readWrite', returned: 'default' }] }
  ],
  meta: { resourceType: 'Schema', location: `${base}/Schemas/urn:ietf:params:scim:schemas:core:2.0:User` }
});
const list = (resources: unknown[]) => ({
  schemas: ['urn:ietf:params:scim:api:messages:2.0:ListResponse'], totalResults: resources.length, startIndex: 1, itemsPerPage: resources.length, Resources: resources
});

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const parts = (Array.isArray(req.query.path) ? req.query.path : req.query.path ? [String(req.query.path)] : []).map((p) => decodeURIComponent(p));
  const [resource = '', id = null, ...rest] = parts;
  const method = (req.method || 'GET').toUpperCase();
  const base = baseUrl(req);

  // Discovery, no token needed
  if (resource === 'ServiceProviderConfig' && method === 'GET') return send(res, 200, SERVICE_CONFIG(base));
  if (resource === 'ResourceTypes' && method === 'GET') return id ? (id === 'User' ? send(res, 200, USER_RESOURCE(base)) : fail(res, 404, 'Not found')) : send(res, 200, list([USER_RESOURCE(base)]));
  if (resource === 'Schemas' && method === 'GET') {
    if (!id) return send(res, 200, list([USER_SCHEMA(base)]));
    return id === 'urn:ietf:params:scim:schemas:core:2.0:User' ? send(res, 200, USER_SCHEMA(base)) : fail(res, 404, 'Not found');
  }

  const auth = String(req.headers.authorization || '');
  const match = TOKEN.exec(auth);
  if (!match) {
    res.setHeader('WWW-Authenticate', 'Bearer realm="Get-ly SCIM"');
    return fail(res, 401, 'Send the provisioning token from Get-ly as a bearer token');
  }
  const token = match[1].toLowerCase();

  if (resource === 'Groups') {
    if (method === 'GET') return send(res, 200, list([]));
    return fail(res, 501, 'Groups are not supported. Assign people to the app instead.');
  }
  if (resource !== 'Users' || rest.length > 0) return fail(res, 404, 'Not found');
  if (id !== null && !ID.test(id)) return fail(res, 404, 'User not found');

  let body: Record<string, unknown> = {};
  if (['POST', 'PUT', 'PATCH'].includes(method)) {
    let raw = '';
    try { raw = await readBody(req); } catch { return fail(res, 413, 'The request is too large'); }
    try { body = raw ? JSON.parse(raw) : {}; } catch { return fail(res, 400, 'The body must be JSON', 'invalidSyntax'); }
    if (!body || typeof body !== 'object' || Array.isArray(body)) return fail(res, 400, 'The body must be a JSON object', 'invalidSyntax');
  }

  let op = '';
  const data: Record<string, unknown> = { _base: base || null };
  if (method === 'GET' && !id) {
    op = 'list';
    data.filter = typeof req.query.filter === 'string' ? req.query.filter.slice(0, 500) : null;
    data.startIndex = typeof req.query.startIndex === 'string' ? req.query.startIndex.replace(/\D/g, '').slice(0, 9) || null : null;
    data.count = typeof req.query.count === 'string' ? req.query.count.replace(/\D/g, '').slice(0, 9) || null : null;
  } else if (method === 'GET') op = 'get';
  else if (method === 'POST' && !id) { op = 'create'; data.body = body; }
  else if (method === 'PUT' && id) { op = 'replace'; data.body = body; }
  else if (method === 'PATCH' && id) { op = 'patch'; data.body = body; }
  else if (method === 'DELETE' && id) op = 'delete';
  else {
    res.setHeader('Allow', id ? 'GET, PUT, PATCH, DELETE' : 'GET, POST');
    return fail(res, 405, 'Method not allowed');
  }

  const result = await scimCall(token, op, id, data);
  if (result.status === 201 && result.body && typeof result.body === 'object' && (result.body as any).meta?.location) {
    res.setHeader('Location', (result.body as any).meta.location);
  }
  return send(res, result.status, result.body);
}
