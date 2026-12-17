// Small helpers shared by the provider adapters: JSON calls with a timeout, OAuth client-credentials
// tokens cached in memory, HMAC webhook checks. Keys come from environment variables only.
'use strict';
const crypto = require('crypto');

class ProviderError extends Error {
  constructor(message, status = 502, detail = null) {
    super(message);
    this.status = status;
    this.detail = detail;
  }
}

const notConfigured = (name, vars) =>
  new ProviderError(`${name} is not configured. Sign a contract with ${name} and add ${vars.join(', ')} to the accounting service.`, 503);

async function call(url, { method = 'GET', headers = {}, body, raw = false, timeout = 30000 } = {}) {
  let response;
  try {
    response = await fetch(url, {
      method,
      headers: { Accept: 'application/json', ...(body && !raw ? { 'Content-Type': 'application/json' } : {}), ...headers },
      body: body == null ? undefined : raw ? body : JSON.stringify(body),
      signal: AbortSignal.timeout(timeout)
    });
  } catch (error) {
    throw new ProviderError(`The provider could not be reached (${error.name === 'TimeoutError' ? 'timed out' : error.message})`, 502);
  }
  const text = await response.text();
  let data = null;
  try { data = text ? JSON.parse(text) : null; } catch { data = { body: text.slice(0, 2000) }; }
  if (!response.ok) {
    const msg = data?.message || data?.error_description || data?.error?.message || data?.error || `HTTP ${response.status}`;
    throw new ProviderError(`The provider said: ${String(typeof msg === 'string' ? msg : JSON.stringify(msg)).slice(0, 300)}`,
      response.status >= 500 ? 502 : 400, data);
  }
  return data;
}

const tokens = new Map();
// OAuth 2.0 client credentials (RFC 6749 4.4), form-encoded, token cached until a minute before expiry
async function clientCredentials(tokenUrl, clientId, clientSecret, scope) {
  const key = `${tokenUrl}|${clientId}|${scope || ''}`;
  const hit = tokens.get(key);
  if (hit && hit.until > Date.now()) return hit.token;
  const form = new URLSearchParams({ grant_type: 'client_credentials' });
  if (scope) form.set('scope', scope);
  const data = await call(tokenUrl, {
    method: 'POST', raw: true, body: form.toString(),
    headers: {
      'Content-Type': 'application/x-www-form-urlencoded',
      Authorization: `Basic ${Buffer.from(`${clientId}:${clientSecret}`).toString('base64')}`
    }
  });
  if (!data?.access_token) throw new ProviderError('The provider did not return a sign-in token', 502);
  tokens.set(key, { token: data.access_token, until: Date.now() + Math.max(60, (data.expires_in || 3600) - 60) * 1000 });
  return data.access_token;
}

// HMAC-SHA256 of the raw body, hex or base64, compared in constant time
function hmacOk(raw, signature, secret) {
  if (!secret || !signature) return false;
  const sig = String(signature).replace(/^sha256=/i, '').trim();
  const mac = crypto.createHmac('sha256', secret).update(raw).digest();
  for (const candidate of [mac.toString('hex'), mac.toString('base64')]) {
    const a = Buffer.from(candidate);
    const b = Buffer.from(sig);
    if (a.length === b.length && crypto.timingSafeEqual(a, b)) return true;
  }
  return false;
}

// Maps a provider's own status words onto ours
function mapStatus(value) {
  const s = String(value || '').toLowerCase();
  if (/(reject|fail|error|invalid|declin)/.test(s)) return 'rejected';
  if (/(cancel|void)/.test(s)) return 'cancelled';
  if (/(accept|deliver|clear|complete|success|valid|registered|generated|approved|reported)/.test(s)) return 'accepted';
  return 'submitted';
}

// True when a provider's list response says more documents are waiting on another page.
// The field names differ by provider (and are unconfirmed until a contract), so the common ones are all checked.
function morePages(data) {
  if (!data || typeof data !== 'object') return false;
  return Boolean(data.hasMore || data.has_more || data.next || data.nextLink || data['@odata.nextLink'] ||
    data.nextPageToken || data.next_page_token || data.continuationToken || data.links?.next);
}

// Marks a fetched list as cut short, so the caller knows not to move its "fetched up to" mark past it.
function cutShort(list, truncated) {
  if (truncated) Object.defineProperty(list, 'truncated', { value: true, enumerable: false });
  return list;
}

module.exports = { ProviderError, notConfigured, call, clientCredentials, hmacOk, mapStatus, morePages, cutShort };
