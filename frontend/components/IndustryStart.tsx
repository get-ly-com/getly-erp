import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney, count } from '@/lib/format';
import { industryKpis, setIndustryCache, useIndustry, type IndustryKpi, type MyIndustry } from '@/lib/industry';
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

const show = (k: IndustryKpi) => {
  const v = Number(k.value);
  switch (k.unit) {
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
  useEffect(() => {
    let live = true;
    industryKpis().then((k) => { if (live) setKpis(k); }, () => { if (live) setKpis([]); });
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
          </li>
        ))}
      </ul>
    </section>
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
