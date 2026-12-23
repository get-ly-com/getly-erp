import { getSupabase } from './supabase';

// Tells ErpJoy when a screen breaks, a script fails, or the server or database gives an answer it should not (migration
// 9310). What could identify someone is taken out here, and again in the database. It never slows or breaks the page it
// watches, and it is silent outside the live app: NEXT_PUBLIC_RELEASE is empty in previews and on a developer's computer.
export type ErrorKind = 'screen' | 'script' | 'server' | 'call';
export type ErrorReport = { kind: ErrorKind; message: string; page: string; place: string; release: string };

const MAX_PER_PAGE_LOAD = 10;
const sent = new Set<string>();

// The same rules as platform.error_clean in the database
export function cleanText(text: unknown, max = 300): string {
  const raw = String(text ?? '').slice(0, 2000);
  // The browser quotes the answer it could not read, which can hold anything
  if (/not valid json|in json at/i.test(raw)) return 'SyntaxError: an answer was not valid JSON';
  return raw
    // React's own error numbers name the fault, so they are written so that the number rule below leaves them alone
    .replace(/Minified React error #(\d+);[\s\S]*/, (_, n: string) => `React error ${n.split('').join('-')}`)
    .replace(/[\u0000-\u001f\u007f]+/g, ' ')
    .replace(/"[^"]*("|$)|“[^”]*(”|$)/g, '<text>')
    // From the first opening quote to the last closing one, so O'Neil inside does not end it. "reading 'total'" names a field, not a person.
    .replace(/(?<![\p{L}\p{N}])(?<!reading )(?<!setting )'.*'(?![\p{L}\p{N}])/gu, '<text>')
    .replace(/(?<![\p{L}\p{N}])(?<!reading )(?<!setting )'.*$/gu, '<text>')   // one that was cut short
    .replace(/[^\s@"'<>]+@[^\s@"'<>]+/g, '<email>')
    .replace(/https?:\/\/\S+/g, '<link>')
    // A long run of letters and numbers is a key or an id; small letters and underscores only is a function's name
    .replace(/(?![a-z_]+(?![A-Za-z0-9_-]))[A-Za-z0-9_-]{24,}(\.[A-Za-z0-9_-]+)*/g, '<id>')
    .replace(/\d{3,}/g, '<n>')
    .trim().slice(0, max);
}

// Not faults in ErpJoy: no connection, a page left while loading, a file replaced by a new release, browser add-ons
const NOT_OURS = /^(script error\.?|)$|resizeobserver loop|failed to fetch|load failed|networkerror|network request failed|aborted|timed out|chunkloaderror|loading (css )?chunk|failed to load chunk|dynamically imported module|importing a module script|(chrome|moz|safari-web)-extension:/i;

export function worthReporting(error: unknown): boolean {
  if (!error) return false;
  const e = error as { name?: string; message?: string; status?: unknown; stack?: string };
  if (typeof e.status === 'number') return false;   // an ApiError: the call that made it already decided
  if (e.name === 'AbortError' || e.name === 'TimeoutError' || e.name === 'ChunkLoadError') return false;
  return !NOT_OURS.test(String(e.message ?? error)) && !/(chrome|moz|safari-web)-extension:/.test(String(e.stack ?? ''));
}

// The first few function names from a stack or a component stack, without addresses
export const placeOf = (stack: unknown): string =>
  [...String(stack ?? '').matchAll(/^\s*at ([\w$.<>]+)(?= |$)/gm)].map((m) => m[1]).filter((n) => n !== 'async' && n !== 'new').slice(0, 4).join(' < ');

// The company this tab has open; lib/api.ts keeps it up to date
let company = '';
export const errorsBelongTo = (id: string) => { company = id; };

export function reportError(kind: ErrorKind, message: unknown, place = ''): void {
  try {
    const release = process.env.NEXT_PUBLIC_RELEASE || '';
    if (typeof window === 'undefined' || !release || sent.size >= MAX_PER_PAGE_LOAD) return;
    // The page's pattern, /dashboard/crm/[id], so no address with a name or token in it is sent
    const page = (window as { next?: { router?: { pathname?: string } } }).next?.router?.pathname || '';
    const report: ErrorReport = { kind, message: cleanText(message), page, place: cleanText(place), release };
    const key = `${kind}|${page}|${report.message}`;
    if (sent.has(key)) return;
    sent.add(key);
    getSupabase().rpc('app_error_report', { p_tenant: company || null, p: report }).then(() => undefined, () => undefined);
  } catch {
    // Reporting must never be the thing that breaks
  }
}

const messageOf = (error: unknown) => (error instanceof Error ? `${error.name}: ${error.message}` : String((error as { message?: string })?.message ?? error));

export const reportCrash = (error: unknown, componentStack?: string | null) => {
  if (worthReporting(error)) reportError('screen', messageOf(error), placeOf(componentStack));
};

let watching = false;
// Scripts that fail outside a screen, such as in a button press
export function watchErrors(): void {
  if (watching || typeof window === 'undefined') return;
  watching = true;
  const heard = (error: unknown) => {
    if (worthReporting(error)) reportError('script', messageOf(error), placeOf((error as Error)?.stack));
  };
  window.addEventListener('error', (e) => heard(e.error));   // no error object: another site's script, or a picture that did not load
  window.addEventListener('unhandledrejection', (e) => heard(e.reason));
}

// ------------------------------------------------------------------ Answers from the server and the database
const SERVER_WORDS: Record<number, string> = { 500: 'crashed', 502: 'could not be reached', 503: 'was away', 504: 'took too long' };

// /api/invoices/5f3c.../lines/12?x=1 -> /api/invoices/[id]/lines/[id]
export const pathShape = (path: string): string =>
  path.split('?')[0].split('/').map((part) => (/\d/.test(part) && !/^v\d$/.test(part)) || part.length > 40 || /[%@]/.test(part) ? '[id]' : part).join('/');

export function reportServerAnswer(method: string, path: string, status: number): void {
  if (status < 500 || status === 501) return;
  const shape = pathShape(path);
  reportError('server', `${method} ${shape} ${SERVER_WORDS[status] || 'gave a server error'}`, shape);
}

// Refusals the app makes on purpose, and answers for a session that ended, are not faults
const MEANT = new Set(['', 'P0001', 'P0002', '22023', '54000', '42501', '25006', '22P02', '23505', '23503', 'PGRST116', 'PGRST301', 'PGRST302', 'PGRST303']);
const DATABASE_WORDS: Record<string, string> = {
  '42703': 'a column is missing', '42P01': 'a table is missing', '42883': 'a function is missing', '57014': 'took too long', '23502': 'a needed value was empty',
  '23514': 'a value broke a rule', '40P01': 'two saves blocked each other', '55P03': 'was locked', PGRST202: 'the function is missing', PGRST205: 'the table is missing',
  PGRST000: 'the database could not be reached', PGRST001: 'the database could not be reached', PGRST002: 'the database was restarting', PGRST003: 'the database was too busy'
};

// p_where is the function or table asked, such as crm.list_deals
export function reportDatabaseAnswer(error: { code?: string; message?: string } | null | undefined, where: string): void {
  const code = error?.code || '';
  if (MEANT.has(code) || /^PT4/.test(code)) return;
  const said = DATABASE_WORDS[code];
  reportError('call', `${where}: ${said || cleanText(error?.message, 200) || 'the database gave an error'}`, where);
}
