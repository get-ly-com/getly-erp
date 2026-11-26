import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import TravelNav from '@/components/TravelNav';
import { rpc } from '@/lib/db';
import { CLASS_LABEL, cur, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import type { TravelData } from './index';
import tv from '@/styles/travel.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function TravelPolicy() {
  return <AppShell><PolicyApp /></AppShell>;
}

function PolicyApp() {
  const [data, setData] = useState<TravelData | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      setData(await rpc<TravelData>('revenue', 'travel_overview'));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Travel policy</h1>
        <p className="muted">The rules every trip request is checked against: class of travel, hotel caps by city, per-diem rates by country and how far ahead to book.</p>
      </div>
    </div>
  );

  if (error && !data) return <div className={`stack ${tv.page}`}><TravelNav />{head}<ErrorNotice title="The policy didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className={`stack ${tv.page}`}><TravelNav />{head}<SkeletonTable rows={6} columns={4} /></div>;

  return (
    <div className={`stack ${tv.page}`}>
      <TravelNav />
      {head}
      <p className="notice" role="status">{data.policy_saved ? 'Your travel policy is in use.' : 'The default travel policy is in use until you save your own.'} {data.per_diems.length} per-diem {data.per_diems.length === 1 ? 'rate' : 'rates'}, {data.tiers.length} {data.tiers.length === 1 ? 'city' : 'cities'} with a tier.{!data.can_manage && ' Only owners and admins can change it.'}</p>
      <div className={r.grid}>
        <PolicyCard data={data} onSaved={load} />
        <PerDiems data={data} onSaved={load} />
        <CityTiers data={data} onSaved={load} />
      </div>
    </div>
  );
}

