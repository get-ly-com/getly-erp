// Server side only: sends claimed messages to Pushover (migration 8930) and says what happened to each.
// Pushover asks for at most two connections at a time and blocks addresses that keep sending bad requests,
// so once a company's keys are refused or its quota is used up, its other messages are not tried.

export type PushoverItem = {
  id: number; account: string; version: number; token: string; user: string; device: string | null; sound: string | null;
  title: string; message: string; url: string | null; priority: number; at: number;
};
export type PushoverResult = {
  id: number; version?: number; result: 'ok' | 'bad_keys' | 'quota' | 'refused' | 'later' | 'retry';
  error?: string; reset?: number; quota_left?: number; quota_limit?: number;
};

const ENDPOINT = 'https://api.pushover.net/1/messages.json';
const CONNECTIONS = 2;
const REQUEST_TIMEOUT_MS = 8000;
const BATCH_TIME_MS = 25000;

const headerNumber = (headers: Headers, name: string) => {
  const value = headers.get(name);
  return value && /^\d{1,12}$/.test(value) ? Number(value) : undefined;
};

export function requestBody(item: PushoverItem) {
  return {
    token: item.token, user: item.user, title: item.title, message: item.message, priority: item.priority, timestamp: item.at,
    ...(item.device ? { device: item.device } : {}),
    ...(item.sound ? { sound: item.sound } : {}),
    ...(item.url ? { url: item.url, url_title: 'Open in ErpJoy' } : {})
  };
}

export async function sendOne(item: PushoverItem, post: typeof fetch = fetch): Promise<PushoverResult> {
  const { id } = item;
  try {
    const response = await post(ENDPOINT, {
      method: 'POST', redirect: 'error', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(requestBody(item)), signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS)
    });
    const body: any = await response.json().catch(() => null);
    if (response.ok && body?.status === 1) {
      return { id, result: 'ok', quota_left: headerNumber(response.headers, 'x-limit-app-remaining'), quota_limit: headerNumber(response.headers, 'x-limit-app-limit') };
    }
    if (response.status === 429) return { id, result: 'quota', reset: headerNumber(response.headers, 'x-limit-app-reset') };
    const error = (Array.isArray(body?.errors) ? body.errors.join('; ') : `Pushover answered ${response.status}`).slice(0, 200);
    if (response.status >= 400 && response.status < 500) return { id, result: body?.token || body?.user ? 'bad_keys' : 'refused', error };
    return { id, result: 'retry', error };
  } catch {
    return { id, result: 'retry', error: 'Pushover didn’t answer.' };
  }
}

export async function sendAll(items: PushoverItem[], post: typeof fetch = fetch, now: () => number = Date.now): Promise<PushoverResult[]> {
  const results: PushoverResult[] = [];
  const stopped = new Map<string, PushoverResult>();
  const waiting = [...items];
  const deadline = now() + BATCH_TIME_MS;
  const worker = async () => {
    for (let item = waiting.shift(); item; item = waiting.shift()) {
      const stop = stopped.get(item.account);
      if (stop) { results.push({ ...stop, id: item.id }); continue; }
      if (now() > deadline) { results.push({ id: item.id, result: 'later' }); continue; }
      const result = await sendOne(item, post);
      if (result.result === 'bad_keys' || result.result === 'quota') stopped.set(item.account, result);
      results.push(result);
    }
  };
  await Promise.all(Array.from({ length: CONNECTIONS }, worker));
  // The key version goes back too, so a late refusal of old keys can't stop newly saved ones
  return results.map((r) => ({ ...r, version: items.find((i) => i.id === r.id)?.version }));
}
