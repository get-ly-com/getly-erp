try {
  require('dotenv').config();
} catch (e) {
  console.log('Note: dotenv not available, using environment variables directly');
}
const express = require('express');
const httpProxy = require('express-http-proxy');
const cors = require('cors');
const morgan = require('morgan');
const helmet = require('helmet');
const rateLimit = require('express-rate-limit');
const { createClient } = require('@supabase/supabase-js');
const crypto = require('crypto');
const http = require('http');

const app = express();
const PORT = process.env.PORT || 3000;

const allowedOrigins = (process.env.ALLOWED_ORIGINS || 'http://localhost:3100')
  .split(',')
  .map((origin) => origin.trim());

// Railway terminates TLS in front of the gateway
app.set('trust proxy', 1);

// Middleware
app.use(helmet());
app.use(cors({ origin: allowedOrigins, allowedHeaders: ['Authorization', 'Content-Type', 'X-Company', 'Idempotency-Key'], exposedHeaders: ['Idempotent-Replayed'] }));
// Secret links (incoming webhooks, calendar feeds, visitors' booking links) must never reach the logs
const SECRET_PATHS = /^(\/api\/hooks\/in\/|\/api\/book\/feed\/|\/api\/book\/cancel\/|\/api\/pay\/)[^/?]+/;
// WhatsApp's verify handshake carries the verify token in the query, so the whole address is hidden
const safePath = (path) => path.replace(SECRET_PATHS, '$1[hidden]').replace(/^\/api\/whatsapp\/.*/, '/api/whatsapp/[hidden]');
morgan.token('safe-url', (req) => safePath(req.originalUrl || req.url));
app.use(morgan(':remote-addr - :remote-user [:date[clf]] ":method :safe-url HTTP/:http-version" :status :res[content-length] ":referrer" ":user-agent"'));
// Per address. A whole office shares one address, and the inbox and alerts check in every few seconds,
// so this leaves room for a team of about 40 people.
app.use(rateLimit({ windowMs: 60 * 1000, limit: 1200, standardHeaders: true, legacyHeaders: false }));

// Request logging
app.use((req, res, next) => {
  console.log(`[${new Date().toISOString()}] ${req.method} ${safePath(req.path)}`);
  next();
});

// Queries run as the signed-in user, so database policies apply to them
const supabaseFor = (token) =>
  createClient(process.env.SUPABASE_URL, process.env.SUPABASE_ANON_KEY, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false, autoRefreshToken: false }
  });

// Sign-in tokens are checked here against the project's public signing keys, so most requests
// skip a round trip to the auth server. Tokens signed some other way still go to the auth server.
const AUTH_URL = `${(process.env.SUPABASE_URL || '').replace(/\/+$/, '')}/auth/v1`;
const JWKS_URL = `${AUTH_URL}/.well-known/jwks.json`;
const ISSUER = AUTH_URL;
let signingKeys = { at: 0, keys: new Map() };
let lastForcedKeyLoad = 0;

const loadSigningKeys = async (force = false) => {
  if (!force && Date.now() - signingKeys.at < 10 * 60 * 1000) return signingKeys.keys;
  const response = await fetch(JWKS_URL, { signal: AbortSignal.timeout(3000) });
  if (!response.ok) throw new Error('Signing keys unavailable');
  const { keys = [] } = await response.json();
  const found = new Map();
  for (const jwk of keys) {
    if (jwk.kid && jwk.alg === 'ES256') found.set(jwk.kid, crypto.createPublicKey({ key: jwk, format: 'jwk' }));
  }
  signingKeys = { at: Date.now(), keys: found };
  return found;
};

const decodePart = (part) => JSON.parse(Buffer.from(part, 'base64url').toString('utf8'));

// Returns the user for a valid token, null for a bad one, or undefined when it can't be checked here
const verifyLocally = async (token) => {
  const parts = token.split('.');
  if (parts.length !== 3) return undefined;
  let header;
  let claims;
  try {
    header = decodePart(parts[0]);
    claims = decodePart(parts[1]);
  } catch {
    return undefined;
  }
  if (!header || typeof header !== 'object' || !claims || typeof claims !== 'object') return undefined;
  if (header.alg !== 'ES256' || !header.kid) return undefined;

  let keys = await loadSigningKeys().catch(() => null);
  // An unknown key id fetches the keys again at most once a minute, so made-up ids can't flood the auth server
  if (keys && !keys.has(header.kid) && Date.now() - lastForcedKeyLoad > 60 * 1000) {
    lastForcedKeyLoad = Date.now();
    keys = await loadSigningKeys(true).catch(() => null);
  }
  const key = keys?.get(header.kid);
  if (!key) return undefined;

  const signed = crypto.verify('sha256', Buffer.from(`${parts[0]}.${parts[1]}`), { key, dsaEncoding: 'ieee-p1363' },
    Buffer.from(parts[2], 'base64url'));
  if (!signed || !(claims.exp > Math.floor(Date.now() / 1000))) return null;
  // Anything unexpected in a correctly signed token is left to the auth server to decide
  if (claims.iss !== ISSUER || claims.aud !== 'authenticated' || claims.role !== 'authenticated' || !claims.sub) {
    return undefined;
  }
  return { id: claims.sub, email: claims.email };
};

const requireUser = async (req, res, next) => {
  const [scheme, token] = (req.headers.authorization || '').split(' ');
  if (scheme !== 'Bearer' || !token) {
    return res.status(401).json({ error: 'Sign in required' });
  }

  try {
    const db = supabaseFor(token);
    let user = await verifyLocally(token);
    if (user === undefined) {
      const { data, error } = await db.auth.getUser(token);
      user = error || !data.user ? null : data.user;
    }
    if (!user) {
      return res.status(401).json({ error: 'Sign in required' });
    }
    req.user = user;
    req.db = db;
    next();
  } catch (error) {
    next(error);
  }
};

// Companies a person belongs to change rarely, so they're kept for a short while. Every page
// makes several requests, and this saves a database round trip on each. Data access is still
// checked by the database on every query.
const MEMBERSHIP_TTL = 30 * 1000;
const membershipCache = new Map();
const forgetMemberships = () => membershipCache.clear();

const findMemberships = async (req) => {
  const cached = membershipCache.get(req.user.id);
  if (cached && Date.now() - cached.at < MEMBERSHIP_TTL) return cached.rows;

  const { data, error } = await req.db
    .from('tenant_members')
    .select('role, tenant:tenants(id, name)')
    .eq('user_id', req.user.id)
    .order('created_at');

  if (error) throw error;
  const rows = data || [];
  if (membershipCache.size > 5000) membershipCache.clear();
  membershipCache.set(req.user.id, { at: Date.now(), rows });
  return rows;
};