function PolicyCard({ data, onSaved }: { data: TravelData; onSaved: () => void }) {
  const p = data.policy;
  const [form, setForm] = useState({
    currency: p.currency, advance_days: p.advance_days, short_class: p.short_class, long_class: p.long_class, long_haul_hours: p.long_haul_hours,
    hotel_cap_1: p.hotel_cap_1, hotel_cap_2: p.hotel_cap_2, hotel_cap_3: p.hotel_cap_3, default_tier: p.default_tier, travel_day_percent: p.travel_day_percent, notes: p.notes || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setForm((f) => ({ ...f, [k]: v }));
  const off = !data.can_manage;
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_travel_policy', { p_data: form });
      toast.success('Travel policy saved', { detail: 'New requests are checked against it straight away' });
      setError('');
      await onSaved();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <form className="card" onSubmit={submit}>
      <h3 className={r.title}>Rules</h3>
      <fieldset disabled={off} style={{ border: 0, padding: 0, margin: 0 }}>
        <div className="form-grid">
          <label>Currency<input required maxLength={3} value={form.currency} onChange={(e) => set('currency', e.target.value.toUpperCase())} /></label>
          <label>Book at least (days ahead)<input type="number" min="0" max="180" value={form.advance_days} onChange={(e) => set('advance_days', e.target.value)} /></label>
          <label>Long-haul from (hours)<input type="number" min="1" max="24" step="0.5" value={form.long_haul_hours} onChange={(e) => set('long_haul_hours', e.target.value)} /></label>
          <label>Shorter flights
            <select value={form.short_class} onChange={(e) => set('short_class', e.target.value)}>{Object.entries(CLASS_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>
          </label>
          <label>Long-haul flights
            <select value={form.long_class} onChange={(e) => set('long_class', e.target.value)}>{Object.entries(CLASS_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>
          </label>
          <label>Hotel cap, tier 1 city<input type="number" min="0" step="1" value={form.hotel_cap_1} onChange={(e) => set('hotel_cap_1', e.target.value)} /></label>
          <label>Hotel cap, tier 2 city<input type="number" min="0" step="1" value={form.hotel_cap_2} onChange={(e) => set('hotel_cap_2', e.target.value)} /></label>
          <label>Hotel cap, tier 3 city<input type="number" min="0" step="1" value={form.hotel_cap_3} onChange={(e) => set('hotel_cap_3', e.target.value)} /></label>
          <label>Cities not listed are
            <select value={form.default_tier} onChange={(e) => set('default_tier', e.target.value)}><option value={1}>Tier 1</option><option value={2}>Tier 2</option><option value={3}>Tier 3</option></select>
          </label>
          <label>Per diem on travel days (%)<input type="number" min="0" max="100" value={form.travel_day_percent} onChange={(e) => set('travel_day_percent', e.target.value)} /></label>
        </div>
        <label>Notes for travellers<textarea rows={3} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
      </fieldset>
      <p className="muted small">Hotel caps are per night in {form.currency}. The first and last day of a trip get {form.travel_day_percent}% of the per-diem rate; full days in between get all of it.</p>
      <ErrorNotice message={error} />
      {!off && <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save policy'}</button></div>}
    </form>
  );
}

function PerDiems({ data, onSaved }: { data: TravelData; onSaved: () => void }) {
  const [row, setRow] = useState({ country: '', country_name: '', city: '', daily_rate: '' });
  const [edits, setEdits] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();
  const c = data.policy.currency;
  const save = (id: string | null, payload: any, done: string) => run(async () => {
    try {
      await rpc('revenue', 'save_per_diem', { p_id: id, p_data: payload });
      toast.success(done);
      if (!id) setRow({ country: '', country_name: '', city: '', daily_rate: '' });
      await onSaved();
    } catch (err) { toast.error('Could not save', { detail: errorText(err) }); }
  });
  const remove = (id: string) => run(async () => {
    try { await rpc('revenue', 'delete_per_diem', { p_id: id }); await onSaved(); } catch (err) { toast.error('Could not remove', { detail: errorText(err) }); }
  });
  return (
    <section className="card">
      <h3 className={r.title}>Per-diem rates <span className="muted small">A day, in {c}. A city rate beats the country rate.</span></h3>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Country</th><th>City</th><th className="num">Daily rate</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {data.per_diems.map((p) => (
              <tr key={p.id}>
                <td>{p.country_name} <span className="muted small">{p.country}</span></td>
                <td>{p.city || <span className="muted">Whole country</span>}</td>
                <td className="num">{data.can_manage ? (
                  <input aria-label={`Daily rate for ${p.city || p.country_name}`} type="number" min="0" step="0.5" style={{ width: 96, textAlign: 'right' }}
                    value={edits[p.id] ?? String(Number(p.daily_rate))} onChange={(e) => setEdits({ ...edits, [p.id]: e.target.value })}
                    onBlur={() => { if (edits[p.id] !== undefined && Number(edits[p.id]) !== Number(p.daily_rate)) save(p.id, { ...p, daily_rate: edits[p.id] }, 'Rate saved'); }} />
                ) : cur(p.daily_rate, c)}</td>
                <td>{data.can_manage && <button className="small danger" disabled={busy} aria-label={`Remove rate for ${p.city || p.country_name}`} onClick={async () => { if ((await confirmDialog(`Remove the per-diem rate for ${p.city || p.country_name}?`))) remove(p.id); }}>Remove</button>}</td>
              </tr>
            ))}
            {data.can_manage && (
              <tr>
                <td><div className={r.row}><input aria-label="Country code" placeholder="GB" maxLength={2} style={{ width: 52 }} value={row.country} onChange={(e) => setRow({ ...row, country: e.target.value.toUpperCase() })} />
                  <input aria-label="Country name" placeholder="United Kingdom" maxLength={100} value={row.country_name} onChange={(e) => setRow({ ...row, country_name: e.target.value })} /></div></td>
                <td><input aria-label="City" placeholder="Optional" maxLength={100} value={row.city} onChange={(e) => setRow({ ...row, city: e.target.value })} /></td>
                <td className="num"><input aria-label="Daily rate" type="number" min="0" step="0.5" style={{ width: 96 }} value={row.daily_rate} onChange={(e) => setRow({ ...row, daily_rate: e.target.value })} /></td>
                <td><button className="small primary" disabled={busy || !row.country || !row.country_name || row.daily_rate === ''} onClick={() => save(null, row, 'Rate added')}>Add</button></td>
              </tr>
            )}
          </tbody>
        </table>
      </div>
      <p className="muted small">These are your company’s own rates. Many companies start from their government’s published rates and round them.</p>
    </section>
  );
}

function CityTiers({ data, onSaved }: { data: TravelData; onSaved: () => void }) {
  const [row, setRow] = useState({ city: '', country: '', tier: '1' });
  const { busy, run } = useSubmit();
  const p = data.policy;
  const save = (id: string | null, payload: any, done: string) => run(async () => {
    try {
      await rpc('revenue', 'save_city_tier', { p_id: id, p_data: payload });
      toast.success(done);
      if (!id) setRow({ city: '', country: '', tier: '1' });
      await onSaved();
    } catch (err) { toast.error('Could not save', { detail: errorText(err) }); }
  });
  const remove = (id: string) => run(async () => {
    try { await rpc('revenue', 'delete_city_tier', { p_id: id }); await onSaved(); } catch (err) { toast.error('Could not remove', { detail: errorText(err) }); }
  });
  const cap = (tier: number) => cur(tier === 1 ? p.hotel_cap_1 : tier === 2 ? p.hotel_cap_2 : p.hotel_cap_3, p.currency);
  return (
    <section className="card">
      <h3 className={r.title}>City tiers <span className="muted small">Sets the hotel cap. Unlisted cities are tier {p.default_tier}.</span></h3>
      <div className="table-wrap">
        <table>
          <thead><tr><th>City</th><th>Tier</th><th className="num">Hotel cap</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>
            {data.tiers.map((t) => (
              <tr key={t.id}>
                <td>{t.city} <span className="muted small">{t.country}</span></td>
                <td>{data.can_manage ? (
                  <select aria-label={`Tier for ${t.city}`} value={t.tier} disabled={busy} onChange={(e) => save(t.id, { ...t, tier: e.target.value }, 'Tier changed')}>
                    <option value={1}>Tier 1</option><option value={2}>Tier 2</option><option value={3}>Tier 3</option>
                  </select>
                ) : `Tier ${t.tier}`}</td>
                <td className="num">{cap(t.tier)}</td>
                <td>{data.can_manage && <button className="small danger" disabled={busy} aria-label={`Remove ${t.city}`} onClick={async () => { if ((await confirmDialog(`Remove ${t.city}? It falls back to tier ${p.default_tier}.`))) remove(t.id); }}>Remove</button>}</td>
              </tr>
            ))}
            {data.can_manage && (
              <tr>
                <td><div className={r.row}><input aria-label="City" placeholder="City" maxLength={100} value={row.city} onChange={(e) => setRow({ ...row, city: e.target.value })} />
                  <input aria-label="Country code" placeholder="US" maxLength={2} style={{ width: 52 }} value={row.country} onChange={(e) => setRow({ ...row, country: e.target.value.toUpperCase() })} /></div></td>
                <td><select aria-label="Tier" value={row.tier} onChange={(e) => setRow({ ...row, tier: e.target.value })}><option value="1">Tier 1</option><option value="2">Tier 2</option><option value="3">Tier 3</option></select></td>
                <td className="num">{cap(Number(row.tier))}</td>
                <td><button className="small primary" disabled={busy || !row.city || !row.country} onClick={() => save(null, row, 'City added')}>Add</button></td>
              </tr>
            )}
          </tbody>
        </table>
      </div>
    </section>
  );
}
