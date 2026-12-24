import { useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

type Sharing = { partners: boolean; contact: { name: string; email: string } | null; partner: string | null };

// The company's own choice about local partners, made at sign-up and changed here (migrations 6965 and 9510)
export default function PartnerSharing({ tenant }: { tenant: string }) {
  const [s, setS] = useState<Sharing | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    // Not there before 9510: then there is nothing to show
    try { setS(await rpc<Sharing>('distribution', 'partner_sharing', { p_tenant: tenant }, false)); } catch { setS(null); }
  }, [tenant]);
  useEffect(() => { if (tenant) load(); }, [load, tenant]);
  if (!s) return null;
  const change = async (fn: string, args: Record<string, unknown> = {}) => {
    try { setError(''); await rpc('distribution', fn, { p_tenant: tenant, ...args }, false); await load(); }
    catch (e: any) { setError(e?.message || 'That did not work'); }
  };
  return (
    <section className="card">
      <h2>Local ErpJoy partners</h2>
      {s.partner && <p>Your partner is <strong>{s.partner}</strong>.</p>}
      <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
        <input type="checkbox" style={{ width: 'auto', marginTop: 3 }} checked={s.partners} onChange={(e) => change('set_partner_sharing', { p_share: e.target.checked })} />
        <span>A local partner may offer to help us. They see only our company name, country and trade.</span>
      </label>
      {s.contact && <p>You also share {s.contact.name && `${s.contact.name}, `}{s.contact.email} with the partner who helps you. <button type="button" onClick={() => change('stop_sharing_contact')}>Stop sharing</button></p>}
      <p className="muted" style={{ fontSize: 13 }}>Partners never see your business data.</p>
      {error && <p className="error" role="alert">{error}</p>}
    </section>
  );
}