// The client may pick a company, but only one of its own memberships. A pick that no longer
// matches is refused, so a write can never land in a different company from the one on screen.
const requireTenant = async (req, res, next) => {
  try {
    const memberships = await findMemberships(req);
    if (memberships.length === 0) {
      return res.status(403).json({ error: 'Create a company first' });
    }
    const chosen = req.headers['x-company'];
    const membership = chosen ? memberships.find(({ tenant }) => tenant.id === chosen) : memberships[0];
    if (!membership) {
      return res.status(403).json({ error: 'You no longer have access to that company' });
    }
    req.tenantId = membership.tenant.id;
    next();
  } catch (error) {
    next(error);
  }
};

// Account
app.get('/api/me', requireUser, async (req, res, next) => {
  try {
    const memberships = await findMemberships(req);
    const membership = memberships.find(({ tenant }) => tenant.id === req.headers['x-company']) || memberships[0];
    res.json({
      user: { id: req.user.id, email: req.user.email },
      tenant: membership ? { ...membership.tenant, role: membership.role } : null,
      tenants: memberships.map(({ tenant, role }) => ({ ...tenant, role }))
    });
  } catch (error) {
    next(error);
  }
});

// Auth Login Endpoint
app.post('/api/auth/login', express.json(), async (req, res, next) => {
  try {
    const { email, password } = req.body;

    if (!email || !password) {
      return res.status(400).json({ error: 'Email and password required' });
    }

    const db = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_ANON_KEY, {
      auth: { persistSession: false, autoRefreshToken: false }
    });

    // Authenticate with Supabase
    const { data, error } = await db.auth.signInWithPassword({
      email,
      password
    });

    if (error) {
      return res.status(401).json({ error: error.message || 'Invalid credentials' });
    }

    if (!data.session || !data.user) {
      return res.status(401).json({ error: 'Login failed' });
    }

    // Return session token and user info
    res.json({
      success: true,
      user: {
        id: data.user.id,
        email: data.user.email
      },
      session: {
        access_token: data.session.access_token,
        refresh_token: data.session.refresh_token,
        expires_in: data.session.expires_in,
        expires_at: data.session.expires_at
      }
    });
  } catch (error) {
    next(error);
  }
});

// Admin Seed Data Endpoint (for demo data population)
app.post('/api/admin/seed', express.json(), async (req, res) => {
  // Fail closed: seeding writes with the service role key, so it is off
  // unless ADMIN_SEED_KEY is set and the caller sends the same value.
  const adminKey = process.env.ADMIN_SEED_KEY;
  const providedKey = req.headers['x-admin-key'];
  const a = Buffer.from(typeof providedKey === 'string' ? providedKey : '');
  const b = Buffer.from(adminKey || '');
  if (!adminKey || a.length !== b.length || !require('crypto').timingSafeEqual(a, b)) {
    return res.status(403).json({ error: 'Admin key required' });
  }

  try {
    const db = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.SUPABASE_ANON_KEY, {
      auth: { persistSession: false, autoRefreshToken: false }
    });

    console.log('🌱 Starting demo data seeding...');

    // 1. Create demo tenant
    const { data: tenant, error: tenantError } = await db
      .from('tenants')
      .insert([{ name: 'Demo Company', country_id: 1, timezone: 'UTC' }])
      .select()
      .single();

    if (tenantError && !tenantError.message.includes('duplicate')) {
      throw tenantError;
    }

    const tenantId = tenant?.id || (await db
      .from('tenants')
      .select('id')
      .eq('name', 'Demo Company')
      .single()).data?.id;

    console.log('✅ Demo Company created:', tenantId);

    // 2. Seed sample projects
    const projects = [];
    for (let i = 1; i <= 10; i++) {
      projects.push({
        tenant_id: tenantId,
        name: `Demo Project ${i}`,
        status: ['planning', 'in_progress', 'completed'][i % 3],
        budget: Math.random() * 500000,
        priority: ['low', 'medium', 'high'][i % 3]
      });
    }

    const { data: projectsData } = await db.from('projects').insert(projects).select();
    console.log('✅ Projects created:', projectsData?.length || 0);

    // 3. Seed inventory
    const inventory = [];
    for (let i = 1; i <= 15; i++) {
      inventory.push({
        tenant_id: tenantId,
        name: `Product ${i}`,
        sku: `SKU-${String(i).padStart(5, '0')}`,
        quantity: Math.floor(Math.random() * 1000) + 10,
        price: Math.random() * 1000,
        category: ['Electronics', 'Software', 'Services'][i % 3]
      });
    }

    const { data: inventoryData } = await db.from('inventory_items').insert(inventory).select().catch(() => ({ data: [] }));
    console.log('✅ Inventory items created:', inventoryData?.length || 0);

    // 4. Seed team members
    const teamMembers = [];
    const names = ['John', 'Jane', 'Bob', 'Alice', 'Charlie'];
    for (let i = 1; i <= 10; i++) {
      teamMembers.push({
        tenant_id: tenantId,
        first_name: names[i % 5],
        last_name: 'Demo',
        email: `team${i}@demo.get-ly.com`,
        role: ['Manager', 'Sales', 'Support'][i % 3],
        status: 'active'
      });
    }

    const { data: teamData } = await db.from('team_members').insert(teamMembers).select().catch(() => ({ data: [] }));
    console.log('✅ Team members created:', teamData?.length || 0);

    console.log('✅ Demo data seeding complete!');

    res.json({
      success: true,
      message: 'Demo data seeded successfully',
      company: { id: tenantId, name: 'Demo Company' },
      stats: {
        projects: projectsData?.length || 0,
        inventory: inventoryData?.length || 0,
        team: teamData?.length || 0
      }
    });
  } catch (error) {
    console.error('❌ Seeding error:', error);
    res.status(500).json({ error: error.message });
  }
});

app.post('/api/tenants', requireUser, express.json(), async (req, res) => {
  const { data, error } = await req.db.rpc('create_tenant', { company_name: req.body?.name });
  forgetMemberships();
  if (error) return res.status(400).json({ error: error.message });
  res.status(201).json(data);
});

// Functions that change who belongs to which company
const MEMBERSHIP_CHANGES = new Set(['accept_invite', 'set_member_role', 'remove_member']);

// Runs a database function as the signed-in user. The function checks their role.
const callFunction = async (req, res, name, params, status = 200) => {
  const { data, error } = await req.db.rpc(name, params);
  if (MEMBERSHIP_CHANGES.has(name)) forgetMemberships();
  if (error) return res.status(400).json({ error: error.message });
  res.status(status).json(data ?? { success: true });
};

