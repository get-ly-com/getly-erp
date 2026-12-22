// ErpJoy MCP server (migrations 9070 to 9072): addresses, sign-in metadata and the database calls. Server only.
import type { NextApiRequest, NextApiResponse } from 'next';

const HOSTS = /^(app\.erpjoy\.com|localhost(:\d{1,5})?|127\.0\.0\.1(:\d{1,5})?|[a-z0-9-]+\.vercel\.app)$/;
export const SCOPES = ['read', 'write'];
const RPC_TIMEOUT_MS = 20_000;

type Req = Pick<NextApiRequest, 'headers'>;
const one = (value: string | string[] | undefined) => String(Array.isArray(value) ? value[0] : value || '');

// This site's own address, or null on any other host. Companies' own shop domains reach this app too, and must
// not look like a place to connect an AI tool.
export function siteOrigin(req: Req): string | null {
  const host = one(req.headers['x-forwarded-host'] || req.headers.host).toLowerCase().split(',')[0].trim();
  if (!HOSTS.test(host)) return null;
  return `${/^(localhost|127\.)/.test(host) ? 'http' : 'https'}://${host}`;
}

export const mcpUrl = (origin: string) => `${origin}/api/mcp`;

// RFC 8707: a tool may say which server it wants the sign-in for. It has to be this one.
export const resourceOk = (origin: string, value: unknown) =>
  value === undefined || value === '' || (typeof value === 'string' && value.replace(/\/$/, '') === mcpUrl(origin));

export const resourceMetadata = (origin: string) => ({
  resource: mcpUrl(origin),
  authorization_servers: [origin],
  scopes_supported: SCOPES,
  bearer_methods_supported: ['header'],
  resource_name: 'ErpJoy'
});

export const serverMetadata = (origin: string) => ({
  issuer: origin,
  authorization_endpoint: `${origin}/oauth/authorize`,
  token_endpoint: `${origin}/api/oauth/token`,
  registration_endpoint: `${origin}/api/oauth/register`,
  revocation_endpoint: `${origin}/api/oauth/revoke`,
  response_types_supported: ['code'],
  response_modes_supported: ['query'],
  grant_types_supported: ['authorization_code', 'refresh_token'],
  code_challenge_methods_supported: ['S256'],
  token_endpoint_auth_methods_supported: ['none'],
  revocation_endpoint_auth_methods_supported: ['none'],
  scopes_supported: SCOPES,
  authorization_response_iss_parameter_supported: true
});

// Any website may call these: they use a token in a header, never a cookie, so there is nothing to ride on
export function openToTools(req: Pick<NextApiRequest, 'method'>, res: NextApiResponse, methods: string): boolean {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', `${methods}, OPTIONS`);
  res.setHeader('Access-Control-Allow-Headers', 'Authorization, Content-Type, Accept, MCP-Protocol-Version, Mcp-Session-Id, Last-Event-ID');
  res.setHeader('Access-Control-Expose-Headers', 'WWW-Authenticate, Retry-After');
  res.setHeader('Cache-Control', 'no-store');
  if (req.method === 'OPTIONS') { res.status(204).end(); return true; }
  if (!methods.split(', ').includes(String(req.method))) {
    res.setHeader('Allow', methods);
    res.status(405).json({ error: `Use ${methods}` });
    return true;
  }
  return false;
}

export class DbError extends Error {
  code: string;
  constructor(code: string, message: string) { super(message); this.code = code; }
}

export type Rpc = (name: string, args: Record<string, unknown>) => Promise<any>;

// The mcp_* functions take the tool's own token and check everything themselves, so the public key is enough
export const rpc: Rpc = async (name, args) => {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) throw new DbError('setup', 'The database address is not set');
  const answer = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: 'POST',
    headers: { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(RPC_TIMEOUT_MS)
  });
  const text = await answer.text();
  let data: any = null;
  try { data = text ? JSON.parse(text) : null; } catch { throw new DbError(String(answer.status), 'The database gave an unreadable answer'); }
  if (!answer.ok) throw new DbError(answer.status === 429 ? 'PT429' : String(data?.code || answer.status), String(data?.message || 'Database error'));
  return data;
};
