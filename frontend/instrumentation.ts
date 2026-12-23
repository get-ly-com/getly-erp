import { cleanText } from '@/lib/errorReport';
import { anyServiceKey } from '@/lib/serverKeys';

// Pages and API routes that crash on ErpJoy's own server go to the error inbox too (migration 9310)
export async function onRequestError(error: unknown, _request: unknown, context: { routePath?: string; routeType?: string }): Promise<void> {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL, key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY, release = process.env.NEXT_PUBLIC_RELEASE;
  const serverKey = anyServiceKey();
  if (!url || !key || !release || !serverKey) return;
  const message = error instanceof Error ? `${error.name}: ${error.message}` : String(error);
  await fetch(`${url}/rest/v1/rpc/srv_app_error_report`, {
    method: 'POST',
    headers: { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_key: serverKey, p: { kind: 'server', message: cleanText(message), page: context?.routePath || '', place: context?.routeType || '', release } }),
    signal: AbortSignal.timeout(3000)
  }).catch(() => undefined);
}