// Invites waiting for this person's email address
app.get('/api/invites', requireUser, (req, res) => callFunction(req, res, 'my_invites', {}));

app.post('/api/invites/:id/accept', requireUser, (req, res) =>
  callFunction(req, res, 'accept_invite', { p_invite: req.params.id }));

// Team
app.get('/api/team', requireUser, requireTenant, (req, res) =>
  callFunction(req, res, 'team_overview', { p_tenant: req.tenantId }));

app.post('/api/team/invites', requireUser, requireTenant, express.json(), (req, res) =>
  callFunction(req, res, 'invite_member', {
    p_tenant: req.tenantId,
    p_email: req.body?.email,
    p_role: req.body?.role
  }, 201));

app.delete('/api/team/invites/:id', requireUser, requireTenant, (req, res) =>
  callFunction(req, res, 'revoke_invite', { p_tenant: req.tenantId, p_invite: req.params.id }));

app.put('/api/team/members/:id', requireUser, requireTenant, express.json(), (req, res) =>
  callFunction(req, res, 'set_member_role', {
    p_tenant: req.tenantId,
    p_user: req.params.id,
    p_role: req.body?.role
  }));

app.delete('/api/team/members/:id', requireUser, requireTenant, (req, res) =>
  callFunction(req, res, 'remove_member', { p_tenant: req.tenantId, p_user: req.params.id }));

// Public web forms. There is no signed-in user, so each company is found by its private form key.
const formLimit = rateLimit({ windowMs: 60 * 1000, limit: 10, standardHeaders: true, legacyHeaders: false });

const publicDb = () =>
  createClient(process.env.SUPABASE_URL, process.env.SUPABASE_ANON_KEY, {
    auth: { persistSession: false, autoRefreshToken: false }
  });

app.get('/api/forms/:key', async (req, res) => {
  const { data, error } = await publicDb().rpc('form_info', { p_key: req.params.key });
  if (error) return res.status(400).json({ error: 'This form is not available' });
  if (!data) return res.status(404).json({ error: 'This form is not available' });
  res.json(data);
});

app.post('/api/forms/:key', formLimit, express.json({ limit: '16kb' }), async (req, res) => {
  // Real visitors never see the website box, so anything in it came from a bot
  if (req.body?.website) return res.json({ thanks: 'Thank you.' });

  const { data, error } = await publicDb().rpc('capture_lead', {
    p_key: req.params.key,
    p_lead: {
      name: req.body?.name,
      email: req.body?.email,
      phone: req.body?.phone,
      company: req.body?.company,
      message: req.body?.message,
      // From the link the visitor came in by (utm_campaign)
      campaign: typeof req.body?.campaign === 'string' ? req.body.campaign.slice(0, 100) : undefined
    }
  });
  // Only the form's own messages go back to visitors, never database details
  if (error) return res.status(400).json({ error: error.code === 'P0001' ? error.message : 'Could not send the form. Please try again.' });
  res.status(201).json(data);
});

