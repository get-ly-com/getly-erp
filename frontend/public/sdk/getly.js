// Get-ly API client. One file, no dependencies, works anywhere fetch does (Node 18+, Deno, Bun, browsers).
// Types: https://api.get-ly.com/sdk/getly.d.ts   Spec: https://api.get-ly.com/openapi.json
//
//   import { Getly } from './getly.js';
//   const getly = new Getly(process.env.GETLY_API_KEY);
//   const page = await getly.contacts.list({ limit: 50 });
//   const { created, data } = await getly.leads.create({ name: 'Ada', email: 'ada@example.com' }, { idempotencyKey: 'form-123' });

export const VERSION = '1.0.0';
const DEFAULT_BASE = 'https://api.get-ly.com/api/v1';

export class GetlyError extends Error {
  constructor(message, status, body, headers) {
    super(message);
    this.name = 'GetlyError';
    this.status = status;
    this.body = body;
    this.headers = headers;
  }
}
export class AuthenticationError extends GetlyError { constructor(...a) { super(...a); this.name = 'AuthenticationError'; } }
export class PaymentRequiredError extends GetlyError { constructor(...a) { super(...a); this.name = 'PaymentRequiredError'; } }
export class PermissionError extends GetlyError { constructor(...a) { super(...a); this.name = 'PermissionError'; } }
export class NotFoundError extends GetlyError { constructor(...a) { super(...a); this.name = 'NotFoundError'; } }
export class ValidationError extends GetlyError { constructor(...a) { super(...a); this.name = 'ValidationError'; } }
export class RateLimitError extends GetlyError {
  constructor(...a) {
    super(...a);
    this.name = 'RateLimitError';
    const reset = Number(this.headers && this.headers.get && this.headers.get('ratelimit-reset'));
    this.retryAfter = Number.isFinite(reset) ? reset : null;
  }
}
export class ConnectionError extends GetlyError { constructor(message, cause) { super(message, 0, null, null); this.name = 'ConnectionError'; this.cause = cause; } }

const ERRORS = { 401: AuthenticationError, 402: PaymentRequiredError, 403: PermissionError, 404: NotFoundError, 405: PermissionError, 422: ValidationError, 429: RateLimitError };

const newIdempotencyKey = () =>
  (globalThis.crypto && globalThis.crypto.randomUUID) ? globalThis.crypto.randomUUID()
    : 'k' + Date.now().toString(36) + Math.random().toString(36).slice(2);

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

export class Getly {
  constructor(apiKey, options = {}) {
    if (!apiKey || typeof apiKey !== 'string') throw new Error('Pass your API key: new Getly("gk_...")');
    this.apiKey = apiKey;
    this.baseUrl = (options.baseUrl || DEFAULT_BASE).replace(/\/$/, '');
    this.maxRetries = options.maxRetries ?? 2;
    this.timeout = options.timeout ?? 30000;
    this.fetch = options.fetch || globalThis.fetch;
    if (!this.fetch) throw new Error('No fetch found. Use Node 18+ or pass options.fetch');
    const resource = (name, writable) => ({
      list: (params) => this.request('GET', `/${name}`, { query: params }),
      get: (id) => this.request('GET', `/${name}/${encodeURIComponent(id)}`),
      all: (params) => this.paginate(name, params),
      ...(writable ? { create: (fields, opts) => this.request('POST', `/${name}`, { body: fields, ...opts }) } : {})
    });
    this.contacts = resource('contacts', true);
    this.leads = resource('leads', true);
    this.invoices = resource('invoices', false);
    this.deals = resource('deals', false);
    this.items = resource('items', false);
  }

  // Every record, page by page: for await (const c of getly.contacts.all()) { ... }
  async *paginate(name, params = {}) {
    let offset = params.offset || 0;
    for (;;) {
      const page = await this.request('GET', `/${name}`, { query: { ...params, limit: params.limit || 100, offset } });
      for (const row of page.data) yield row;
      if (!page.has_more) return;
      offset = page.next_offset;
    }
  }

  // Retries network errors, 429s and 5xx. A POST is only retried when it has an idempotency key,
  // and one is made for you so a retry never adds the record twice.
  async request(method, path, { query, body, idempotencyKey, signal } = {}) {
    const url = new URL(this.baseUrl + path);
    for (const [k, v] of Object.entries(query || {})) if (v !== undefined && v !== null) url.searchParams.set(k, String(v));
    const headers = { Authorization: `Bearer ${this.apiKey}`, Accept: 'application/json' };
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    if (method === 'POST') headers['Idempotency-Key'] = idempotencyKey || newIdempotencyKey();

    for (let attempt = 0; ; attempt++) {
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), this.timeout);
      if (signal) signal.addEventListener('abort', () => controller.abort(), { once: true });
      let res;
      try {
        res = await this.fetch(url.toString(), { method, headers, body: body === undefined ? undefined : JSON.stringify(body), signal: controller.signal });
      } catch (cause) {
        clearTimeout(timer);
        if (signal && signal.aborted) throw cause;
        if (attempt < this.maxRetries) { await sleep(backoff(attempt)); continue; }
        throw new ConnectionError('Could not reach the Get-ly API', cause);
      }
      clearTimeout(timer);
      const text = await res.text();
      let data = null;
      try { data = text ? JSON.parse(text) : null; } catch { data = { error: text }; }
      if (res.ok) {
        if (data && typeof data === 'object' && !Array.isArray(data) && res.headers.get('idempotent-replayed') === 'true') {
          Object.defineProperty(data, 'replayed', { value: true, enumerable: false });
        }
        return data;
      }
      if ((res.status === 429 || res.status >= 500) && attempt < this.maxRetries) {
        const reset = Number(res.headers.get('ratelimit-reset'));
        await sleep(res.status === 429 && Number.isFinite(reset) ? Math.min(reset, 60) * 1000 : backoff(attempt));
        continue;
      }
      const Kind = ERRORS[res.status] || GetlyError;
      throw new Kind((data && data.error) || `Request failed with status ${res.status}`, res.status, data, res.headers);
    }
  }
}

const backoff = (attempt) => Math.min(8000, 500 * 2 ** attempt) + Math.floor(Math.random() * 250);

export default Getly;
