import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { count } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Shop > Shipping rates: delivery zones (countries, postcode starts) and the options inside each (Standard, Express...).
// Once a zone has an active option, zones replace the flat shipping fee from Settings at the web shop checkout.
// The checkout checks the chosen option against the address again on the server (commerce.sf_shipping_apply).
export default function ShopShippingRates() {
  return <AppShell><RatesApp /></AppShell>;
}

type Rate = {
  id: string; zone_id: string; name: string; price: number; free_over: number | null; min_order: number | null; max_order: number | null;
  min_weight: number | null; max_weight: number | null; days_min: number | null; days_max: number | null; sort: number; active: boolean;
};
type Zone = { id: string; name: string; countries: string[]; postcodes: string[]; sort: number; active: boolean; rates: Rate[]; orders_30d: number };
type Data = { currency: string; shipping_fee: number; free_shipping_over: number | null; zones_on: boolean; no_weight: number; zones: Zone[] };

const blank = (v: unknown) => (v === null || v === undefined ? '' : String(v));
const num = (v: string) => (v.trim() === '' ? null : Number(v));
const days = (r: Rate) => {
  const lo = r.days_min ?? r.days_max;
  const hi = r.days_max ?? r.days_min;
  if (lo == null || hi == null) return '';
  return lo === hi ? `${lo} ${lo === 1 ? 'day' : 'days'}` : `${lo} to ${hi} days`;
};

