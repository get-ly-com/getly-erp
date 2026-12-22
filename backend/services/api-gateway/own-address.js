// Which websites may call the gateway from a browser: our own list, plus addresses a company has proven it owns
// (core.app_domains, migration 8960). Answers are kept for a minute so a page view is not a database call each time.
const KEEP_MS = 60 * 1000;
const MAX_KEPT = 5000;
const MAX_ASKING = 20;   // made-up addresses must not tie up the database
const HOST = /^https:\/\/((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.){2,}[a-z]{2,63})$/;

function originChecker(allowed, { url, key, fetchFn = fetch, now = Date.now }) {
  const kept = new Map();
  let asking = 0;
  const ask = async (host) => {
    const res = await fetchFn(`${String(url).replace(/\/+$/, '')}/rest/v1/rpc/app_by_domain`, {
      method: 'POST', headers: { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ p_host: host }), signal: AbortSignal.timeout(3000)
    });
    if (!res.ok) throw new Error(`address check answered ${res.status}`);
    return Boolean((await res.json())?.company);
  };
  return async (origin) => {
    if (!origin) return false;
    if (allowed.includes(origin)) return true;
    const host = HOST.exec(origin)?.[1];
    if (!host || !url || !key) return false;
    const hit = kept.get(host);
    if (hit && now() - hit.at < KEEP_MS) return hit.ok;
    if (asking >= MAX_ASKING) return hit ? hit.ok : false;
    asking += 1;
    try {
      const ok = await ask(host);
      kept.delete(host);
      if (kept.size >= MAX_KEPT) kept.delete(kept.keys().next().value);   // the oldest answer goes
      kept.set(host, { ok, at: now() });
      return ok;
    } catch (error) {
      console.error('[ERROR] own address check:', error.message);
      return hit ? hit.ok : false;   // a short database problem does not cut off an address that was fine a minute ago
    } finally {
      asking -= 1;
    }
  };
}

module.exports = { originChecker };
