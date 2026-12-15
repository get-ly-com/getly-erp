import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/crm.module.css';

// Lead nurture: score open leads by fit and engagement, and show who is due a follow-up on a simple
// day-by-day plan. Compute only: crm-service /lead-nurture/* writes nothing and sends nothing.
export default function LeadNurture() {
  return <AppShell><LeadNurtureApp /></AppShell>;
}

type Reason = { id: string; points: number; label: string };
type Scored = { lead: any; score: number; fit: number; engagement: number; reasons: Reason[]; due: any };

const OPEN = ['new', 'working'];
const MAX_LEADS = 100;
const list = (text: string) => text.split(',').map((item) => item.trim()).filter(Boolean);
const band = (score: number) => (score >= 60 ? 'Hot' : score >= 30 ? 'Warm' : 'Cold');

// What a lead record already tells us about engagement. Missing fields simply score nothing.
const signalsOf = (lead: any) => ({
  last_activity_at: lead.last_activity_at || lead.updated_at || null,
  email_opens: lead.email_opens ?? 0,
  email_clicks: lead.email_clicks ?? 0,
  replies: lead.replies ?? 0,
  site_visits_30d: lead.site_visits_30d ?? 0,
  form_submissions: lead.source === 'web form' || lead.source === 'website' ? 1 : 0
});

// Each lead is treated as starting the plan the day it came in, and stops once it is no longer open
const enrollmentOf = (lead: any) => ({
  enrolled_at: lead.created_at,
  status: OPEN.includes(lead.status) ? 'active' : 'stopped',
  sent_step_indexes: [],
  converted_at: lead.status === 'converted' ? lead.updated_at || lead.created_at : null
});

