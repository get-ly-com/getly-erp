import { CSSProperties, FormEvent, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Prepaid units (migration 6973): sell a block of usage up front. New usage uses it up before anything is billed.
const SECTION_STYLE: CSSProperties = { display: 'grid', gap: 12 };

export default function SubscriptionPrepaid({ subId, currency, canEdit }: { subId: string; currency: string; canEdit?: boolean }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [addon, setAddon] = useState('');
  const [units, setUnits] = useState('');
  const [price, setPrice] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    rpc<any[]>('billing', 'prepaid_list', { p_sub: subId }).then((r) => { setRows(r || []); setAddon(r?.[0]?.addon_id || ''); }, () => setRows(null));
  }, [subId]);

  const add = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    try {
      setRows(await rpc<any[]>('billing', 'prepaid_add', { p_sub: subId, p_addon: addon, p_units: Number(units), p_price: Number(price || 0) }));
      toast.success('Units added', { detail: Number(price) > 0 ? 'A bill for them has been made.' : undefined });
      setUnits(''); setPrice('');
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); } finally { setBusy(false); }
  };

  if (!rows || rows.length === 0) return null;
  return (
    <section className="card" aria-labelledby="prepaid-title" style={SECTION_STYLE}>
      <h2 id="prepaid-title" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Prepaid units</h2>
      <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
        {rows.map((r) => <li key={r.addon_id}>{r.name}: <strong>{Number(r.units_left).toLocaleString()}</strong> {r.unit_label} left of {Number(r.units_bought).toLocaleString()} bought</li>)}
      </ul>
      {canEdit && (
        <form onSubmit={add} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>Add-on
            <select value={addon} onChange={(e) => setAddon(e.target.value)}>{rows.map((r) => <option key={r.addon_id} value={r.addon_id}>{r.name}</option>)}</select>
          </label>
          <label style={{ width: 110 }}>Units<input type="number" min="1" step="any" required value={units} onChange={(e) => setUnits(e.target.value)} /></label>
          <label style={{ width: 130 }}>Price ({currency})<input type="number" min="0" step="0.01" value={price} placeholder="0 = free" onChange={(e) => setPrice(e.target.value)} /></label>
          <button className="small" disabled={busy || !units}>Add units</button>
        </form>
      )}
      <p className="muted small" style={{ margin: 0 }}>A price makes a bill now{price ? ` for ${money(Number(price), currency)}` : ''}. The units can be used straight away.</p>
    </section>
  );
}