function RatesApp() {
  const account = useAccount();
  const canManage = !!account?.isManager;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [zoneForm, setZoneForm] = useState<Partial<Zone> | null>(null);
  const [rateForm, setRateForm] = useState<Partial<Rate> | null>(null);
  const [find, setFind] = useState('');

  const load = useCallback(async () => {
    try {
      setData(await rpc('commerce', 'shipping_setup'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const zones = useMemo(() => {
    const q = find.trim().toLowerCase();
    const all = data?.zones || [];
    return q ? all.filter((z) => [z.name, ...z.countries, ...z.postcodes, ...z.rates.map((r) => r.name)].some((v) => String(v).toLowerCase().includes(q))) : all;
  }, [data, find]);

  // Deleting cannot be undone, so ask first; past orders keep the shipping they paid
  const remove = async (target: { kind: 'zone' | 'rate'; id: string; name: string }) => {
    const ok = await confirmDialog(target.kind === 'zone' ? `Delete the zone ${target.name}?` : `Delete the option ${target.name}?`, {
      detail: `${target.kind === 'zone' ? 'All its delivery options are removed. Addresses in it can no longer order delivery unless another zone covers them.' : 'It is no longer offered at checkout.'} Past orders keep the shipping they paid. This can’t be undone.`,
      confirmLabel: 'Delete',
      danger: true
    });
    if (!ok) return;
    try {
      await rpc('commerce', target.kind === 'zone' ? 'delete_shipping_zone' : 'delete_shipping_rate', { p_id: target.id });
      toast.success(target.kind === 'zone' ? 'Zone deleted' : 'Option deleted', { detail: target.name });
      load();
    } catch (err: any) {
      toast.error('Could not delete', { detail: err.message });
    }
  };

  const cur = data?.currency;
  const head = (
    <div className="page-head">
      <div>
        <h1>Shipping rates</h1>
        <p className="muted">Set where you deliver and what it costs. Shoppers pick an option at checkout and the price is checked again when they order.</p>
      </div>
      {canManage && <button className="primary" onClick={() => setZoneForm({ active: true, countries: [], postcodes: [] })}><Icon name="plus" size={16} /> New zone</button>}
    </div>
  );

  if (error && !data) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Shipping rates didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<div role="status" aria-label="Loading shipping rates"><SkeletonTable rows={4} columns={5} /></div></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <p className="notice" style={{ margin: 0 }}>
        {data.zones_on
          ? 'Zones are on. The flat fee in Shop settings is not used for delivery any more. Addresses outside every zone cannot order delivery.'
          : `No zones yet, so the web shop uses the flat fee from Shop settings (${Number(data.shipping_fee) > 0 ? amount(data.shipping_fee, cur) : 'free'}${data.free_shipping_over ? `, free over ${amount(data.free_shipping_over, cur)}` : ''}). Add a zone with at least one option to switch to zones.`}
      </p>
      {data.no_weight > 0 && data.zones.some((z) => z.rates.some((r) => r.min_weight != null || r.max_weight != null)) && (
        <p className="notice" style={{ margin: 0 }}>{count(data.no_weight)} online {data.no_weight === 1 ? 'product has' : 'products have'} no weight, so {data.no_weight === 1 ? 'it counts' : 'they count'} as 0 kg for weight bands. Add weights under Inventory.</p>
      )}

      {data.zones.length > 3 && (
        <label>Find a zone<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Zone, country, postcode or option" /></label>
      )}

      {data.zones.length > 0 && zones.length === 0 && (
        <div className="card"><EmptyState compact icon="search" title="No zone matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} /></div>
      )}

      {data.zones.length === 0 ? (
        <div className="card"><EmptyState icon="shop" title="No delivery zones yet" line="For example: a zone for your own country with Standard and Express, and a zone for everywhere else."
          action={canManage ? { label: 'New zone', onClick: () => setZoneForm({ active: true, countries: [], postcodes: [] }) } : undefined} /></div>
      ) : zones.map((z) => (
        <section key={z.id} className="card stack" aria-label={`Zone ${z.name}`}>
          <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'flex-start' }}>
            <div>
              <h2 className={s.title} style={{ margin: 0 }}>{z.name} {!z.active && <span className="badge void">Off</span>}</h2>
              <p className="muted small" style={{ margin: '4px 0 0' }}>
                {z.countries.length ? z.countries.join(', ') : 'Every country'}
                {z.postcodes.length ? ` · postcodes starting ${z.postcodes.slice(0, 8).join(', ')}${z.postcodes.length > 8 ? ` and ${count(z.postcodes.length - 8)} more` : ''}` : ''}
                {` · ${count(z.orders_30d)} ${z.orders_30d === 1 ? 'order' : 'orders'} in 30 days`}
              </p>
            </div>
            {canManage && (
              <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                <button type="button" onClick={() => setRateForm({ zone_id: z.id, active: true, price: 0 })}><Icon name="plus" size={14} /> Option</button>
                <button type="button" onClick={() => setZoneForm(z)}>Edit zone</button>
                <button type="button" className="danger" onClick={() => remove({ kind: 'zone', id: z.id, name: z.name })}>Delete</button>
              </div>
            )}
          </div>
          {z.rates.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No options yet. A zone is only used once it has an active option.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Option</th><th className="num">Price</th><th className={s.hidePhone}>Free over</th><th className={s.hidePhone}>Order value</th><th className={s.hidePhone}>Weight</th><th>Delivery</th>{canManage && <th><span className="sr-only">Actions</span></th>}</tr></thead>
                <tbody>
                  {z.rates.map((r) => (
                    <tr key={r.id}>
                      <td>{r.name} {!r.active && <span className="badge void">Off</span>}</td>
                      <td className="num">{Number(r.price) > 0 ? amount(r.price, cur) : 'Free'}</td>
                      <td className={s.hidePhone}>{r.free_over ? amount(r.free_over, cur) : '-'}</td>
                      <td className={s.hidePhone}>{r.min_order == null && r.max_order == null ? 'Any' : `${r.min_order != null ? amount(r.min_order, cur) : '0'} to ${r.max_order != null ? amount(r.max_order, cur) : 'any'}`}</td>
                      <td className={s.hidePhone}>{r.min_weight == null && r.max_weight == null ? 'Any' : `${Number(r.min_weight ?? 0).toLocaleString()} to ${r.max_weight != null ? Number(r.max_weight).toLocaleString() : 'any'} kg`}</td>
                      <td>{days(r) || '-'}</td>
                      {canManage && (
                        <td className="num" style={{ whiteSpace: 'nowrap' }}>
                          <button type="button" className="small" aria-label={`Edit ${r.name}`} onClick={() => setRateForm(r)}>Edit</button>{' '}
                          <button type="button" className="small danger" aria-label={`Delete ${r.name}`} onClick={() => remove({ kind: 'rate', id: r.id, name: r.name })}>Delete</button>
                        </td>
                      )}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>
      ))}

      {data.zones.length > 0 && <TryAddress currency={cur} />}

      {zoneForm && <ZoneForm zone={zoneForm} onClose={() => setZoneForm(null)} onSaved={() => { setZoneForm(null); load(); }} />}
      {rateForm && <RateForm rate={rateForm} currency={cur} onClose={() => setRateForm(null)} onSaved={() => { setRateForm(null); load(); }} />}
    </div>
  );
}

function ZoneForm({ zone, onClose, onSaved }: { zone: Partial<Zone>; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ name: zone.name || '', countries: (zone.countries || []).join(', '), postcodes: (zone.postcodes || []).join(', '), sort: blank(zone.sort ?? 0), active: zone.active !== false });
  // Who pays import duties for this zone, and an optional estimate the product page shows (migration 1512)
  const [duty, setDuty] = useState({ by: 'none', pct: '' });
  useEffect(() => {
    if (!zone.id) return;
    rpc('commerce', 'zone_duties').then((d: any) => { const z = d?.[zone.id as string]; if (z) setDuty({ by: z.duties_by || 'none', pct: z.duty_pct != null ? String(Number(z.duty_pct)) : '' }); }).catch(() => undefined);
  }, [zone.id]);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        const saved: any = await rpc('commerce', 'save_shipping_zone', { p_data: { id: zone.id || null, name: form.name, countries: form.countries, postcodes: form.postcodes, sort: form.sort || 0, active: form.active } });
        if (saved?.id) await rpc('commerce', 'set_zone_duties', { p_zone: saved.id, p_by: duty.by, p_pct: duty.by === 'shopper' && duty.pct !== '' ? Number(duty.pct) : null });
        toast.success(zone.id ? 'Zone saved' : 'Zone added', { detail: form.name });
        onSaved();
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };
  return (
    <Modal title={zone.id ? 'Edit zone' : 'New zone'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <label>Name<input required maxLength={80} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="For example UK mainland" /></label>
        <label>Countries
          <textarea rows={2} value={form.countries} onChange={(e) => setForm({ ...form, countries: e.target.value })} placeholder="United Kingdom, UK" />
          <span className="muted small">Separate with commas. Add every spelling shoppers might type (for example United Kingdom, UK). Leave empty for every country.</span>
        </label>
        <label>Postcode starts
          <textarea rows={2} value={form.postcodes} onChange={(e) => setForm({ ...form, postcodes: e.target.value })} placeholder="Optional, for example BT, HS, ZE" />
          <span className="muted small">Only addresses whose postcode starts with one of these. A postcode zone wins over a country zone.</span>
        </label>
        <label>Import duties for this zone
          <select value={duty.by} onChange={(e) => setDuty({ ...duty, by: e.target.value })}>
            <option value="none">No duties (same country, or not shown)</option>
            <option value="shop">Included in the price: we pay them</option>
            <option value="shopper">Paid by the shopper on arrival</option>
          </select>
          <span className="muted small">Shown on every product page for shoppers in this zone, before checkout.</span>
        </label>
        {duty.by === 'shopper' && (
          <label>Estimated duty and import tax (%)
            <input type="number" inputMode="decimal" min={0} max={100} step="0.1" value={duty.pct} onChange={(e) => setDuty({ ...duty, pct: e.target.value })} placeholder="Optional, e.g. 20" />
            <span className="muted small">Shown as an estimate. Leave empty to just say duties may be due.</span>
          </label>
        )}
        <div className="form-grid">
          <label>Order on the list<input type="number" inputMode="numeric" min={-10000} max={10000} value={form.sort} onChange={(e) => setForm({ ...form, sort: e.target.value })} /></label>
          <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} style={{ width: 'auto' }} /> Zone is on</label>
        </div>
        {problem && <p className="error" role="alert" style={{ margin: 0 }}>{problem}</p>}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{zone.id ? 'Save zone' : 'Add zone'}</button></div>
      </form>
    </Modal>
  );
}

function RateForm({ rate, currency, onClose, onSaved }: { rate: Partial<Rate>; currency?: string; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: rate.name || '', price: blank(rate.price ?? 0), free_over: blank(rate.free_over), min_order: blank(rate.min_order), max_order: blank(rate.max_order),
    min_weight: blank(rate.min_weight), max_weight: blank(rate.max_weight), days_min: blank(rate.days_min), days_max: blank(rate.days_max),
    sort: blank(rate.sort ?? 0), active: rate.active !== false
  });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, value: string | boolean) => setForm((f) => ({ ...f, [key]: value }));
  const save = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        await rpc('commerce', 'save_shipping_rate', { p_data: {
          id: rate.id || null, zone_id: rate.zone_id, name: form.name, price: num(form.price) ?? 0, free_over: num(form.free_over),
          min_order: num(form.min_order), max_order: num(form.max_order), min_weight: num(form.min_weight), max_weight: num(form.max_weight),
          days_min: num(form.days_min), days_max: num(form.days_max), sort: num(form.sort) ?? 0, active: form.active
        } });
        toast.success(rate.id ? 'Option saved' : 'Option added', { detail: form.name });
        onSaved();
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };
  return (
    <Modal title={rate.id ? 'Edit delivery option' : 'New delivery option'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Name<input required maxLength={80} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Standard" /></label>
          <label>Price ({currency})<input type="number" inputMode="decimal" min={0} max={99999} step="0.01" required value={form.price} onChange={(e) => set('price', e.target.value)} /></label>
          <label>Free over<input type="number" inputMode="decimal" min={0.01} step="0.01" value={form.free_over} onChange={(e) => set('free_over', e.target.value)} placeholder="Optional" /></label>
          <label>Order on the list<input type="number" inputMode="numeric" min={-10000} max={10000} value={form.sort} onChange={(e) => set('sort', e.target.value)} /></label>
          <label>Smallest order<input type="number" inputMode="decimal" min={0} step="0.01" value={form.min_order} onChange={(e) => set('min_order', e.target.value)} placeholder="Any" /></label>
          <label>Largest order<input type="number" inputMode="decimal" min={0.01} step="0.01" value={form.max_order} onChange={(e) => set('max_order', e.target.value)} placeholder="Any" /></label>
          <label>Lowest weight (kg)<input type="number" inputMode="decimal" min={0} step="0.001" value={form.min_weight} onChange={(e) => set('min_weight', e.target.value)} placeholder="Any" /></label>
          <label>Highest weight (kg)<input type="number" inputMode="decimal" min={0.001} step="0.001" value={form.max_weight} onChange={(e) => set('max_weight', e.target.value)} placeholder="Any" /></label>
          <label>Fastest (days)<input type="number" inputMode="numeric" min={0} max={365} value={form.days_min} onChange={(e) => set('days_min', e.target.value)} placeholder="Optional" /></label>
          <label>Slowest (days)<input type="number" inputMode="numeric" min={0} max={365} value={form.days_max} onChange={(e) => set('days_max', e.target.value)} placeholder="Optional" /></label>
        </div>
        <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}><input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} style={{ width: 'auto' }} /> Shoppers can choose this option</label>
        <p className="muted small" style={{ margin: 0 }}>Order value is before tax and discount codes. The option only shows when the cart fits its order value and weight.</p>
        {problem && <p className="error" role="alert" style={{ margin: 0 }}>{problem}</p>}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{rate.id ? 'Save option' : 'Add option'}</button></div>
      </form>
    </Modal>
  );
}

