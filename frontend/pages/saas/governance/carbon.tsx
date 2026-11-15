import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { FormEvent, useState } from 'react';
import { SkeletonText } from '@/components/Skeleton';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Bars, Card, GovPage, Loading, Meter, Pill, Stat, Tabs, co2, confirmDelete, money, monthName, monthYear, num, todayIso, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Carbon() {
  return <AppShell><CarbonApp /></AppShell>;
}

type Factor = { id: string; library_key: string | null; scope: number; kind: string; category: string; name: string; unit: string; kg_per_unit: number; code: string | null; source: string; source_year: number | null; source_url: string | null; note: string; library_value: number | null; used: boolean };
type SpendGroup = { group_kind: string; group_key: string; label: string; account: string | null; account_id: string | null; lines: number; amount: number; kg: number | null; rule_id: string | null; match_kind: string | null; factor_id: string | null; excluded: boolean; unmapped_lines: number };
type Target = { id: string; scope: string; baseline_year: number; target_year: number; reduction_pct: number; note: string; baseline_kg: number; target_kg: number; expected_kg: number; this_year_kg: number | null; months: number };
type Data = {
  year: number; base: string; revenue: number;
  totals: { s1: number; s2: number; s3: number; all: number }; last_year: { all: number; s1: number; s2: number; s3: number };
  months: { month: string; s1: number; s2: number; s3: number }[];
  sources: { factor_id: string; name: string; scope: number; kind: string; category: string; kg: number }[];
  factors: Factor[];
  activity: { id: string; factor_id: string; factor: string; unit: string; scope: number; month: string; quantity: number; site: string; note: string; kg: number }[];
  spend: SpendGroup[]; rules: { id: string; match_kind: string; match_key: string; label: string; factor_id: string | null; factor: string | null; excluded: boolean; note: string }[];
  spend_total: number; spend_counted: number; spend_unmapped: number; targets: Target[]; years: number[];
};
type Tab = 'activity' | 'spend' | 'factors' | 'targets';
const SCOPE_TARGET: Record<string, string> = { all: 'All scopes', '12': 'Scopes 1 and 2', '3': 'Scope 3' };
const TITLE = 'Carbon';
const LINE = 'Your greenhouse gas emissions from fuel and electricity you enter, and from what you buy, worked out from your bills and expenses using published emission factors.';

function CarbonApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [year, setYear] = useState(new Date().getFullYear());
  const { data, error, reload } = useRpc<Data>('carbon', { p_year: year }, [year]);
  const [tab, setTab] = useState<Tab>('activity');
  const [activity, setActivity] = useState<Data['activity'][number] | 'new' | null>(null);
  const [factor, setFactor] = useState<Factor | 'new' | null>(null);
  const [target, setTarget] = useState<Target | 'new' | null>(null);
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const t = data.totals;
  const change = data.last_year.all > 0 ? ((t.all - data.last_year.all) / data.last_year.all) * 100 : null;
  const intensity = data.revenue > 0 ? t.all / (data.revenue / 1000) : null;
  const factorsUsed = Array.from(new Set(data.factors.filter((f) => f.used).map((f) => `${f.source}${f.source_year ? ` (${f.source_year})` : ''}`)));
  const isPartial = year === new Date().getFullYear();

  return (
    <GovPage title={TITLE} line={LINE} actions={<>
      <select aria-label="Year" value={year} onChange={(e) => setYear(Number(e.target.value))}>{data.years.map((y) => <option key={y} value={y}>{y}</option>)}</select>
      <Link className="button" href="/saas/governance/supplier-emissions">Supplier figures</Link>
      {canEdit && <button className="primary" onClick={() => { setTab('activity'); setActivity('new'); }}>Add fuel or electricity</button>}
    </>}>
      <div className="stats">
        <Stat label={`Total ${year}${isPartial ? ' so far' : ''}`} value={co2(t.all)} note={change === null ? 'CO2 equivalent' : `${change > 0 ? 'Up' : 'Down'} ${Math.abs(change).toFixed(0)}% on all of ${year - 1}`} tone={change === null ? undefined : change > 0 ? 'bad' : 'good'} />
        <Stat label="Scope 1, fuel you burn" value={co2(t.s1)} note={data.last_year.s1 ? `${co2(data.last_year.s1)} in ${year - 1}` : 'Vans, heating'} />
        <Stat label="Scope 2, electricity" value={co2(t.s2)} note={data.last_year.s2 ? `${co2(data.last_year.s2)} in ${year - 1}` : 'Location-based'} />
        <Stat label="Scope 3, what you buy" value={co2(t.s3)} note={<>From {money(data.spend_counted, data.base)} of bills and expenses, plus <Link href="/saas/governance/supplier-emissions">supplier figures</Link></>} />
      </div>

      <div className={g.grid2}>
        <Card title="By month" aside={intensity !== null ? `${num(intensity)} kg for every ${data.base} 1,000 of sales` : undefined}>
          <Bars rows={data.months.map((m) => ({ label: monthName(m.month), parts: [Number(m.s1), Number(m.s2), Number(m.s3)] }))} series={['Scope 1', 'Scope 2', 'Scope 3']} format={(v) => co2(v)} />
        </Card>
        <Card title="Biggest sources">
          {data.sources.length === 0 ? <EmptyState compact icon="info" title="Nothing counted yet" line="Add fuel and electricity, and map your purchases below." /> : (
            <ul className={g.list}>
              {data.sources.slice(0, 7).map((s) => (
                <li key={s.factor_id}>
                  <div className={g.grow}><strong>{s.name}</strong><Meter pct={t.all ? (Number(s.kg) / Number(t.all)) * 100 : 0} tone="warn" label={s.name} /></div>
                  <span className="num" style={{ minWidth: 90, textAlign: 'right' }}>{co2(s.kg)}<div className="muted small">Scope {s.scope}</div></span>
                </li>
              ))}
            </ul>
          )}
        </Card>
      </div>

      {data.spend_unmapped > 0 && (
        <p className="notice">{money(data.spend_unmapped, data.base)} of bills and expenses in {year} aren’t counted yet because they have no emission factor. <button className="link always" onClick={() => setTab('spend')}>Map them</button></p>
      )}

      <Tabs<Tab> value={tab} onChange={setTab} options={[
        { id: 'activity', label: `Fuel and electricity (${data.activity.length})` },
        { id: 'spend', label: `Purchases (${data.spend.length})` },
        { id: 'targets', label: 'Targets' },
        { id: 'factors', label: 'Emission factors' }
      ]} />

      {tab === 'activity' && (
        <div className="card table-wrap">
          {data.activity.length === 0 ? (
            <EmptyState icon="info" title={`Nothing entered for ${year}`} line="Add the kWh from each electricity bill and the litres from fuel card statements." action={canEdit ? { label: 'Add fuel or electricity', onClick: () => setActivity('new') } : undefined} />
          ) : (
            <table>
              <thead><tr><th>Month</th><th>What</th><th>Site</th><th className="num">Used</th><th className="num">CO2e</th><th /></tr></thead>
              <tbody>
                {data.activity.map((a) => (
                  <tr key={a.id}>
                    <td>{monthYear(a.month)}</td>
                    <td>{a.factor}<div className="muted small">Scope {a.scope}</div></td>
                    <td className="wrap">{a.site || '-'}{a.note && <div className="muted small">{a.note}</div>}</td>
                    <td className="num">{num(a.quantity, 2)} {a.unit}</td>
                    <td className="num">{co2(a.kg)}</td>
                    <td className="row-actions">{canEdit && <button className="small" onClick={() => setActivity(a)}>Edit</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'spend' && <SpendTab data={data} year={year} canEdit={canEdit} onChanged={reload} />}

      {tab === 'targets' && (
        <div className="stack">
          {data.targets.length === 0 ? (
            <div className="card"><EmptyState icon="info" title="No target yet" line="A common start: cut Scope 1 and 2 by 42% by 2030 from a recent base year." action={canEdit ? { label: 'Set a target', onClick: () => setTarget('new') } : undefined} /></div>
          ) : data.targets.map((x) => {
            const onTrack = x.this_year_kg !== null && x.this_year_kg <= x.expected_kg;
            const done = x.baseline_kg > x.target_kg && x.this_year_kg !== null ? Math.max(0, Math.min(100, ((x.baseline_kg - x.this_year_kg) / (x.baseline_kg - x.target_kg)) * 100)) : 0;
            return (
              <Card key={x.id} title={`Cut ${SCOPE_TARGET[x.scope].toLowerCase()} by ${num(x.reduction_pct)}% by ${x.target_year}`} aside={canEdit ? <button className="small" onClick={() => setTarget(x)}>Edit</button> : undefined}>
                <div className={g.scopes}>
                  <div className={g.scope}><span className="muted small">Base year {x.baseline_year}</span><strong>{co2(x.baseline_kg)}</strong></div>
                  <div className={g.scope}><span className="muted small">This year, at today’s pace</span><strong className={x.this_year_kg === null ? '' : onTrack ? g.good : g.bad}>{x.this_year_kg === null ? '-' : co2(x.this_year_kg)}</strong><span className="muted small">{x.months} {x.months === 1 ? 'month' : 'months'} of data, scaled to a year</span></div>
                  <div className={g.scope}><span className="muted small">Target for {x.target_year}</span><strong>{co2(x.target_kg)}</strong><span className="muted small">On a straight line, {co2(x.expected_kg)} this year</span></div>
                </div>
                <div style={{ marginTop: 12 }}><Meter pct={done} tone={onTrack ? 'good' : 'warn'} label="Progress to target" /></div>
                <p className="muted small">{x.this_year_kg === null ? 'Add this year’s data to see progress.' : onTrack ? 'On track.' : `Behind the straight-line path by ${co2(x.this_year_kg - x.expected_kg)}.`}{x.note ? ` ${x.note}` : ''}</p>
              </Card>
            );
          })}
          {canEdit && data.targets.length > 0 && <div><button onClick={() => setTarget('new')}>Add another target</button></div>}
        </div>
      )}

      {tab === 'factors' && (
        <div className="card table-wrap">
          <div className="report-filters" style={{ justifyContent: 'space-between' }}>
            <span className="muted small">Your own copy of each factor. Change one to use a supplier’s or a local grid figure; the published value stays alongside.</span>
            {canEdit && <button className="small" onClick={() => setFactor('new')}>Add factor</button>}
          </div>
          <table>
            <thead><tr><th>Factor</th><th>Scope</th><th className="num">kg CO2e per unit</th><th>Source</th><th /></tr></thead>
            <tbody>
              {data.factors.map((f) => (
                <tr key={f.id}>
                  <td className="wrap"><strong>{f.name}</strong><div className="muted small">{f.category}{f.code ? ` · NAICS ${f.code}` : ''}{f.used ? ' · in use' : ''}</div></td>
                  <td>{f.scope}{f.kind === 'spend' ? ', spend' : ''}</td>
                  <td className="num">{num(f.kg_per_unit, 5)} / {f.unit}{f.library_value !== null && Number(f.library_value) !== Number(f.kg_per_unit) && <div className="muted small">Published {num(f.library_value, 5)}</div>}</td>
                  <td className="wrap small">{f.source_url ? <a href={f.source_url} target="_blank" rel="noreferrer">{f.source || 'Source'}</a> : f.source || '-'}{f.source_year ? `, ${f.source_year}` : ''}{f.note && <div className="muted">{f.note}</div>}</td>
                  <td className="row-actions">{canEdit && <button className="small" onClick={() => setFactor(f)}>Edit</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      <Card title="How this is worked out">
        <ul className="small" style={{ margin: 0, paddingLeft: 18, display: 'grid', gap: 4 }}>
          <li>Fuel and electricity: amount used times the factor for it. Electricity uses the location-based method (the average grid), not your tariff.</li>
          <li>Purchases: the amount on each bill line and expense, in {data.base}, times a spend-based factor for that kind of purchase. Vendor mapping wins over expense category, and category over account.</li>
          <li>Anything marked as counted elsewhere (such as the fuel bill when you enter litres) is left out, so nothing is counted twice.</li>
          <li>Sources in use: {factorsUsed.length ? factorsUsed.join('; ') : 'none yet'}.</li>
        </ul>
      </Card>

      {activity && <ActivityForm entry={activity === 'new' ? null : activity} factors={data.factors.filter((f) => f.kind === 'activity')} onClose={() => setActivity(null)} onSaved={() => { setActivity(null); reload(); }} />}
      {factor && <FactorForm factor={factor === 'new' ? null : factor} onClose={() => setFactor(null)} onSaved={() => { setFactor(null); reload(); }} />}
      {target && <TargetForm target={target === 'new' ? null : target} onClose={() => setTarget(null)} onSaved={() => { setTarget(null); reload(); }} />}
    </GovPage>
  );
}

function SpendTab({ data, year, canEdit, onChanged }: { data: Data; year: number; canEdit: boolean; onChanged: () => void }) {
  const [open, setOpen] = useState<string | null>(null);
  const [lines, setLines] = useState<any[] | null>(null);
  const { busy, run } = useSubmit();
  const spendFactors = data.factors.filter((f) => f.kind === 'spend');

  const map = (s: SpendGroup, value: string) => run(async () => {
    try {
      await rpc('grc', 'save_spend_rule', { p_data: {
        match_kind: s.group_kind, match_key: s.group_key, label: s.label,
        factor_id: value && value !== 'exclude' ? value : null, excluded: value === 'exclude',
        note: value === 'exclude' ? 'Counted another way' : ''
      } });
      toast.success(value === '' ? 'Mapping removed' : value === 'exclude' ? `${s.label} left out` : `${s.label} mapped`, { detail: value && value !== 'exclude' ? 'Every bill and expense like this now counts.' : undefined });
      onChanged();
    } catch (err: any) { toast.error('Couldn’t save it', { detail: err.message }); }
  });
  const show = (s: SpendGroup) => {
    const key = `${s.group_kind}:${s.group_key}`;
    if (open === key) { setOpen(null); return; }
    setOpen(key);
    setLines(null);
    rpc<any[]>('grc', 'spend_detail', { p_year: year, p_kind: s.group_kind, p_key: s.group_key }).then(setLines).catch(() => setLines([]));
  };

  if (data.spend.length === 0) return <div className="card"><EmptyState icon="invoice" title={`No bills or expenses in ${year}`} line="Purchases show here from Accounting, grouped by vendor or expense category." /></div>;
  return (
    <div className="card table-wrap">
      <div className="report-filters"><span className="muted small">Map each vendor or category once. New bills and expenses from them are counted automatically.</span></div>
      <table>
        <thead><tr><th>Bought from</th><th className="num">Spent</th><th>Factor</th><th className="num">CO2e</th></tr></thead>
        <tbody>
          {data.spend.map((s) => {
            const key = `${s.group_kind}:${s.group_key}`;
            const value = s.excluded ? 'exclude' : s.factor_id || '';
            const inherited = s.rule_id && s.match_kind !== s.group_kind;
            return [
              <tr key={key}>
                <td className="wrap"><button type="button" className="link always" onClick={() => show(s)}>{s.label}</button><div className="muted small">{s.group_kind === 'vendor' ? 'Vendor' : s.group_kind === 'category' ? 'Expense category' : 'Account'} · {s.lines} {s.lines === 1 ? 'line' : 'lines'}{inherited ? ` · uses the ${s.match_kind} mapping` : ''}</div></td>
                <td className="num">{money(s.amount, data.base)}</td>
                <td>
                  <select aria-label={`Factor for ${s.label}`} value={value} disabled={!canEdit || busy} onChange={(e) => map(s, e.target.value)}>
                    <option value="">Not counted yet</option>
                    <option value="exclude">Counted elsewhere, leave out</option>
                    {Array.from(new Set(spendFactors.map((f) => f.category))).map((c) => (
                      <optgroup key={c} label={c}>{spendFactors.filter((f) => f.category === c).map((f) => <option key={f.id} value={f.id}>{f.name} ({num(f.kg_per_unit, 3)} kg per {f.unit})</option>)}</optgroup>
                    ))}
                  </select>
                </td>
                <td className="num">{s.excluded ? <Pill tone="muted">Left out</Pill> : s.kg === null ? <Pill tone="warn">Not counted</Pill> : co2(s.kg)}</td>
              </tr>,
              open === key && (
                <tr key={`${key}-lines`}>
                  <td colSpan={4} style={{ background: 'var(--surface-2)' }}>
                    {!lines ? <span role="status" aria-label="Loading"><SkeletonText lines={2} /></span> : (
                      <table>
                        <thead><tr><th>Date</th><th>From</th><th>What</th><th className="num">Amount</th><th className="num">Factor</th><th className="num">CO2e</th></tr></thead>
                        <tbody>{lines.map((l, i) => (
                          <tr key={i}><td>{l.day}</td><td>{l.source === 'bill' ? `Bill ${l.ref}` : 'Expense'}</td><td className="wrap">{l.description}<div className="muted small">{l.account}</div></td>
                            <td className="num">{money(l.amount, data.base)}</td><td className="num">{l.kg_per_unit !== null ? num(l.kg_per_unit, 3) : '-'}</td><td className="num">{l.kg === null ? '-' : `${num(l.kg, 1)} kg`}</td></tr>
                        ))}</tbody>
                      </table>
                    )}
                  </td>
                </tr>
              )
            ];
          })}
        </tbody>
      </table>
    </div>
  );
}

function ActivityForm({ entry, factors, onClose, onSaved }: { entry: Data['activity'][number] | null; factors: Factor[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ factor_id: entry?.factor_id || factors[0]?.id || '', month: entry ? entry.month.slice(0, 7) : todayIso().slice(0, 7), quantity: entry ? String(entry.quantity) : '', site: entry?.site || '', note: entry?.note || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const f = factors.find((x) => x.id === form.factor_id);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_activity', { p_id: entry?.id || null, p_data: form }); toast.success('Saved', { detail: f && form.quantity ? `${co2(Number(form.quantity) * Number(f.kg_per_unit))} CO2e` : undefined }); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!entry || !confirmDelete('this entry')) return;
    run(async () => { try { await rpc('grc', 'delete_record', { p_kind: 'activity', p_id: entry.id }); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={entry ? 'Edit entry' : 'Add fuel or electricity'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>What was used<select value={form.factor_id} onChange={(e) => set('factor_id', e.target.value)}>{factors.map((x) => <option key={x.id} value={x.id}>{x.name} (per {x.unit}), scope {x.scope}</option>)}</select></label>
        <div className="form-grid">
          <label>Month<input required type="month" max={todayIso().slice(0, 7)} value={form.month} onChange={(e) => set('month', e.target.value)} /></label>
          <label>Amount{f ? ` in ${f.unit}` : ''}<input required type="number" min="0" step="any" value={form.quantity} onChange={(e) => set('quantity', e.target.value)} /></label>
          <label>Site<input maxLength={120} value={form.site} onChange={(e) => set('site', e.target.value)} placeholder="For example: Main warehouse" /></label>
        </div>
        <label>Note<input maxLength={500} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Where the figure comes from, for example the bill" /></label>
        {f && form.quantity && <p className="muted small" style={{ margin: 0 }}>{num(form.quantity, 2)} {f.unit} × {num(f.kg_per_unit, 5)} kg = <strong>{co2(Number(form.quantity) * Number(f.kg_per_unit))}</strong> CO2e</p>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {entry && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function FactorForm({ factor, onClose, onSaved }: { factor: Factor | null; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: factor?.name || '', category: factor?.category || '', scope: String(factor?.scope || 1), kind: factor?.kind || 'activity', unit: factor?.unit || '',
    kg_per_unit: factor ? String(factor.kg_per_unit) : '', code: factor?.code || '', source: factor?.source || '', source_year: factor?.source_year ? String(factor.source_year) : '',
    source_url: factor?.source_url || '', note: factor?.note || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_factor', { p_id: factor?.id || null, p_data: form }); toast.success('Factor saved', { detail: 'Emissions that use it are worked out again.' }); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!factor || !confirmDelete(factor.name)) return;
    run(async () => { try { await rpc('grc', 'delete_record', { p_kind: 'factor', p_id: factor.id }); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={factor ? 'Edit factor' : 'Add factor'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Name<input required maxLength={160} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
        <div className="form-grid">
          <label>Kind<select value={form.kind} onChange={(e) => set('kind', e.target.value)} disabled={!!factor?.used}><option value="activity">Amount used (kWh, litres)</option><option value="spend">Money spent</option></select></label>
          <label>Scope<select value={form.scope} onChange={(e) => set('scope', e.target.value)}><option value="1">1, fuel burned</option><option value="2">2, energy bought</option><option value="3">3, everything else</option></select></label>
          <label>Per unit<input required maxLength={30} value={form.unit} onChange={(e) => set('unit', e.target.value)} placeholder="kWh, litre, USD" /></label>
          <label>kg CO2e per unit<input required type="number" min="0" step="any" value={form.kg_per_unit} onChange={(e) => set('kg_per_unit', e.target.value)} /></label>
          <label>Group<input maxLength={80} value={form.category} onChange={(e) => set('category', e.target.value)} placeholder="Fuel, Services" /></label>
          <label>Industry code<input maxLength={20} value={form.code} onChange={(e) => set('code', e.target.value)} /></label>
          <label>Source<input maxLength={300} value={form.source} onChange={(e) => set('source', e.target.value)} placeholder="For example: UK DESNZ conversion factors" /></label>
          <label>Year<input type="number" min={1990} max={2100} value={form.source_year} onChange={(e) => set('source_year', e.target.value)} /></label>
        </div>
        <label>Source link<input type="url" value={form.source_url} onChange={(e) => set('source_url', e.target.value)} placeholder="https://" /></label>
        <label>Note<input maxLength={500} value={form.note} onChange={(e) => set('note', e.target.value)} /></label>
        {factor?.library_value !== null && factor?.library_value !== undefined && <p className="muted small" style={{ margin: 0 }}>Published value: {num(factor.library_value, 5)} kg per {factor.unit}.</p>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {factor && !factor.used && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function TargetForm({ target, onClose, onSaved }: { target: Target | null; onClose: () => void; onSaved: () => void }) {
  const y = new Date().getFullYear();
  const [form, setForm] = useState({ scope: target?.scope || '12', baseline_year: String(target?.baseline_year || y - 1), target_year: String(target?.target_year || 2030), reduction_pct: String(target?.reduction_pct || 42), note: target?.note || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_target', { p_id: target?.id || null, p_data: form }); toast.success('Target saved'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!target || !confirmDelete('this target')) return;
    run(async () => { try { await rpc('grc', 'delete_record', { p_kind: 'target', p_id: target.id }); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={target ? 'Edit target' : 'Set a target'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Covers<select value={form.scope} onChange={(e) => set('scope', e.target.value)}>{Object.entries(SCOPE_TARGET).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Base year<input type="number" min={2000} max={2100} value={form.baseline_year} onChange={(e) => set('baseline_year', e.target.value)} /></label>
          <label>Target year<input type="number" min={2000} max={2100} value={form.target_year} onChange={(e) => set('target_year', e.target.value)} /></label>
          <label>Cut by (%)<input type="number" min={1} max={100} step="any" value={form.reduction_pct} onChange={(e) => set('reduction_pct', e.target.value)} /></label>
        </div>
        <label>Note<input maxLength={500} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Who agreed it and when" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {target && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