// ---- Public API (Integrations) ----
// Authenticates with a company API key (Authorization: Bearer gk_...), not a signed-in user.
// Every key can read; a key made to "read and write" can also add contacts and leads. The
// database checks the key's hash, picks the company and counts requests; these limits stop
// floods before they reach it. Each request is logged against its key (method, path, status and
// time, never the body). Documented at /saas/integrations/api.
// Incoming webhooks (POST /api/hooks/in/<token>) add leads from other tools; the token decides
// the company.
{
  const crypto = require('crypto');
  const API_RESOURCES = ['contacts', 'invoices', 'items', 'deals', 'leads'];
  const API_WRITABLE = ['contacts', 'leads'];
  const API_KEY = /^gk_[0-9a-f]{48}$/;
  const API_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  const INBOUND_TOKEN = /^ih_[0-9a-f]{48}$/;

  const apiKeyOf = (req) => {
    const [scheme, key] = (req.headers.authorization || '').split(' ');
    return scheme === 'Bearer' && API_KEY.test(key || '') ? key : null;
  };

  // A company can have its own per-minute limit (integrations.api_cap_overrides.per_minute, set
  // for load-test companies). It is looked up once a minute per key; any problem means 120.
  const DEFAULT_PER_MINUTE = 120;
  const keyRates = new Map();
  const rateOfKey = async (req) => {
    const key = apiKeyOf(req);
    if (!key) return DEFAULT_PER_MINUTE;
    const hash = crypto.createHash('sha256').update(key).digest('hex');
    const cached = keyRates.get(hash);
    if (cached && Date.now() - cached.at < 60 * 1000) return cached.limit;
    let limit = DEFAULT_PER_MINUTE;
    try {
      const { data, error } = await publicDb().schema('integrations').rpc('api_key_rate', { p_key: key });
      if (!error && Number.isInteger(data) && data > 0) limit = data;
    } catch (error) {
      console.error('[public api rate]', error.message);
    }
    if (keyRates.size > 10000) keyRates.clear();
    keyRates.set(hash, { limit, at: Date.now() });
    return limit;
  };

  const perAddress = rateLimit({ windowMs: 60 * 1000, limit: rateOfKey, standardHeaders: true, legacyHeaders: false,
    message: { error: 'Too many requests. Wait a minute and try again.' } });
  const perKey = rateLimit({ windowMs: 60 * 1000, limit: rateOfKey, standardHeaders: true, legacyHeaders: false,
    keyGenerator: (req) => crypto.createHash('sha256').update(req.apiKey).digest('hex'),
    message: { error: 'Too many requests for this API key. Wait a minute and try again.' } });
  const writesPerKey = rateLimit({ windowMs: 60 * 1000, limit: 20, standardHeaders: true, legacyHeaders: false,
    keyGenerator: (req) => crypto.createHash('sha256').update(req.apiKey).digest('hex'),
    message: { error: 'Too many new records for this API key. Wait a minute and try again.' } });

  // After the answer is sent, the request goes into the key's log. A logging problem never
  // changes the answer.
  const logRequest = (req, res) => {
    const started = Date.now();
    res.on('finish', () => {
      try {
        publicDb().schema('integrations').rpc('api_log', {
          p_key: req.apiKey,
          p_method: req.method,
          p_path: req.originalUrl.split('?')[0].slice(0, 200),
          p_status: res.statusCode,
          p_ms: Date.now() - started
        }).then(({ error }) => error && console.error('[public api log]', error.message), () => {});
      } catch (error) {
        console.error('[public api log]', error.message);
      }
    });
  };

  const requireApiKey = (req, res, next) => {
    req.apiKey = apiKeyOf(req);
    if (!req.apiKey) return res.status(401).json({ error: 'Send your API key as: Authorization: Bearer gk_...' });
    logRequest(req, res);
    if (!API_RESOURCES.includes(req.params.resource)) {
      return res.status(404).json({ error: `Unknown resource. Use ${API_RESOURCES.join(', ')}.` });
    }
    next();
  };

  // Free mode: the monthly allowance is a hard cap (429). Paid mode: over the spend limit or an
  // unpaid bill gets 402.
  // If the check itself fails the call goes through (metering still counts it).
  const underSpendLimit = async (req, res, next) => {
    try {
      const { data, error } = await publicDb().schema('integrations').rpc('api_allowed', { p_key: req.apiKey, p_method: req.method });
      if (!error && data && data.allowed === false) return res.status(data.status === 429 ? 429 : 402).json({ error: data.error });
    } catch (error) {
      console.error('[public api spend]', error.message);
    }
    next();
  };

  // A body that isn't valid JSON gets a plain answer instead of the general error page
  const readBody = (parser, message) => (req, res, next) =>
    parser(req, res, (error) => (error ? res.status(400).json({ error: message }) : next()));
  const jsonBody = readBody(express.json({ limit: '16kb' }), 'Send the fields as JSON, up to 16 KB');

  // Database errors named PTxxx carry their own HTTP status and a message meant for the caller
  const sendWrite = (res, { data, error, status }, created) => {
    if (!error) return res.status(created(data) ? 201 : 200).json(data);
    if ([401, 403, 404, 405, 422, 429].includes(status)) return res.status(status).json({ error: error.message });
    console.error('[public api]', error.message);
    res.status(400).json({ error: 'The request could not be completed' });
  };

  const sendApi = (res, { data, error, status }) => {
    if (!error) return res.json(data);
    if ([401, 403, 404, 429].includes(status)) return res.status(status).json({ error: error.message });
    console.error('[public api]', error.message);
    res.status(400).json({ error: 'The request could not be completed' });
  };

  const whole = (value, fallback) => (/^\d{1,7}$/.test(value || '') ? Number(value) : fallback);

  app.get('/api/v1/:resource', perAddress, requireApiKey, underSpendLimit, perKey, async (req, res) => {
    sendApi(res, await publicDb().schema('integrations').rpc('api_list', {
      p_key: req.apiKey,
      p_resource: req.params.resource,
      p_limit: Math.min(whole(req.query.limit, 25), 100),
      p_offset: whole(req.query.offset, 0)
    }));
  });

  app.get('/api/v1/:resource/:id', perAddress, requireApiKey, underSpendLimit, perKey, async (req, res) => {
    if (!API_ID.test(req.params.id)) return res.status(404).json({ error: 'Not found' });
    sendApi(res, await publicDb().schema('integrations').rpc('api_get', {
      p_key: req.apiKey,
      p_resource: req.params.resource,
      p_id: req.params.id
    }));
  });

  // Adds a contact or a lead. 201 when it is new; 200 with the existing record when the email
  // was already there (an open lead gets a note instead of a duplicate).
  app.post('/api/v1/:resource', perAddress, requireApiKey, underSpendLimit, perKey, writesPerKey, jsonBody, async (req, res) => {
    if (!API_WRITABLE.includes(req.params.resource)) {
      return res.status(405).json({ error: 'You can add contacts and leads. Everything else is read-only.' });
    }
    const body = req.body && typeof req.body === 'object' && !Array.isArray(req.body) ? req.body : null;
    if (!body) return res.status(422).json({ error: 'Send the fields as a JSON object' });
    // Idempotency-Key: the same key sent again within 24 hours gets the first answer back
    // (with Idempotent-Replayed: true) instead of a second record.
    const idem = req.get('Idempotency-Key');
    if (idem !== undefined && !/^[A-Za-z0-9_\-:.]{1,255}$/.test(idem)) {
      return res.status(422).json({ error: 'Idempotency-Key can be up to 255 letters, numbers, dashes, underscores, dots or colons' });
    }
    const answer = await publicDb().schema('integrations').rpc('api_create_once', {
      p_key: req.apiKey,
      p_resource: req.params.resource,
      p_data: body,
      p_idem: idem || null
    });
    if (!answer.error && answer.data) {
      if (answer.data.replayed) res.set('Idempotent-Replayed', 'true');
      answer.data = answer.data.response;
    }
    sendWrite(res, answer, (data) => data?.created);
  });

  app.all('/api/v1/*', perAddress, (req, res) =>
    res.status(405).json({ error: 'Use GET to read, or POST to /contacts or /leads to add one.' }));

  // Incoming webhooks. Form posts and JSON are both accepted. Only the database's own messages
  // go back to the sender; an unknown or turned-off address is a plain 404.
  const inboundLimit = rateLimit({ windowMs: 60 * 1000, limit: 30, standardHeaders: true, legacyHeaders: false,
    message: { error: 'Too many requests. Wait a minute and try again.' } });
  const inboundBody = [
    readBody(express.json({ limit: '16kb' }), 'Send the fields as JSON or a form, up to 16 KB'),
    readBody(express.urlencoded({ extended: false, limit: '16kb' }), 'Send the fields as JSON or a form, up to 16 KB')
  ];

  app.post('/api/hooks/in/:token', inboundLimit, ...inboundBody, async (req, res) => {
    if (!INBOUND_TOKEN.test(req.params.token)) return res.status(404).json({ error: 'Not found' });
    const { data, error, status } = await publicDb().schema('integrations').rpc('receive_inbound', {
      p_token: req.params.token,
      p_body: req.body && typeof req.body === 'object' ? req.body : {}
    });
    if (error) {
      if (status === 404) return res.status(404).json({ error: 'Not found' });
      console.error('[incoming webhook]', error.message);
      return res.status(400).json({ error: 'The request could not be completed' });
    }
    const { status: answer = 200, ...rest } = data || {};
    res.status([200, 201, 422, 429].includes(answer) ? answer : 200).json(rest);
  });

  app.all('/api/hooks/in/:token', inboundLimit, (req, res) => res.status(405).json({ error: 'Send leads with POST' }));
}
// ---- End of public API ----

// ---- Public booking pages (Scheduler) ----
// No signed-in user. Each company is found by its private booking key; a visitor's own booking
// by the secret in their cancel link. Only the database's own messages go back to the visitor.
const bookingLimit = rateLimit({ windowMs: 60 * 1000, limit: 10, standardHeaders: true, legacyHeaders: false });
const bookingReadLimit = rateLimit({ windowMs: 60 * 1000, limit: 60, standardHeaders: true, legacyHeaders: false });
const BOOKING_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const BOOKING_KEY = /^[0-9a-f]{32}$/;
const BOOKING_TOKEN = /^[0-9a-f]{64}$/;

