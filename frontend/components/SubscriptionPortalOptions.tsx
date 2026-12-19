import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// What customers may do themselves on their subscription page (migration 6973)
export default function SubscriptionPortalOptions({ canEdit }: { canEdit?: boolean }) {
  const [opts, setOpts] = useState<any>(null);
  const [busy, setBusy] = useState(false);
  useEffect(() => { rpc<any>('billing', 'portal_options').then(setOpts, () => setOpts(null)); }, []);
  if (!opts) return null;
  const save = async (next: any) => {
    setBusy(true);
    try { setOpts(await rpc<any>('billing', 'portal_options_save', { p_pause: next.pause, p_details: next.details })); toast.success('Saved'); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); } finally { setBusy(false); }
  };
  return (
    <section className="card" style={{ display: 'grid', gap: 10, maxWidth: 720 }} aria-labelledby="portal-title">
      <h2 id="portal-title" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Customer subscription page</h2>
      <p className="muted" style={{ margin: 0 }}>Customers always see their bills there and can print them or pay. Choose what else they can do themselves.</p>
      <label className="check"><input type="checkbox" checked={!!opts.details} disabled={!canEdit || busy} onChange={(e) => save({ ...opts, details: e.target.checked })} /> Change their billing email, address and tax number</label>
      <label className="check"><input type="checkbox" checked={!!opts.pause} disabled={!canEdit || busy} onChange={(e) => save({ ...opts, pause: e.target.checked })} /> Pause and restart their subscription</label>
    </section>
  );
}
