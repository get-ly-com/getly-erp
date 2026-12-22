import { useEffect, useState } from 'react';
import { currentTenantId, rpc } from './db';

// Which released features this company has (public.my_features), asked once per company and kept for five minutes.
// If the check cannot run, a feature is off: nothing half-tested ever shows by accident.
type MyFeatures = { flags: Record<string, boolean> };
const KEEP_MS = 5 * 60_000;
let kept: { tenant: string; at: number; ask: Promise<MyFeatures> } | null = null;

async function myFeatures(): Promise<MyFeatures> {
  const tenant = await currentTenantId();
  if (!kept || kept.tenant !== tenant || Date.now() - kept.at > KEEP_MS) {
    const ask = rpc<MyFeatures>('public', 'my_features');
    kept = { tenant, at: Date.now(), ask };
    ask.catch(() => { kept = null; });
  }
  return kept.ask;
}

// null while asking, then true or false
export function useFeature(key: string): boolean | null {
  const [on, setOn] = useState<boolean | null>(null);
  useEffect(() => {
    let here = true;
    myFeatures().then((f) => { if (here) setOn(f.flags?.[key] === true); }).catch(() => { if (here) setOn(false); });
    return () => { here = false; };
  }, [key]);
  return on;
}

// Tells ErpJoy a released feature was opened, or broke. Never gets in the way of the person using it.
export function reportFeature(key: string, failed: boolean, error?: unknown) {
  const message = failed ? String(error instanceof Error ? error.message : error || 'Unknown error').slice(0, 200) : null;
  rpc('public', 'feature_report', { p_key: key, p_failed: failed, p_message: message }).catch(() => undefined);
}