const bookingReply = (res, error, fallback) =>
  res.status(400).json({ error: error.code === 'P0001' ? error.message : fallback });

app.get('/api/book/cancel/:token', bookingReadLimit, async (req, res) => {
  if (!BOOKING_TOKEN.test(req.params.token)) return res.status(404).json({ error: 'Booking not found' });
  const { data, error } = await publicDb().rpc('booking_by_token', { p_token: req.params.token });
  if (error) return bookingReply(res, error, 'Booking not found');
  if (!data) return res.status(404).json({ error: 'Booking not found' });
  res.json(data);
});

app.post('/api/book/cancel/:token', bookingLimit, express.json({ limit: '4kb' }), async (req, res) => {
  if (!BOOKING_TOKEN.test(req.params.token)) return res.status(404).json({ error: 'Booking not found' });
  const { data, error } = await publicDb().rpc('cancel_booking_by_token', {
    p_token: req.params.token,
    p_reason: typeof req.body?.reason === 'string' ? req.body.reason.slice(0, 500) : null
  });
  if (error) return bookingReply(res, error, 'Could not cancel. Please try again.');
  res.json(data);
});

// The visitor's booking as a calendar file (.ics) for any calendar app
app.get('/api/book/cancel/:token/ics', bookingReadLimit, async (req, res) => {
  if (!BOOKING_TOKEN.test(req.params.token)) return res.status(404).json({ error: 'Booking not found' });
  const { data, error } = await publicDb().rpc('booking_ics', { p_token: req.params.token });
  if (error || !data) return res.status(404).json({ error: 'Booking not found' });
  res.set({ 'Content-Type': 'text/calendar; charset=utf-8', 'Content-Disposition': 'attachment; filename="booking.ics"', 'Cache-Control': 'no-store' });
  res.send(data);
});

// Free times the visitor can move their booking to (same service, same person)
app.get('/api/book/cancel/:token/slots', bookingReadLimit, async (req, res) => {
  const { from } = req.query;
  const days = Number(req.query.days || 7);
  if (!BOOKING_TOKEN.test(req.params.token) || !/^\d{4}-\d{2}-\d{2}$/.test(from || '')
      || !Number.isInteger(days) || days < 1 || days > 14) {
    return res.status(400).json({ error: 'Choose a date' });
  }
  const { data, error } = await publicDb().rpc('booking_slots_by_token', { p_token: req.params.token, p_from: from, p_days: days });
  if (error) return bookingReply(res, error, 'Could not load times. Please try again.');
  res.json(data);
});

// The visitor moves their booking to another free time
app.post('/api/book/cancel/:token/move', bookingLimit, express.json({ limit: '4kb' }), async (req, res) => {
  const start = req.body?.start;
  if (!BOOKING_TOKEN.test(req.params.token) || typeof start !== 'string' || Number.isNaN(Date.parse(start))) {
    return res.status(400).json({ error: 'Choose a time' });
  }
  const { data, error } = await publicDb().rpc('reschedule_booking_by_token', {
    p_token: req.params.token, p_start: new Date(start).toISOString()
  });
  if (error) return bookingReply(res, error, 'Could not move the booking. Please try again.');
  res.json(data);
});

// A team member's private, read-only calendar feed. Calendar apps can't sign in; the link is the key.
app.get('/api/book/feed/:file', bookingReadLimit, async (req, res) => {
  const token = req.params.file.replace(/\.ics$/, '');
  if (!BOOKING_TOKEN.test(token)) return res.status(404).json({ error: 'Calendar not found' });
  const { data, error } = await publicDb().rpc('staff_feed_ics', { p_token: token });
  if (error || !data) return res.status(404).json({ error: 'Calendar not found' });
  res.set({ 'Content-Type': 'text/calendar; charset=utf-8', 'Cache-Control': 'private, max-age=300' });
  res.send(data);
});

app.get('/api/book/:key', bookingReadLimit, async (req, res) => {
  if (!BOOKING_KEY.test(req.params.key)) return res.status(404).json({ error: 'This booking page is not available' });
  const { data, error } = await publicDb().rpc('booking_page', { p_key: req.params.key });
  if (error || !data) return res.status(404).json({ error: 'This booking page is not available' });
  res.json(data);
});

app.get('/api/book/:key/slots', bookingReadLimit, async (req, res) => {
  const { service, staff, from } = req.query;
  const days = Number(req.query.days || 7);
  if (!BOOKING_KEY.test(req.params.key) || !BOOKING_ID.test(service || '') || (staff && !BOOKING_ID.test(staff))
      || !/^\d{4}-\d{2}-\d{2}$/.test(from || '') || !Number.isInteger(days) || days < 1 || days > 14) {
    return res.status(400).json({ error: 'Choose a service and a date' });
  }
  const { data, error } = await publicDb().rpc('booking_slots', {
    p_key: req.params.key, p_service: service, p_staff: staff || null, p_from: from, p_days: days
  });
  if (error) return bookingReply(res, error, 'Could not load times. Please try again.');
  res.json(data);
});

app.post('/api/book/:key', bookingLimit, express.json({ limit: '16kb' }), async (req, res) => {
  // Real visitors never see the website box, so anything in it came from a bot
  if (req.body?.website) return res.status(201).json({ thanks: 'Thank you.' });

  const { service_id: service, staff_id: staff, start } = req.body || {};
  if (!BOOKING_KEY.test(req.params.key) || !BOOKING_ID.test(service || '') || (staff && !BOOKING_ID.test(staff))
      || typeof start !== 'string' || Number.isNaN(Date.parse(start))) {
    return res.status(400).json({ error: 'Choose a service and a time' });
  }
  const field = (name, max) => (typeof req.body[name] === 'string' ? req.body[name].slice(0, max) : '');
  // The campaign from the page's own link (utm_campaign or ?campaign=). A long one is cut, not refused.
  const campaign = typeof req.body.campaign === 'string'
    ? req.body.campaign.replace(/[\u0000-\u001f\u007f]/g, '').trim().slice(0, 100).trim() : '';
  // Answers to the service's own questions, { question id: answer }. The database checks them.
  const answers = {};
  if (req.body.answers && typeof req.body.answers === 'object' && !Array.isArray(req.body.answers)) {
    for (const [question, answer] of Object.entries(req.body.answers).slice(0, 10)) {
      if (/^[a-z0-9]{6,16}$/.test(question) && typeof answer === 'string') answers[question] = answer.slice(0, 2000);
    }
  }
  const { data, error } = await publicDb().rpc('book_slot', {
    p_key: req.params.key,
    p_service: service,
    p_staff: staff || null,
    p_start: new Date(start).toISOString(),
    p_visitor: { name: field('name', 200), email: field('email', 254), phone: field('phone', 40), notes: field('notes', 2000), campaign, answers }
  });
  if (error) return bookingReply(res, error, 'Could not book. Please try again.');
  res.status(201).json(data);
});
// ---- End of public booking pages ----

