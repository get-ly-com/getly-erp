import Link from 'next/link';
import { rpc } from '@/lib/db';
import { setIndustryCache, useIndustry, type MyIndustry } from '@/lib/industry';
import styles from '@/styles/industry.module.css';

// The go-live checklist for the company's industry, on Today until it is done or dismissed.
// No industry yet: one line pointing to setup, so every company ends up with an ERP shaped to it.

export default function IndustryStart({ tenant }: { tenant: string }) {
  const industry = useIndustry(tenant);
  if (!industry) return null;

  if (!industry.code) {
    return (
      <section className={styles.box}>
        <div>
          <strong>Make GET-LY speak your industry</strong>
          <p className={styles.muted}>Pick from 48 industries. We switch on the right apps, rename things to your words (Patients, Students, Tenants, Guests…) and give you a go-live checklist.</p>
        </div>
        <Link href="/saas/setup" className="button">Choose your industry</Link>
      </section>
    );
  }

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
          <li key={s.step}>
            <label>
              <input type="checkbox" checked={s.done} onChange={(e) => update(s.step, e.target.checked)} />
              <span className={s.done ? styles.done : ''}>{s.title}</span>
            </label>
          </li>
        ))}
      </ul>
      {(industry.kpis || []).length > 0 && (
        <p className={styles.muted}><strong>Numbers that matter for you:</strong> {industry.kpis!.join(' · ')}</p>
      )}
      {(industry.coming || []).length > 0 && (
        <p className={styles.muted}><strong>Not in GET-LY yet for your industry:</strong> {industry.coming!.join(' · ')}. We&rsquo;re building these.</p>
      )}
    </section>
  );
}
