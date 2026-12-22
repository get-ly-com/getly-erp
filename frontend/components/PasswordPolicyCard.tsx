import { useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import { companyId } from '@/lib/companyRpc';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';

// Company password-expiry rule (owner/admin only). Hidden for everyone else,
// and when the rule has never been set it shows the safe defaults (off, 90 days).
type Policy = { tenant_id?: string; enabled: boolean; max_age_days: number; warn_days: number };

export default function PasswordPolicyCard() {
  const [policy, setPolicy] = useState<Policy | null>(null);
  const [allowed, setAllowed] = useState(true);
  const { busy, run: once } = useSubmit();

  useEffect(() => {
    (async () => {
      try {
        const tenant = await companyId();
        const { data, error } = await getSupabase().rpc('get_password_policy', { p_tenant: tenant });
        if (error) {
          if ((error as { code?: string }).code === '42501' || /owner or admin/i.test(error.message)) setAllowed(false);
          return;
        }
        setPolicy(data as Policy);
      } catch {
        /* not loaded: leave the card hidden */
      }
    })();
  }, []);

  const save = (next: Partial<Policy>) => once(async () => {
    try {
      const tenant = await companyId();
      const merged: Policy = { enabled: false, max_age_days: 90, warn_days: 7, ...(policy || {}), ...next };
      const { data, error } = await getSupabase().rpc('set_password_policy', {
        p_tenant: tenant,
        p_enabled: merged.enabled,
        p_max_age_days: merged.max_age_days,
        p_warn_days: merged.warn_days,
      });
      if (error) throw error;
      setPolicy(data as Policy);
      toast.success('Password rule saved');
    } catch (err: unknown) {
      toast.error(err instanceof Error ? err.message : 'That didn’t save');
    }
  });

  if (!allowed || !policy) return null;

  return (
    <div className="card">
      <h2>Password expiry</h2>
      <p className="muted">Make everyone choose a new password regularly. Off by default; applies to everyone in this company.</p>

      <label style={{ display: 'flex', gap: 8, alignItems: 'center', marginTop: 8 }}>
        <input type="checkbox" checked={policy.enabled} disabled={busy} onChange={(e) => save({ enabled: e.target.checked })} />
        <span>Require a new password every</span>
        <input
          type="number" min={1} max={3650} value={policy.max_age_days} disabled={busy}
          onChange={(e) => setPolicy({ ...policy, max_age_days: Number(e.target.value) })}
          onBlur={(e) => save({ max_age_days: Math.min(3650, Math.max(1, Number(e.target.value) || 90)) })}
          style={{ width: 72 }}
        />
        <span>days</span>
      </label>

      <label style={{ display: 'flex', gap: 8, alignItems: 'center', marginTop: 8, opacity: policy.enabled ? 1 : 0.6 }}>
        <span>Warn people</span>
        <input
          type="number" min={0} max={365} value={policy.warn_days} disabled={busy || !policy.enabled}
          onChange={(e) => setPolicy({ ...policy, warn_days: Number(e.target.value) })}
          onBlur={(e) => save({ warn_days: Math.min(365, Math.max(0, Number(e.target.value) || 7)) })}
          style={{ width: 72 }}
        />
        <span>days before it expires</span>
      </label>
    </div>
  );
}