// ---- Public customer chat (Chat) ----
// No signed-in user. Each company is found by its private chat key; a visitor's conversation by
// its secret token, which is sent in the body (never the URL) so it stays out of logs. The
// database caps message length and messages per chat and per company each day; these limits stop
// floods before they reach it. Only the database's own messages go back to the visitor.
{
  const crypto = require('crypto');
  const CHAT_KEY = /^[0-9a-f]{32}$/;
  const CHAT_TOKEN = /^[0-9a-f]{64}$/;
  const limitOf = (limit) => rateLimit({ windowMs: 60 * 1000, limit, standardHeaders: true, legacyHeaders: false,
    message: { error: 'Too many messages. Please wait a minute and try again.' } });
  const chatStartLimit = limitOf(5);
  const chatSendLimit = limitOf(20);
  // The chat page checks for replies every few seconds
  const chatReadLimit = limitOf(60);

  const chatReply = (res, error, fallback) =>
    res.status(400).json({ error: error.code === 'P0001' ? error.message : fallback });

  const chatKey = (req, res, next) => {
    if (!CHAT_KEY.test(req.params.key)) return res.status(404).json({ error: 'This chat is not available' });
    next();
  };

  const chatToken = (req, res, next) => {
    if (!CHAT_TOKEN.test(req.body?.token || '')) return res.status(404).json({ error: 'This chat is not available' });
    next();
  };

  const after = (req) => (Number.isSafeInteger(req.body?.after) && req.body.after > 0 ? req.body.after : 0);
  const field = (req, name, max) => (typeof req.body?.[name] === 'string' ? req.body[name].slice(0, max) : '');

  app.get('/api/chat/:key', chatReadLimit, chatKey, async (req, res) => {
    const { data, error } = await publicDb().rpc('chat_info', { p_key: req.params.key });
    if (error || !data) return res.status(404).json({ error: 'This chat is not available' });
    res.json(data);
  });

  app.post('/api/chat/:key/start', chatStartLimit, chatKey, express.json({ limit: '4kb' }), async (req, res) => {
    // Real visitors never see the website box, so anything in it came from a bot. It gets a
    // made-up chat that leads nowhere.
    if (req.body?.website) {
      return res.status(201).json({ token: crypto.randomBytes(32).toString('hex'), status: 'open', needs_contact: false, messages: [] });
    }
    const { data, error } = await publicDb().rpc('chat_start', {
      p_key: req.params.key,
      p_visitor: { name: field(req, 'name', 100), email: field(req, 'email', 254), page: field(req, 'page', 500), campaign: field(req, 'campaign', 100) }
    });
    if (error) return chatReply(res, error, 'Could not start the chat. Please try again.');
    res.status(201).json(data);
  });

  app.post('/api/chat/:key/poll', chatReadLimit, chatKey, express.json({ limit: '2kb' }), chatToken, async (req, res) => {
    const { data, error } = await publicDb().rpc('chat_poll', { p_key: req.params.key, p_token: req.body.token, p_after: after(req) });
    if (error) return chatReply(res, error, 'This chat is not available');
    res.json(data);
  });

  app.post('/api/chat/:key/messages', chatSendLimit, chatKey, express.json({ limit: '8kb' }), chatToken, async (req, res) => {
    const body = field(req, 'body', 1001).trim();
    if (!body) return res.status(400).json({ error: 'Type a message' });
    const { data, error } = await publicDb().rpc('chat_send', {
      p_key: req.params.key, p_token: req.body.token, p_body: body, p_after: after(req)
    });
    if (error) return chatReply(res, error, 'Could not send. Please try again.');
    res.status(201).json(data);
  });

  app.post('/api/chat/:key/person', chatSendLimit, chatKey, express.json({ limit: '2kb' }), chatToken, async (req, res) => {
    const { data, error } = await publicDb().rpc('chat_person', { p_key: req.params.key, p_token: req.body.token, p_after: after(req) });
    if (error) return chatReply(res, error, 'Could not send. Please try again.');
    res.json(data);
  });

  app.post('/api/chat/:key/contact', chatSendLimit, chatKey, express.json({ limit: '4kb' }), chatToken, async (req, res) => {
    const { data, error } = await publicDb().rpc('chat_contact', {
      p_key: req.params.key, p_token: req.body.token,
      p_name: field(req, 'name', 100), p_email: field(req, 'email', 254), p_after: after(req)
    });
    if (error) return chatReply(res, error, 'Could not save. Please try again.');
    res.json(data);
  });

  // Rating a closed chat, 1 to 5 with an optional comment
  app.post('/api/chat/:key/rate', chatSendLimit, chatKey, express.json({ limit: '4kb' }), chatToken, async (req, res) => {
    const rating = Number(req.body.rating);
    if (!Number.isInteger(rating) || rating < 1 || rating > 5) return res.status(400).json({ error: 'Choose a rating from 1 to 5' });
    const { data, error } = await publicDb().rpc('chat_rate', {
      p_key: req.params.key, p_token: req.body.token, p_rating: rating, p_comment: field(req, 'comment', 500), p_after: after(req)
    });
    if (error) return chatReply(res, error, 'Could not save your rating. Please try again.');
    res.json(data);
  });

  // "Typing..." The page sends this at most every few seconds while the visitor types.
  const chatTypingLimit = limitOf(30);
  app.post('/api/chat/:key/typing', chatTypingLimit, chatKey, express.json({ limit: '2kb' }), chatToken, async (req, res) => {
    try {
      await publicDb().rpc('chat_typing', { p_key: req.params.key, p_token: req.body.token });
    } catch {
      // Typing is a nicety; never an error for the visitor
    }
    res.json({ success: true });
  });
}
// ---- End of public customer chat ----

