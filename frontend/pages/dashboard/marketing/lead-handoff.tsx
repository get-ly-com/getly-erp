import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { dayText, pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

// Engagement scoring and sales hand-off (6960). Email opens and clicks, site visits and form fills add points to
// a lead's score (on top of the CRM scoring rules). Every hour, a new lead that engaged and reached the hand-off
// score is moved to Working and its owner gets a call task for today.

export default function LeadHandoffPage() {
  return <AppShell><LeadHandoffApp /></AppShell>;
}

type Settings = {
  enabled: boolean; open_points: number; click_points: number; visit_points: number; form_points: number;
  max_points: number; window_days: number; handoff_on: boolean; handoff_score: number;
};
type Lead = { id: string; name: string; company_name: string | null; status: string; score: number; engagement_points: number;
  engagement_reasons: { label: string; points: number }[]; handed_off_at: string | null };
type Overview = {
  settings: Settings;
  stats: { engaged: number; ready: number; handed_30d: number; converted_after: number; handed_all: number };
  top: Lead[]; can_manage: boolean;
};

const POINT_FIELDS: { key: keyof Settings; label: string; max: number }[] = [
  { key: 'open_points', label: 'Per email opened', max: 20 },
  { key: 'click_points', label: 'Per email link clicked', max: 30 },
  { key: 'visit_points', label: 'Per site or landing page visit', max: 20 },
  { key: 'form_points', label: 'For filling in a form', max: 50 }
];

function LeadHandoffApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [form, setForm] = useState<Settings | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { const next = await rpc<Overview>('marketing', 'engagement_overview'); setData(next); setForm(next.settings); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!form) return;
    run(async () => {
      try {
        const res = await rpc<{ scored: number; handed_off: number }>('marketing', 'engagement_save', { p_data: form });
        toast.success(form.enabled ? 'Engagement scoring is on' : 'Engagement scoring is off',
          form.enabled ? { detail: `${res.scored} lead${res.scored === 1 ? '' : 's'} rescored, ${res.handed_off} handed to sales` } : undefined);
        await load();
      } catch (err: any) { toast.error('Couldn’t save', { detail: err.message }); }
    });
  };

  const head = (
    <PageHead title="Lead scoring and hand-off" line="Leads that open, click, visit and fill in forms score higher. When a new lead gets hot, sales gets it with a call task." />
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Lead scoring didn’t load" message={error} onRetry={load} /></div>;
  if (!data || !form) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={4} /></div>;

  const set = <K extends keyof Settings>(key: K, value: Settings[K]) => setForm({ ...form, [key]: value });
  const locked = !data.can_manage;
  const s = data.stats;

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <div className="stats">
        <Stat label="Engaged leads" value={s.engaged.toLocaleString()} note={data.settings.enabled ? `Activity in the last ${data.settings.window_days} days` : 'Turn scoring on to count'} />
        <Stat label="Ready for sales" value={s.ready.toLocaleString()} tone={s.ready ? 'warn' : undefined} note={`New leads at ${data.settings.handoff_score}+ that engaged`} />
        <Stat label="Handed to sales" value={s.handed_30d.toLocaleString()} note="Last 30 days" />
        <Stat label="Handed off that converted" value={pctText(s.converted_after, s.handed_all)} note={`${s.converted_after} of ${s.handed_all}`}
          tone={s.handed_all >= 5 ? (s.converted_after / s.handed_all >= 0.2 ? 'good' : 'bad') : undefined} />
      </div>

      <section className="card" aria-labelledby="lh-rules">
        <h2 id="lh-rules" className={m.title}>Points and hand-off</h2>
        {locked && <p className="muted small">Only owners and admins can change these.</p>}
        <form onSubmit={save} className={m.fields}>
          <fieldset disabled={locked || busy} style={{ border: 0, padding: 0, margin: 0 }}>
            <label className={`check ${m.check}`}><input type="checkbox" checked={form.enabled} onChange={(e) => set('enabled', e.target.checked)} /> Add marketing engagement to lead scores</label>
            <div className="form-grid">
              {POINT_FIELDS.map((f) => (
                <label key={f.key}>{f.label}
                  <input type="number" min={0} max={f.max} required value={form[f.key] as number} onChange={(e) => set(f.key, Number(e.target.value) as never)} /></label>
              ))}
              <label>Most points from engagement
                <input type="number" min={5} max={100} required value={form.max_points} onChange={(e) => set('max_points', Number(e.target.value))} /></label>
              <label>Count activity from the last (days)
                <input type="number" min={7} max={365} required value={form.window_days} onChange={(e) => set('window_days', Number(e.target.value))} /></label>
            </div>
            <p className="muted small">Opens, clicks and visits count up to 5 times each. Engagement adds to the points from your <Link href="/dashboard/crm/settings">CRM scoring rules</Link>; the total score stays 0 to 100.</p>
            <label className={`check ${m.check}`}><input type="checkbox" checked={form.handoff_on} onChange={(e) => set('handoff_on', e.target.checked)} /> Hand hot leads to sales automatically</label>
            {form.handoff_on && (
              <div className="form-grid">
                <label>Hand off at score
                  <input type="number" min={10} max={100} required value={form.handoff_score} onChange={(e) => set('handoff_score', Number(e.target.value))} /></label>
              </div>
            )}
            <p className="muted small">Checked every hour. A new lead that engaged and reaches the score moves to Working, and its owner gets a “call today” task. Turning scoring off takes the engagement points back out.</p>
            <div className="form-actions"><button disabled={locked || busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save and rescore'}</button></div>
          </fieldset>
        </form>
      </section>

      <section className="card">
        <h3 className={m.title}>Most engaged open leads</h3>
        {data.top.length === 0 ? (
          <EmptyState compact icon="lead" title="No engaged leads yet" line="Once scoring is on, leads who open, click, visit or fill in forms show here." />
        ) : (
          <div className="table-wrap"><table>
            <caption className="sr-only">Open leads ranked by marketing engagement</caption>
            <thead><tr><th scope="col">Lead</th><th scope="col" className="num">Score</th><th scope="col" className={m.hideSm}>Why</th><th scope="col">Sales</th></tr></thead>
            <tbody>{data.top.map((l) => (
              <tr key={l.id}>
                <td className="wrap"><Link href={`/dashboard/crm/lead/${l.id}`}><strong>{l.name}</strong></Link>{l.company_name && <div className="muted small">{l.company_name}</div>}</td>
                <td className="num">{l.score}<div className="muted small">+{l.engagement_points} engagement</div></td>
                <td className={`wrap ${m.hideSm}`}><span className="small">{l.engagement_reasons.map((r) => `${r.label} (+${r.points})`).join(' · ')}</span></td>
                <td>{l.handed_off_at ? <span className="badge paid">Handed off {dayText(l.handed_off_at)}</span>
                  : l.status === 'new' && l.score >= data.settings.handoff_score ? <span className="badge pending">Next check</span>
                  : <span className="muted small">{l.status === 'working' ? 'Already with sales' : 'Not yet'}</span>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>
    </div>
  );
}
