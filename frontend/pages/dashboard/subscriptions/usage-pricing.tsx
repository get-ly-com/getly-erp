import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonStats } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Usage pricing (migration 6971): an add-on can charge one price per unit, or price in tiers.
//   volume:    every unit at the price of the tier the month's total falls in
//   graduated: the first units at the first tier's price, the next at the next tier's, and so on
export default function UsagePricing() {
  return <AppShell><UsageApp /></AppShell>;
}

type Tier = { up_to: string; unit_price: string };
const MODES: Record<string, string> = { flat: 'One price per unit', volume: 'Volume tiers', graduated: 'Graduated tiers' };

// What a quantity costs, so the form can show an example before saving
function preview(mode: string, tiers: Tier[], qty: number) {
  let total = 0;
  let lower = 0;
  for (const t of tiers) {
    const upper = t.up_to === '' ? Infinity : Number(t.up_to);
    const price = Number(t.unit_price) || 0;
    if (mode === 'volume') { if (qty <= upper) return qty * price; continue; }
    total += Math.max(Math.min(qty, upper) - lower, 0) * price;
    if (qty <= upper) break;
    lower = upper;
  }
  return total;
}

function UsageApp() {
  const canEdit = !!useAccount()?.isManager;
  const [addons, setAddons] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);

  const load = async () => {
    try { setAddons(await rpc<any[]>('billing', 'addon_tiers_list')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Usage pricing</h1>
          <p className="muted">Charge less per unit as customers use more. Applies from the next bill.</p>
          <p className="muted small">Your own app can report usage: <code>POST /api/billing/usage</code> with <code>Authorization: Bearer &lt;API key with write access&gt;</code> and <code>{'{"subscription": "SUB-0012", "addon": "API calls", "quantity": 25, "id": "unique-request-id"}'}</code>. Make keys under Integrations.</p>
        </div>
      </div>
      <ErrorNotice title="Could not load usage add-ons" message={error} onRetry={load} />
      {!addons ? (error ? null : <SkeletonStats count={2} />) : addons.length === 0 ? (
        <div className="card"><EmptyState icon="chart" title="No usage add-ons" line="Add a usage add-on to a plan first, under Plans." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Add-on</th><th>Plan</th><th>Pricing</th><th /></tr></thead>
            <tbody>{addons.map((a) => (
              <tr key={a.id}>
                <td><strong>{a.name}</strong><div className="muted small">per {a.unit_label}</div></td>
                <td>{a.plan}</td>
                <td className="wrap">
                  {MODES[a.tier_mode] || a.tier_mode}
                  <div className="muted small">
                    {a.tier_mode === 'flat'
                      ? Object.entries(a.prices || {}).map(([c, p]) => money(p as any, c)).join(', ')
                      : Object.entries(a.tiers || {}).map(([c, ts]: [string, any]) => ts.map((t: any) => `${t.up_to == null ? 'then' : `up to ${t.up_to}`}: ${money(t.unit_price, c)}`).join(' · ')).join(' | ')}
                  </div>
                </td>
                <td>{canEdit && <button type="button" className="small" onClick={() => setEditing(a)}>Change</button>}</td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}
      {editing && <TierForm addon={editing} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function TierForm({ addon, onClose, onSaved }: { addon: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const currencies = Object.keys(addon.prices || {});
  const [mode, setMode] = useState<string>(addon.tier_mode);
  const [cur, setCur] = useState<string>(currencies[0] || 'USD');
  const start = (c: string): Tier[] => (addon.tiers?.[c] || []).map((t: any) => ({ up_to: t.up_to == null ? '' : String(t.up_to), unit_price: String(t.unit_price) }));
  const [tiers, setTiers] = useState<Record<string, Tier[]>>(() =>
    Object.fromEntries(currencies.map((c) => [c, start(c).length ? start(c) : [{ up_to: '100', unit_price: String(addon.prices[c]) }, { up_to: '', unit_price: String(addon.prices[c]) }]])));
  const [example, setExample] = useState(250);
  const [busy, setBusy] = useState(false);

  const list = tiers[cur] || [];
  const change = (i: number, patch: Partial<Tier>) => setTiers({ ...tiers, [cur]: list.map((t, j) => (j === i ? { ...t, ...patch } : t)) });
  const add = () => setTiers({ ...tiers, [cur]: [...list.slice(0, -1), { up_to: String((Number(list[list.length - 2]?.up_to) || 0) + 100), unit_price: list[list.length - 1]?.unit_price || '0' }, { up_to: '', unit_price: list[list.length - 1]?.unit_price || '0' }] });

  const save = async () => {
    setBusy(true);
    try {
      const payload = Object.fromEntries(Object.entries(tiers).map(([c, ts]) => [c, ts.map((t, i) => ({
        up_to: i === ts.length - 1 ? null : Number(t.up_to), unit_price: Number(t.unit_price)
      }))]));
      await rpc('billing', 'save_addon_tiers', { p_addon: addon.id, p_mode: mode, p_tiers: mode === 'flat' ? {} : payload });
      toast.success('Usage pricing saved', { detail: 'It applies from the next bill.' });
      await onSaved();
      onClose();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); } finally { setBusy(false); }
  };

  return (
    <Modal title={`Pricing for ${addon.name}`} onClose={onClose}>
      <div className="stack">
        <label>How to charge
          <select value={mode} onChange={(e) => setMode(e.target.value)}>
            {Object.entries(MODES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        {mode === 'flat' ? (
          <p className="muted small">Each {addon.unit_label} costs the add-on’s own price ({currencies.map((c) => money(addon.prices[c], c)).join(', ')}).</p>
        ) : (
          <>
            {currencies.length > 1 && (
              <label>Currency<select value={cur} onChange={(e) => setCur(e.target.value)}>{currencies.map((c) => <option key={c}>{c}</option>)}</select></label>
            )}
            {list.map((t, i) => (
              <div key={i} className="form-grid">
                <label>{i === list.length - 1 ? 'Above that' : `Up to (${addon.unit_label})`}
                  {i === list.length - 1 ? <input value="No limit" disabled /> : <input type="number" min="1" value={t.up_to} onChange={(e) => change(i, { up_to: e.target.value })} />}
                </label>
                <label>Price per {addon.unit_label} ({cur})<input type="number" min="0" step="0.0001" value={t.unit_price} onChange={(e) => change(i, { unit_price: e.target.value })} /></label>
                {list.length > 1 && i < list.length - 1 && (
                  <button type="button" className="small ghost" onClick={() => setTiers({ ...tiers, [cur]: list.filter((_, j) => j !== i) })}>Remove</button>
                )}
              </div>
            ))}
            {list.length < 20 && <div><button type="button" className="small ghost" onClick={add}>Add a tier</button></div>}
            <label>Example: a customer uses
              <input type="number" min="0" value={example} onChange={(e) => setExample(Number(e.target.value))} />
            </label>
            <p className="small" style={{ margin: 0 }}>They pay <strong>{money(preview(mode, list, example), cur)}</strong> for {example} {addon.unit_label}.</p>
          </>
        )}
        <div className="form-actions">
          <button type="button" className="primary" disabled={busy} onClick={save}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}