// ---- WhatsApp webhook (Chat) ----
// Meta calls this for the WhatsApp Business Cloud API. No signed-in user.
// GET is Meta's one-time check: it sends hub.verify_token, which must equal WHATSAPP_VERIFY_TOKEN,
// and we answer with hub.challenge. POST carries messages; X-Hub-Signature-256 is an HMAC SHA-256 of
// the raw body with WHATSAPP_APP_SECRET. Signed bodies go on untouched to chatbot-service, which
// (with the database) finds the company by its phone number id. Without the env vars this is off.
{
  const crypto = require('crypto');
  const whatsappUrl = () =>
    `http://${process.env.NODE_ENV === 'production' ? 'chatbot-service.railway.internal' : 'localhost'}:3004/whatsapp/webhook`;
  // Meta sends from many addresses and retries, so this is roomy
  const whatsappLimit = rateLimit({ windowMs: 60 * 1000, limit: 600, standardHeaders: true, legacyHeaders: false,
    message: { error: 'Too many requests' } });
  const sameText = (a, b) => {
    const left = Buffer.from(String(a || ''));
    const right = Buffer.from(String(b || ''));
    return left.length === right.length && crypto.timingSafeEqual(left, right);
  };

  app.get('/api/whatsapp/webhook', whatsappLimit, (req, res) => {
    const query = new URLSearchParams((req.originalUrl.split('?')[1] || ''));
    const expected = process.env.WHATSAPP_VERIFY_TOKEN;
    if (!expected || query.get('hub.mode') !== 'subscribe' || !sameText(query.get('hub.verify_token'), expected)) {
      return res.status(403).json({ error: 'Not allowed' });
    }
    res.type('text/plain').send(String(query.get('hub.challenge') || '').slice(0, 200));
  });

  app.post('/api/whatsapp/webhook', whatsappLimit, express.raw({ type: '*/*', limit: '1mb' }), async (req, res) => {
    const secret = process.env.WHATSAPP_APP_SECRET;
    if (!secret) return res.status(503).json({ error: 'WhatsApp is not set up' });
    const raw = Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0);
    const signature = String(req.headers['x-hub-signature-256'] || '');
    const expected = `sha256=${crypto.createHmac('sha256', secret).update(raw).digest('hex')}`;
    if (!raw.length || !sameText(signature, expected)) return res.status(401).json({ error: 'The signature does not match' });
    try {
      const response = await fetch(whatsappUrl(), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Hub-Signature-256': signature },
        body: raw,
        signal: AbortSignal.timeout(15000)
      });
      const body = await response.json().catch(() => null);
      // A failure here makes Meta send the message again later
      res.status(response.ok ? 200 : response.status === 401 ? 401 : 502).json(response.ok ? { success: true } : { error: body?.error || 'Not saved' });
    } catch (error) {
      console.error('[ERROR] chatbot-service (whatsapp):', error.message);
      res.status(503).json({ error: 'Not saved' });
    }
  });
}
// ---- End of WhatsApp webhook ----

// ---- Public invoice payments (Accounting) ----
// No signed-in user. The customer's pay page finds its invoice by the secret token in the link,
// and Stripe's webhook is checked by its signature in the accounting service, which holds the
// Stripe keys. The webhook's body is passed on untouched, because the signature covers the raw bytes.
{
  const PAY_TOKEN = /^[0-9a-f]{64}$/;
  const payUrl = (path) =>
    `http://${process.env.NODE_ENV === 'production' ? 'accounting-service.railway.internal' : 'localhost'}:3001/public/pay/${path}`;
  const limitOf = (limit) => rateLimit({ windowMs: 60 * 1000, limit, standardHeaders: true, legacyHeaders: false,
    message: { error: 'Too many tries. Please wait a minute and try again.' } });
  const payReadLimit = limitOf(60);
  const payStartLimit = limitOf(10);
  // Stripe sends from a few addresses and retries, so this is roomier
  const payHookLimit = limitOf(300);

  const forward = async (res, path, options) => {
    try {
      const response = await fetch(payUrl(path), { ...options, signal: AbortSignal.timeout(20000) });
      const body = await response.json().catch(() => null);
      res.set('Cache-Control', 'no-store');
      res.status(response.status).json(body || { error: 'Something went wrong. Please try again.' });
    } catch (error) {
      console.error('[ERROR] accounting-service (pay):', error.message);
      res.status(503).json({ error: 'Online payments are not available right now. Please try again later.' });
    }
  };

  // Developer API billing: Stripe's webhook for saved cards and monthly API invoices
  app.post('/api/api-billing/webhook', payHookLimit, express.raw({ type: '*/*', limit: '1mb' }), async (req, res) => {
    const host = process.env.NODE_ENV === 'production' ? 'integration-service.railway.internal' : 'localhost';
    try {
      const response = await fetch(`http://${host}:3011/public/stripe-webhook`, {
        method: 'POST',
        headers: { 'Content-Type': req.headers['content-type'] || 'application/json', 'Stripe-Signature': String(req.headers['stripe-signature'] || '') },
        body: Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0),
        signal: AbortSignal.timeout(20000)
      });
      res.status(response.status).json((await response.json().catch(() => null)) || {});
    } catch (error) {
      console.error('[ERROR] integration-service (api billing webhook):', error.message);
      res.status(503).json({ error: 'Not available' });
    }
  });

  app.post('/api/pay/webhook', payHookLimit, express.raw({ type: '*/*', limit: '1mb' }), (req, res) =>
    forward(res, 'webhook', {
      method: 'POST',
      headers: {
        'Content-Type': req.headers['content-type'] || 'application/json',
        'Stripe-Signature': String(req.headers['stripe-signature'] || '')
      },
      body: Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0)
    }));

  // E-invoicing provider status callbacks: raw body and signature headers passed on untouched,
  // checked by the provider's adapter in the accounting service.
  app.post('/api/einvoice/webhook/:provider', payHookLimit, express.raw({ type: '*/*', limit: '1mb' }), async (req, res) => {
    if (!/^[a-z_]{2,20}$/.test(req.params.provider)) return res.status(404).json({ error: 'Not found' });
    const headers = { 'Content-Type': req.headers['content-type'] || 'application/json' };
    for (const [k, v] of Object.entries(req.headers)) {
      if (/signature|^x-.*-sig/i.test(k) && typeof v === 'string') headers[k] = v;
    }
    const host = process.env.NODE_ENV === 'production' ? 'accounting-service.railway.internal' : 'localhost';
    try {
      const response = await fetch(`http://${host}:3001/public/einvoice/webhook/${req.params.provider}`, {
        method: 'POST', headers, body: Buffer.isBuffer(req.body) ? req.body : Buffer.alloc(0), signal: AbortSignal.timeout(20000)
      });
      const body = await response.json().catch(() => null);
      res.status(response.status).json(body || {});
    } catch (error) {
      console.error('[ERROR] accounting-service (einvoice webhook):', error.message);
      res.status(503).json({ error: 'Not available right now' });
    }
  });

  app.get('/api/pay/:token', payReadLimit, (req, res) => {
    if (!PAY_TOKEN.test(req.params.token)) return res.status(404).json({ error: 'This payment link is not available' });
    forward(res, req.params.token, { method: 'GET' });
  });

  // Stripe sends the customer back to the pay page, so only one of our own sites may ask
  app.post('/api/pay/:token', payStartLimit, (req, res) => {
    if (!PAY_TOKEN.test(req.params.token)) return res.status(404).json({ error: 'This payment link is not available' });
    const origin = req.headers.origin;
    if (!origin || !allowedOrigins.includes(origin)) {
      return res.status(400).json({ error: 'Open the payment link again and try once more' });
    }
    forward(res, req.params.token, { method: 'POST', headers: { 'X-Pay-Origin': origin } });
  });
}
// ---- End of public invoice payments ----