function LeadNurtureApp() {
  const [leads, setLeads] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [industries, setIndustries] = useState('');
  const [countries, setCountries] = useState('');
  const [plan, setPlan] = useState('0, 3, 7, 14');
  const [rows, setRows] = useState<Scored[] | null>(null);
  const [view, setView] = useState<'due' | 'all'>('due');
  const [opened, setOpened] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const all: any[] = await api.get('/api/crm/leads');
      setLeads(all.filter((lead) => OPEN.includes(lead.status)).slice(0, MAX_LEADS));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const check = (e?: FormEvent) => {
    e?.preventDefault();
    if (!leads?.length) return;
    const delays = list(plan).map(Number);
    if (delays.some((d) => !Number.isFinite(d) || d < 0)) {
      toast.error('Check the follow-up plan', { detail: 'Use whole days, for example 0, 3, 7, 14.' });
      return;
    }
    const steps = delays.map((delay_days) => ({ delay_days }));
    const options = { target_industries: list(industries), target_countries: list(countries) };
    run(async () => {
      try {
        const results = await Promise.all(leads.map(async (lead) => {
          const [scored, due] = await Promise.all([
            api.post('/api/crm/lead-nurture/score', { lead_id: lead.id, lead, signals: signalsOf(lead), options }),
            lead.created_at ? api.post('/api/crm/lead-nurture/due', { steps, enrollment: enrollmentOf(lead) }) : Promise.resolve(null)
          ]);
          return { lead, score: scored.score, fit: scored.fit.points, engagement: scored.engagement.points, reasons: scored.reasons, due };
        }));
        setRows(results.sort((a, b) => b.score - a.score));
      } catch (err: any) {
        toast.error('Could not score leads', { detail: err.message });
      }
    });
  };
  useEffect(() => { if (leads?.length && !rows) check(); }, [leads]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Lead nurture</h1>
        <p className="muted">See which open leads look best and who is due a follow-up today. Nothing is sent from here.</p>
      </div>
      <div className="row-actions"><Link className="button" href="/dashboard/crm/sequences">Sequences</Link></div>
    </div>
  );

  if (!leads) return <div className="stack"><CrmNav />{head}{error ? <ErrorNotice title="Leads didn’t load" message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={6} columns={4} /></>}</div>;

  if (leads.length === 0) return (
    <div className="stack"><CrmNav />{head}
      <div className="card"><EmptyState icon="inbox" title="No open leads" line="Add or import leads, then come back to score them." action={{ label: 'Go to Leads', href: '/dashboard/crm/leads' }} /></div>
    </div>
  );

  const dueNow = (rows || []).filter((r) => r.due?.due?.length);
  const shown = view === 'due' ? dueNow : rows || [];
  const hot = (rows || []).filter((r) => band(r.score) === 'Hot').length;

  return (
    <div className="stack">
      <CrmNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={load} />}

      <form className="card stack" onSubmit={check}>
        <div className="grid two">
          <label>Industries you target<input value={industries} placeholder="e.g. Retail, Cleaning" onChange={(e) => setIndustries(e.target.value)} /></label>
          <label>Countries you target<input value={countries} placeholder="e.g. United Kingdom" onChange={(e) => setCountries(e.target.value)} /></label>
          <label>Follow-up plan (days between touches)<input value={plan} onChange={(e) => setPlan(e.target.value)} /></label>
        </div>
        <p className="muted small">Each lead starts the plan on the day it came in. A step counts from the one before it.</p>
        <div className="row-actions"><button className="primary" disabled={busy}>{busy ? 'Scoring…' : 'Score leads'}</button></div>
      </form>

      {!rows ? <SkeletonTable rows={6} columns={4} /> : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Open leads scored</div><div className="stat-value">{rows.length}</div>{leads.length === MAX_LEADS && <div className="muted">Newest {MAX_LEADS} shown</div>}</div>
            <div className="card"><div className="stat-label">Hot leads</div><div className="stat-value">{hot}</div><div className="muted">Score 60 or more</div></div>
            <div className="card"><div className="stat-label">Due a follow-up</div><div className="stat-value">{dueNow.length}</div><div className="muted">On your plan today</div></div>
          </div>

          <div className="row-actions" style={{ justifyContent: 'flex-start' }} role="group" aria-label="Show">
            <button className={`small ${view === 'due' ? 'primary' : ''}`} aria-pressed={view === 'due'} onClick={() => setView('due')}>Due now ({dueNow.length})</button>
            <button className={`small ${view === 'all' ? 'primary' : ''}`} aria-pressed={view === 'all'} onClick={() => setView('all')}>All scored ({rows.length})</button>
          </div>

          {shown.length === 0 ? (
            <div className="card"><EmptyState icon="check" title="No one is due a follow-up" line="Every open lead is on track. Switch to All scored to see the full list." /></div>
          ) : (
            <div className="card">
              <table>
                <thead><tr><th>Lead</th><th>Score</th><th>Follow-up</th><th /></tr></thead>
                <tbody>
                  {shown.map((r) => (
                    <FragmentRow key={r.lead.id} r={r} open={opened === r.lead.id} onToggle={() => setOpened(opened === r.lead.id ? null : r.lead.id)} />
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
    </div>
  );
}

function followUp(due: any) {
  if (!due) return 'No start date';
  if (due.stopped_reason) return 'Stopped';
  if (due.due?.length) return `Step ${due.due[due.due.length - 1].step_index + 1} due${due.due.length > 1 ? ` (${due.due.length} steps behind)` : ''}`;
  if (due.next) return `Step ${due.next.step_index + 1} on ${formatDate(due.next.due_at)}`;
  return due.completed ? 'Plan finished' : 'Nothing planned';
}

function FragmentRow({ r, open, onToggle }: { r: Scored; open: boolean; onToggle: () => void }) {
  return (
    <>
      <tr>
        <td className="wrap">
          <Link href={`/dashboard/crm/lead/${r.lead.id}`} className={styles.rowOpen}>{r.lead.name}</Link>
          <div className="muted small">{[r.lead.job_title, r.lead.company_name].filter(Boolean).join(', ') || r.lead.email || 'No details'}</div>
        </td>
        <td><b>{r.score}</b> <span className="muted small">{band(r.score)}</span><div className="muted small">Fit {r.fit}, engagement {r.engagement}</div></td>
        <td>{followUp(r.due)}</td>
        <td><button className="small ghost" aria-expanded={open} onClick={onToggle}>{open ? 'Hide why' : 'Why?'}</button></td>
      </tr>
      {open && (
        <tr>
          <td colSpan={4}>
            {r.reasons.length === 0 ? <span className="muted">Nothing moved this score yet. Add an email, job title or company to the lead.</span> : (
              <ul style={{ margin: 0, paddingLeft: 18 }}>
                {r.reasons.map((reason) => <li key={reason.id + reason.label}>{reason.label} <span className="muted">({reason.points > 0 ? '+' : ''}{reason.points})</span></li>)}
              </ul>
            )}
          </td>
        </tr>
      )}
    </>
  );
}
