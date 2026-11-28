import Link from 'next/link';
import { useEffect, useState, type FormEvent } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney, count } from '@/lib/format';
import { industryKpiGoals, industryKpis, setIndustryCache, setIndustryKpiGoal, useIndustry, type IndustryKpi, type KpiGoals, type MyIndustry } from '@/lib/industry';
import styles from '@/styles/industry.module.css';

// The company's industry on Today: its numbers that matter, worked out from its own data, and the go-live
// checklist until it is done or hidden. Steps tick themselves once the work is really done; the rest are ticked by hand.
// No industry yet: one line pointing to setup, so every company ends up with an ERP shaped to it.

export default function IndustryStart({ tenant }: { tenant: string }) {
  const industry = useIndustry(tenant);
  if (!industry) return null;

  if (!industry.code) {
    return (
      <section className={styles.box}>
        <div>
          <strong>Make GET-LY speak your industry</strong>
          <p className={styles.muted}>Pick your industry. We switch on the right apps, rename things to your words (Patients, Students, Tenants, Guests…), show the numbers that matter to you and give you a go-live checklist.</p>
        </div>
        <Link href="/dashboard/setup" className="button">Choose your industry</Link>
      </section>
    );
  }

  return (
    <>
      <Checklist tenant={tenant} industry={industry} />
      <IndustryNumbers tenant={tenant} industry={industry} />
      <Practices industry={industry} />
    </>
  );
}

function Checklist({ tenant, industry }: { tenant: string; industry: MyIndustry }) {
  const steps = industry.checklist || [];
  const done = steps.filter((s) => s.done).length;
  if (industry.hidden || (steps.length > 0 && done === steps.length)) return null;

  const update = async (step: number, value: boolean) => {
    const next = await rpc<MyIndustry>('core', 'industry_step', { p_step: step, p_done: value });
    setIndustryCache(tenant, next);
  };

  return (
    <section className={styles.box} aria-labelledby="industry-start">
      <div className={styles.head}>
        <div>
          <h2 id="industry-start" className={styles.title}>Go live as a {industry.name?.toLowerCase()}</h2>
          <p className={styles.muted}>{done} of {steps.length} done</p>
        </div>
        <button type="button" className="ghost" onClick={() => update(-1, true)}>Hide</button>
      </div>
      <div className={styles.bar} aria-hidden="true"><span style={{ width: `${steps.length ? (done / steps.length) * 100 : 0}%` }} /></div>
      <ul className={styles.steps}>
        {steps.map((s) => (
          <li key={s.step} className={styles.step}>
            <input type="checkbox" checked={s.done} disabled={s.auto} aria-label={`${s.title}: ${s.done ? 'done' : 'not done'}`}
              title={s.auto ? 'Done: we can see it in your data' : undefined} onChange={(e) => update(s.step, e.target.checked)} />
            {s.href
              ? <Link href={s.href} className={s.done ? styles.done : undefined}>{s.title}</Link>
              : <span className={s.done ? styles.done : undefined}>{s.title}</span>}
            {s.auto && <span className={styles.auto}>Done</span>}
          </li>
        ))}
      </ul>
      {(industry.coming || []).length > 0 && (
        <p className={styles.muted}><strong>Not in GET-LY yet for your industry:</strong> {industry.coming!.join(' · ')}. We&rsquo;re building these.</p>
      )}
    </section>
  );
}

const show = (k: IndustryKpi) => fmt(k.unit, Number(k.value));
const fmt = (unit: IndustryKpi['unit'], v: number) => {
  switch (unit) {
    case 'money': return compactMoney(v);
    case 'percent': return `${v.toLocaleString(undefined, { maximumFractionDigits: 1 })}%`;
    case 'days': return `${v.toLocaleString(undefined, { maximumFractionDigits: 1 })} ${v === 1 ? 'day' : 'days'}`;
    case 'hours': return `${v.toLocaleString(undefined, { maximumFractionDigits: 1 })} h`;
    case 'minutes': return `${v.toLocaleString(undefined, { maximumFractionDigits: 0 })} min`;
    case 'count': return count(v);
    default: return v.toLocaleString(undefined, { maximumFractionDigits: 2 });
  }
};