// Service routing - internal services
const serviceRoutes = [
  { path: '/api/accounting', service: 'accounting-service', port: 3001 },
  { path: '/api/crm', service: 'crm-service', port: 3002 },
  { path: '/api/inventory', service: 'inventory-service', port: 3003 },
  { path: '/api/chatbot', service: 'chatbot-service', port: 3004 },
  { path: '/api/video', service: 'video-service', port: 3005 },
  { path: '/api/scheduler', service: 'scheduler-service', port: 3006 },
  { path: '/api/hr', service: 'hr-service', port: 3007 },
  // Projects run inside the HR service, under its /projects routes
  { path: '/api/projects', service: 'hr-service', port: 3007, prefix: '/projects' },
  { path: '/api/social-media', service: 'social-media-service', port: 3008 },
  { path: '/api/analytics', service: 'analytics-service', port: 3010 },
  { path: '/api/integration', service: 'integration-service', port: 3011 },
  // The Business Brain. BRAIN_SERVICE_URL overrides the private address (for example http://brain-service.railway.internal:3013)
  { path: '/api/brain', service: 'brain-service', port: 3013, url: process.env.BRAIN_SERVICE_URL },
];

const serviceHost = (service) =>
  process.env.NODE_ENV === 'production' ? `${service}.railway.internal` : 'localhost';

const serviceUrlOf = ({ service, port, url }) => (url || `http://${serviceHost(service)}:${port}`).replace(/\/+$/, '');

// Connections to the services are reused instead of opened for every request
const serviceAgent = new http.Agent({ keepAlive: true, maxSockets: 50 });

// Paths the services keep for callers that are not signed-in people: /public (pay links and
// provider webhooks, reached only through the gateway's own routes above), /internal (the worker's
// jobs, with a shared secret) and /whatsapp (Meta's webhook). A signed-in person never reaches them
// through the proxy. The one exception is a normal signed-in Chat route that happens to live there.
const NOT_FOR_PEOPLE = /^\/(public|internal|whatsapp)(\/|$)/;
const PEOPLE_MAY = [
  { service: 'chatbot-service', method: 'GET', path: /^\/whatsapp\/booking-link\/[^/]+$/ }
];
const notForPeople = (service, prefix) => (req, res, next) => {
  let downstream;
  try {
    // Express matches routes without regard to case, so compare the way the service will
    downstream = decodeURIComponent(`${prefix}${req.url.split('?')[0]}`).replace(/[\\/]+/g, '/').toLowerCase();
  } catch {
    return res.status(404).json({ error: 'Not found' });
  }
  if (!NOT_FOR_PEOPLE.test(downstream)) return next();
  if (PEOPLE_MAY.some((rule) => rule.service === service && rule.method === req.method && rule.path.test(downstream))) return next();
  res.status(404).json({ error: 'Not found' });
};

// Headers the services trust from the gateway, the worker or a provider. Nothing a browser sends
// under these names is passed on by the proxy; the gateway's own public routes set them themselves.
const NEVER_FORWARDED = ['x-pay-origin', 'x-brain-secret', 'x-sync-secret', 'x-discovery-secret',
  'x-hub-signature-256', 'x-user-id', 'x-forwarded-host'];

// Setup proxies
serviceRoutes.forEach((route) => {
  const { path, service, prefix = '' } = route;
  const serviceUrl = serviceUrlOf(route);

  app.use(path, requireUser, requireTenant, notForPeople(service, prefix), httpProxy(serviceUrl, {
    // Bank and contact imports can be up to 2 MB
    limit: '2mb',
    proxyReqPathResolver: (req) => `${prefix}${req.url === '/' ? '' : req.url}` || '/',
    proxyReqOptDecorator: (proxyReqOpts, req) => {
      for (const name of Object.keys(proxyReqOpts.headers)) {
        if (NEVER_FORWARDED.includes(name.toLowerCase())) delete proxyReqOpts.headers[name];
      }
      proxyReqOpts.headers['x-tenant-id'] = req.tenantId;
      proxyReqOpts.agent = serviceAgent;
      return proxyReqOpts;
    },
    proxyErrorHandler: (err, res, next) => {
      if (err.type === 'entity.too.large' || err.status === 413) {
        return res.status(413).json({ error: 'That is too large to send. Split it into smaller parts.' });
      }
      console.error(`[ERROR] ${service}: ${err.message}`);
      res.status(503).json({ error: `${service} unavailable` });
    }
  }));
});

// Health checks
app.get('/health', (req, res) => {
  res.json({
    status: 'ok',
    timestamp: new Date().toISOString(),
    services: 13
  });
});

// Service status endpoint
app.get('/status', requireUser, async (req, res) => {
  const statuses = {};

  for (const route of serviceRoutes) {
    const { service } = route;
    try {
      const response = await fetch(`${serviceUrlOf(route)}/health`, {
        signal: AbortSignal.timeout(2000)
      });
      statuses[service] = response.ok ? 'up' : 'down';
    } catch {
      statuses[service] = 'down';
    }
  }

  res.json(statuses);
});

// 404 handler
app.use((req, res) => {
  res.status(404).json({
    error: 'Not found',
    path: req.path,
    method: req.method
  });
});

// Error handler
app.use((err, req, res, next) => {
  // Bad JSON and too-large bodies are the sender's mistake, not ours
  if (err.status >= 400 && err.status < 500) {
    return res.status(err.status).json({ error: err.status === 413 ? 'That is too large to send' : 'That request could not be read' });
  }
  console.error('[ERROR]', err);
  res.status(500).json({ error: 'Internal server error' });
});

// Start server
app.listen(PORT, () => {
  console.log(`🚀 API Gateway running on port ${PORT}`);
  console.log(`Environment: ${process.env.NODE_ENV || 'development'}`);
  console.log(`Proxying to 13 microservices`);
});

module.exports = app;
