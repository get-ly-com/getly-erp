import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import RevenueNav from '@/components/RevenueNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { cur, day, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';

export default function Usage() {
  return <AppShell><UsageApp /></AppShell>;
}

type Addon = { id: string; name: string; unit_label: string; prices: Record<string, string>; tiers: { id: string; currency: string; from_quantity: number; unit_price: number }[] };
type Data = {
  unbilled: { subscription_id: string; number: number; currency: string; next_billing_date: string; status: string; customer: string; addon_id: string; addon: string;
    unit_label: string; quantity: number; unit_price: number | null; billing_charge: number | null; tiered_charge: number | null; records: number; last_recorded: string }[];
  recent: { id: string; quantity: number; note: string | null; recorded_at: string; invoice_id: string | null; invoice_number: string | null; number: number; addon: string; unit_label: string; customer: string }[];
  subscriptions: { id: string; number: number; customer: string; currency: string; addons: { id: string; name: string; unit_label: string; price: string }[] }[];
  addons: Addon[];
};

function UsageApp() {
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [recording, setRecording] = useState(false);
  const [tiers, setTiers] = useState<Addon | null>(null);
  const [peek, setPeek] = useState<Data['unbilled'][number] | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('revenue', 'usage_overview'));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Usage billing</h1>
        <p className="muted">Usage recorded against a subscription add-on is billed on that subscription’s next invoice, at the add-on price. Tiered prices show what graduated pricing would charge.</p>
      </div>
      {canEdit && <button className="primary" onClick={() => setRecording(true)}>Record usage</button>}
    </div>
  );

  if (error && !data) return <div className="stack"><RevenueNav />{head}<ErrorNotice title="Usage didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><RevenueNav />{head}<SkeletonTable rows={5} columns={7} /></div>;

  return (
    <div className="stack">
      <RevenueNav />
      {head}
      <p className="sr-only" role="status" aria-live="polite">{data.unbilled.length} {data.unbilled.length === 1 ? 'subscription' : 'subscriptions'} with usage waiting for the next invoice, {data.recent.length} recent usage {data.recent.length === 1 ? 'record' : 'records'}</p>

      {(() => {
        const sums = data.unbilled.reduce<Record<string, number>>((m, u) => ({ ...m, [u.currency]: (m[u.currency] || 0) + Number(u.billing_charge || 0) }), {});
        const noPrice = data.unbilled.filter((u) => u.billing_charge === null);
        return <>
          <div className="stats">
            <div className="card"><div className="stat-label">Usage on next invoices</div>
              <div className="stat-value">{Object.keys(sums).length ? Object.entries(sums).map(([c, v]) => cur(v, c)).join(' + ') : '0'}</div>
              <span className="muted">{data.unbilled.length} {data.unbilled.length === 1 ? 'subscription line' : 'subscription lines'} waiting</span></div>
            <div className="card"><div className="stat-label">Recorded recently</div><div className="stat-value">{data.recent.length}</div><span className="muted">usage records</span></div>
          </div>
          {noPrice.length > 0 && (
            <div className={`card ${r.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul><li><b>{noPrice.length}</b> {noPrice.length === 1 ? 'line has' : 'lines have'} usage but no add-on price in the subscription’s currency, so {noPrice.length === 1 ? 'it' : 'they'} will bill nothing. Add a price to {Array.from(new Set(noPrice.map((u) => u.addon))).join(', ')} under Subscriptions.</li></ul>
            </div>
          )}
        </>;
      })()}

      <section className="card">
        <h3 className={r.title}>Waiting for the next invoice</h3>
        {data.unbilled.length === 0 ? <EmptyState compact tone="done" icon="check" title="Nothing waiting" line="All recorded usage has been billed." /> : (
          <div className="table-wrap">
            <table className={r.collapse}>
              <thead><tr><th>Subscription</th><th>Add-on</th><th className="num">Used</th><th className="num">Billed at add-on price</th><th className={`num ${r.lo}`}>With tiers</th><th className={r.lo}>Next invoice</th></tr></thead>
              <tbody>
                {data.unbilled.map((u) => (
                  <tr key={`${u.subscription_id}-${u.addon_id}`} onClick={(ev) => { if (!(ev.target as HTMLElement).closest('a,button,input,select')) setPeek(u); }}
                    onKeyDown={(ev) => { if (ev.target === ev.currentTarget && (ev.key === 'Enter' || ev.key === ' ')) { ev.preventDefault(); setPeek(u); } }}
                    tabIndex={0} aria-label={`Open usage for #${u.number} ${u.addon}`} style={{ cursor: 'pointer' }}>
                    <td><Link href={`/dashboard/subscriptions/${u.subscription_id}`}>#{u.number}</Link><div className="muted small">{u.customer}</div></td>
                    <td>{u.addon}</td>
                    <td className="num">{Number(u.quantity)} {u.unit_label}<div className="muted small">{u.records} {u.records === 1 ? 'record' : 'records'}</div></td>
                    <td className="num">{u.billing_charge === null ? <span className="badge warn">No {u.currency} price</span> : cur(u.billing_charge, u.currency)}
                      {u.unit_price !== null && <div className="muted small">{cur(u.unit_price, u.currency)} each</div>}</td>
                    <td className={`num ${r.lo}`}>{u.tiered_charge === null ? <span className="muted">No tiers</span> : cur(u.tiered_charge, u.currency)}
                      {u.tiered_charge !== null && u.billing_charge !== null && Number(u.tiered_charge) !== Number(u.billing_charge) && <div className="muted small">{cur(Number(u.tiered_charge) - Number(u.billing_charge), u.currency)} difference</div>}</td>
                    <td className={r.lo}>{day(u.next_billing_date)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <p className="muted small">Subscriptions bill usage at the add-on price today. Tiered prices are kept here and ready for billing to use; until then the add-on price is what goes on the invoice.</p>
      </section>

      <div className={r.grid}>
        <section className="card">
          <h3 className={r.title}>Tiered prices</h3>
          {data.addons.length === 0 ? <EmptyState compact icon="info" title="No add-ons yet" line="Add one to a plan under Subscriptions." /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Add-on</th><th>Flat price</th><th>Tiers</th><th /></tr></thead>
                <tbody>
                  {data.addons.map((a) => (
                    <tr key={a.id}>
                      <td>{a.name}<div className="muted small">per {a.unit_label}</div></td>
                      <td>{Object.entries(a.prices || {}).map(([c, p]) => cur(p, c)).join(', ')}</td>
                      <td className="wrap">{a.tiers.length === 0 ? <span className="muted">None</span> : a.tiers.map((t, i) => {
                        const next = a.tiers[i + 1];
                        return <div key={t.id} className="small">{Number(t.from_quantity)}{next && next.currency === t.currency ? ` to ${Number(next.from_quantity)}` : '+'}: {cur(t.unit_price, t.currency)}</div>;
                      })}</td>
                      <td>{canEdit && <button className="small" onClick={() => setTiers(a)}>Edit tiers</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>

        <section className="card">
          <h3 className={r.title}>Recent usage</h3>
          {data.recent.length === 0 ? <EmptyState compact icon="clock" title="Nothing recorded yet" line="Usage you record shows up here." /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>When</th><th>Subscription</th><th className="num">Quantity</th><th>Billed on</th></tr></thead>
                <tbody>
                  {data.recent.map((u) => (
                    <tr key={u.id}>
                      <td>{day(u.recorded_at)}{u.note && <div className="muted small">{u.note}</div>}</td>
                      <td>#{u.number} {u.customer}<div className="muted small">{u.addon}</div></td>
                      <td className="num">{Number(u.quantity)} {u.unit_label}</td>
                      <td>{u.invoice_id ? <Link href={`/dashboard/accounting/invoice/${u.invoice_id}`}>{u.invoice_number}</Link> : <span className="badge pending">Next invoice</span>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>
      </div>

      <Drawer open={!!peek} title={peek ? `#${peek.number} ${peek.addon}` : ''} subtitle={peek?.customer} onClose={() => setPeek(null)}
        footer={peek ? <Link className="button primary" href={`/dashboard/subscriptions/${peek.subscription_id}`}>Open subscription</Link> : undefined}>
        {peek && (
          <dl className="stack" style={{ margin: 0 }}>
            <div><dt className="muted small">Used</dt><dd style={{ margin: 0 }}>{Number(peek.quantity)} {peek.unit_label} across {peek.records} {peek.records === 1 ? 'record' : 'records'}</dd></div>
            <div><dt className="muted small">Billed at add-on price</dt><dd style={{ margin: 0 }}>{peek.billing_charge === null ? `No ${peek.currency} price` : cur(peek.billing_charge, peek.currency)}</dd></div>
            <div><dt className="muted small">With tiers</dt><dd style={{ margin: 0 }}>{peek.tiered_charge === null ? 'No tiers' : cur(peek.tiered_charge, peek.currency)}</dd></div>
            <div><dt className="muted small">Next invoice</dt><dd style={{ margin: 0 }}>{day(peek.next_billing_date)}</dd></div>
          </dl>
        )}
      </Drawer>
      {recording && <RecordForm data={data} onClose={() => setRecording(false)} onSaved={load} />}
      {tiers && <TierForm addon={tiers} onClose={() => setTiers(null)} onSaved={load} />}
    </div>
  );
}

function RecordForm({ data, onClose, onSaved }: { data: Data; onClose: () => void; onSaved: () => void }) {
  const [sub, setSub] = useState('');
  const [addon, setAddon] = useState('');
  const [quantity, setQuantity] = useState('');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const chosen = data.subscriptions.find((s) => s.id === sub);
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('billing', 'record_usage', { p_sub: sub, p_addon: addon, p_quantity: Number(quantity), p_note: note || null, p_at: null });
      toast.success('Usage recorded', { detail: 'It goes on the next invoice' });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title="Record usage" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Subscription
            <select required value={sub} onChange={(e) => { setSub(e.target.value); setAddon(''); }}>
              <option value="">Choose a subscription</option>
              {data.subscriptions.map((s) => <option key={s.id} value={s.id}>#{s.number} {s.customer}</option>)}
            </select>
          </label>
          <label>Add-on
            <select required value={addon} onChange={(e) => setAddon(e.target.value)} disabled={!chosen}>
              <option value="">{chosen && chosen.addons.length === 0 ? 'No add-ons on this plan' : 'Choose an add-on'}</option>
              {chosen?.addons.map((a) => <option key={a.id} value={a.id}>{a.name} ({cur(a.price, chosen.currency)} per {a.unit_label})</option>)}
            </select>
          </label>
          <label>Quantity<input required type="number" min="0.001" step="0.001" value={quantity} onChange={(e) => setQuantity(e.target.value)} /></label>
          <label>Note<input maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy}>Record usage</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function TierForm({ addon, onClose, onSaved }: { addon: Addon; onClose: () => void; onSaved: () => void }) {
  const currencies = Object.keys(addon.prices || {});
  const [currency, setCurrency] = useState(currencies[0] || 'USD');
  const rowsFor = (c: string) => {
    const list = addon.tiers.filter((t) => t.currency === c).map((t) => ({ from_quantity: String(Number(t.from_quantity)), unit_price: String(Number(t.unit_price)) }));
    return list.length ? list : [{ from_quantity: '0', unit_price: addon.prices?.[c] || '' }];
  };
  const [rows, setRows] = useState(rowsFor(currency));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_usage_tiers', { p_addon: addon.id, p_currency: currency, p_tiers: rows });
      toast.success('Tiers saved', { detail: `${addon.name}, ${currency}` });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title={`Tiered prices for ${addon.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">Graduated: each band of {addon.unit_label}s is charged at its own price. The first tier starts at 0. Remove every tier to go back to the flat price.</p>
        {currencies.length > 1 && (
          <label>Currency<select value={currency} onChange={(e) => { setCurrency(e.target.value); setRows(rowsFor(e.target.value)); }}>{currencies.map((c) => <option key={c}>{c}</option>)}</select></label>
        )}
        <div className={r.lineGrid}>
          {rows.map((row, i) => (
            <div key={i} className={r.lineRow}>
              <label>From quantity<input required type="number" min="0" step="0.001" value={row.from_quantity} onChange={(e) => setRows(rows.map((x, n) => (n === i ? { ...x, from_quantity: e.target.value } : x)))} /></label>
              <label>Price each ({currency})<input required type="number" min="0" step="0.0001" value={row.unit_price} onChange={(e) => setRows(rows.map((x, n) => (n === i ? { ...x, unit_price: e.target.value } : x)))} /></label>
              <button type="button" aria-label="Remove tier" onClick={() => setRows(rows.filter((_, n) => n !== i))}>×</button>
            </div>
          ))}
        </div>
        <button type="button" onClick={() => setRows([...rows, { from_quantity: '', unit_price: '' }])}>Add tier</button>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy}>Save tiers</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