function IndustryNumbers({ tenant, industry }: { tenant: string; industry: MyIndustry }) {
  const [kpis, setKpis] = useState<IndustryKpi[] | null>(null);
  // Targets are optional: if they can't load (e.g. migration 1604 not applied), the panel shows numbers only.
  const [goals, setGoals] = useState<KpiGoals | null>(null);
  const loadGoals = () => industryKpiGoals().then(setGoals, () => setGoals(null));
  useEffect(() => {
    let live = true;
    industryKpis().then((k) => { if (live) setKpis(k); }, () => { if (live) setKpis([]); });
    industryKpiGoals().then((g) => { if (live) setGoals(g); }, () => { if (live) setGoals(null); });
    return () => { live = false; };
  }, [tenant, industry.code]);

  if (!kpis || !kpis.length) return null;
  return (
    <section className={styles.box} aria-labelledby="industry-numbers">
      <h2 id="industry-numbers" className={styles.title}>Numbers that matter for a {industry.name?.toLowerCase()}</h2>
      <ul className={styles.kpis}>
        {kpis.map((k) => (
          <li key={k.label} className={styles.kpi} title={k.description || k.note || undefined}>
            <span className={styles.kpiLabel}>{k.label}</span>
            {k.tracked && k.value !== null
              ? <strong className={styles.kpiValue}>{show(k)}</strong>
              : <strong className={`${styles.kpiValue} ${styles.kpiNone}`}>{k.tracked ? 'No data yet' : '—'}</strong>}
            <span className={styles.muted}>{k.tracked ? k.period : (k.note || 'Not tracked yet')}</span>
            {goals && k.tracked && k.measure && <KpiGoal kpi={k} goals={goals} onSaved={loadGoals} />}
          </li>
        ))}
      </ul>
    </section>
  );
}

// The company's own target for one number, how it stands against it, and the value about a month ago. Rules only.
function KpiGoal({ kpi, goals, onSaved }: { kpi: IndustryKpi; goals: KpiGoals; onSaved: () => void }) {
  const measure = kpi.measure as string;
  const target = goals.goals[measure];
  const ago = goals.month_ago[measure];
  const value = kpi.value === null ? null : Number(kpi.value);
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const hasTarget = target !== undefined && target !== null;
  let standing: { text: string; good: boolean } | null = null;
  if (hasTarget && value !== null && kpi.higher_is_better !== null) {
    const met = kpi.higher_is_better ? value >= Number(target) : value <= Number(target);
    standing = met ? { text: 'On target', good: true } : { text: kpi.higher_is_better ? 'Below target' : 'Above target', good: false };
  }
  let moved = '';
  if (ago !== undefined && ago !== null && value !== null) {
    const a = Number(ago);
    moved = value === a ? 'Same as a month ago' : `${value > a ? 'Up' : 'Down'} from ${fmt(kpi.unit, a)} a month ago`;
  }

  const save = async (next: number | null) => {
    setBusy(true); setError('');
    try { await setIndustryKpiGoal(measure, next); setEditing(false); onSaved(); }
    catch (e: any) { setError(e?.message || 'Could not save the target'); }
    finally { setBusy(false); }
  };
  const submit = (e: FormEvent) => {
    e.preventDefault();
    const n = Number(draft.replace(/,/g, '').trim());
    if (!draft.trim() || !Number.isFinite(n)) { setError('Enter a number'); return; }
    save(n);
  };

  return (
    <>
      {moved && <span className={styles.muted}>{moved}</span>}
      {hasTarget && !editing && (
        <span className={styles.muted}>
          Target {fmt(kpi.unit, Number(target))}
          {standing && <> · <span style={{ color: standing.good ? 'var(--good)' : 'var(--warn)' }}>{standing.text}</span></>}
        </span>
      )}
      {goals.can_edit && !editing && (
        <button type="button" className="link small always" style={{ justifySelf: 'start' }}
          onClick={() => { setDraft(hasTarget ? String(target) : ''); setError(''); setEditing(true); }}>
          {hasTarget ? 'Change target' : 'Set a target'}
        </button>
      )}
      {editing && (
        <form onSubmit={submit} style={{ display: 'flex', flexWrap: 'wrap', gap: 6, alignItems: 'center' }}>
          <input type="text" inputMode="decimal" value={draft} onChange={(e) => setDraft(e.target.value)} disabled={busy}
            aria-label={`Target for ${kpi.label}`} style={{ width: 100 }} autoFocus />
          <button type="submit" className="button small" disabled={busy}>Save</button>
          {hasTarget && <button type="button" className="link small always" disabled={busy} onClick={() => save(null)}>Remove</button>}
          <button type="button" className="link small always" disabled={busy} onClick={() => setEditing(false)}>Cancel</button>
        </form>
      )}
      {error && <span className={styles.muted} role="alert" style={{ color: 'var(--danger)' }}>{error}</span>}
    </>
  );
}

// The template's best practices: how the best operators in this exact business run it.
function Practices({ industry }: { industry: MyIndustry }) {
  const tips = industry.practices || [];
  if (!tips.length) return null;
  return (
    <section className={styles.box} aria-labelledby="industry-practices">
      <h2 id="industry-practices" className={styles.title}>How the best {industry.name?.toLowerCase()} businesses run</h2>
      <ol className={styles.steps} style={{ paddingLeft: 18 }}>
        {tips.map((t) => <li key={t} className={styles.step} style={{ display: 'list-item' }}>{t}</li>)}
      </ol>
    </section>
  );
}