// Check what a shopper at an address would be offered
function TryAddress({ currency }: { currency?: string }) {
  const [form, setForm] = useState({ country: '', postcode: '', subtotal: '', weight: '' });
  const [result, setResult] = useState<{ zone: string | null; rates: { id: string; name: string; price: number }[] } | null>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const go = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        setResult(await rpc('commerce', 'shipping_try', { p_data: { country: form.country, postcode: form.postcode, subtotal: num(form.subtotal) ?? 0, weight: num(form.weight) ?? 0 } }));
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };
  return (
    <section className="card stack" aria-label="Try an address">
      <h2 className={s.title} style={{ margin: 0 }}>Try an address</h2>
      <form className="form-grid" onSubmit={go}>
        <label>Country<input maxLength={60} value={form.country} onChange={(e) => setForm({ ...form, country: e.target.value })} /></label>
        <label>Postcode<input maxLength={20} value={form.postcode} onChange={(e) => setForm({ ...form, postcode: e.target.value })} /></label>
        <label>Order value<input type="number" inputMode="decimal" min={0} step="0.01" value={form.subtotal} onChange={(e) => setForm({ ...form, subtotal: e.target.value })} /></label>
        <label>Weight (kg)<input type="number" inputMode="decimal" min={0} step="0.001" value={form.weight} onChange={(e) => setForm({ ...form, weight: e.target.value })} /></label>
        <div className="form-actions" style={{ gridColumn: '1 / -1' }}><button disabled={busy}>Show options</button></div>
      </form>
      {problem && <p className="error" role="alert" style={{ margin: 0 }}>{problem}</p>}
      <div aria-live="polite">{result && (
        result.rates.length === 0
          ? <p className="error" style={{ margin: 0 }}>{result.zone ? `Zone ${result.zone} has no option for this order value or weight.` : 'No zone covers this address. Shoppers there can only choose pickup.'}</p>
          : <p style={{ margin: 0 }}>Zone <strong>{result.zone}</strong>: {result.rates.map((r) => `${r.name} ${Number(r.price) > 0 ? amount(r.price, currency) : 'free'}`).join(', ')}</p>
      )}</div>
    </section>
  );
}
