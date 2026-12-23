import { isProjectsPath, projectsRequest } from './projectsApi';
import { errorsBelongTo, reportServerAnswer } from './errorReport';
import { getSupabase } from './supabase';

// In the browser, API calls go to this same site (next.config.js passes /api on to the gateway)
const BASE_URL = typeof window === 'undefined' ? process.env.NEXT_PUBLIC_API_BASE_URL : '';

export class ApiError extends Error {
  status: number;

  constructor(message: string, status: number) {
    super(message);
    this.status = status;
  }
}

const COMPANY_KEY = 'company';

const savedCompany = () => {
  try {
    return window.localStorage.getItem(COMPANY_KEY) || '';
  } catch {
    return '';
  }
};

// Read once per page load, so a tab keeps its company when another tab switches
let company = typeof window === 'undefined' ? '' : savedCompany();
errorsBelongTo(company);

export const savedCompanyId = () => company;

export const rememberCompany = (id: string) => {
  company = id;
  errorsBelongTo(id);
  try {
    window.localStorage.setItem(COMPANY_KEY, id);
  } catch {
    // The choice then lasts only until this page reloads
  }
};

export const openCompany = (id: string) => {
  rememberCompany(id);
  window.location.assign('/dashboard/today');
};

// The company the gateway would pick, for calls answered by the database directly
let tenantLookup: Promise<string> | null = null;
const currentTenant = async (): Promise<string> => {
  if (company) return company;
  if (!tenantLookup) {
    tenantLookup = request('GET', '/api/me').then((me) => me?.tenant?.id || '').catch((err) => {
      tenantLookup = null;
      throw err;
    });
  }
  return tenantLookup;
};

const request = async (method: string, path: string, body?: unknown): Promise<any> => {
  if (isProjectsPath(path)) {
    try {
      const tenant = await currentTenant();
      if (!tenant) throw new ApiError('Create a company first', 403);
      return await projectsRequest(method, path, body, tenant);
    } catch (err: any) {
      throw err instanceof ApiError ? err : new ApiError(err?.message || 'Something went wrong. Please try again.', err?.status || 400);
    }
  }
  const { data } = await getSupabase().auth.getSession();

  const send = () => fetch(`${BASE_URL}${path}`, {
    method,
    headers: {
      Authorization: `Bearer ${data.session?.access_token}`,
      ...(company ? { 'X-Company': company } : {}),
      ...(body === undefined ? {} : { 'Content-Type': 'application/json' })
    },
    body: body === undefined ? undefined : JSON.stringify(body),
    // A request stuck on a bad connection gives up, so it can be tried again
    signal: typeof AbortSignal !== 'undefined' && 'timeout' in AbortSignal ? AbortSignal.timeout(method === 'GET' ? 12000 : 30000) : undefined
  });

  // Reads are tried up to three times when the connection drops or the server is briefly away.
  // Saves are sent once, so a slow network can never post the same thing twice.
  let response: Response | undefined;
  const tries = method === 'GET' ? 3 : 1;
  for (let attempt = 1; attempt <= tries; attempt += 1) {
    try {
      response = await send();
      if (method !== 'GET' || ![502, 503, 504].includes(response.status) || attempt === tries) break;
    } catch (err) {
      if (attempt === tries) {
        throw new ApiError(method === 'GET'
          ? 'We can’t reach ErpJoy right now. Check your connection and try again.'
          : 'That may not have saved because the connection dropped. Check your connection, then look before trying again.', 0);
      }
    }
    await new Promise((resolve) => setTimeout(resolve, attempt * 700));
  }
  if (!response) throw new ApiError('Something went wrong. Please try again.', 0);

  const payload = await response.json().catch(() => null);
  if (!response.ok) {
    reportServerAnswer(method, path, response.status);
    throw new ApiError(payload?.error || 'Something went wrong. Please try again.', response.status);
  }
  // A CRM save can set off automation, so timelines and alerts check again
  if (method !== 'GET' && path.startsWith('/api/crm/')) window.dispatchEvent(new Event(CRM_SAVED));
  return payload;
};

export const CRM_SAVED = 'crm-saved';

export const api = {
  get: (path: string) => request('GET', path),
  post: (path: string, body: unknown) => request('POST', path, body),
  put: (path: string, body: unknown) => request('PUT', path, body),
  delete: (path: string) => request('DELETE', path)
};

let baseCurrency = 'USD';

export const setBaseCurrency = (currency: string) => {
  baseCurrency = currency;
};

export const getBaseCurrency = () => baseCurrency;

export const money = (value: number | string | null | undefined, currency = baseCurrency) =>
  Number(value || 0).toLocaleString(undefined, { style: 'currency', currency });

// A plain date has no time zone, so it must not be read as UTC midnight
export const formatDate = (value: string | null | undefined) =>
  value ? new Date(value.length === 10 ? `${value}T00:00:00` : value).toLocaleDateString() : '—';

export const today = () => {
  const now = new Date();
  return new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export const isUuid = (value: unknown): value is string => typeof value === 'string' && UUID.test(value);

// An id from the address bar, before it goes into an API path. Anything that isn't an id becomes
// the empty id, which the API answers with "not found", so it can never reach another path.
export const queryId = (value: string | string[] | undefined) =>
  value === undefined ? undefined : isUuid(value) ? value : '00000000-0000-0000-0000-000000000000';
