import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Bars, Card, ListFilter, Meter, Person, PersonSelect, Pill, Tabs, confirmDelete, hasText, openRow } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat, { Sparkline } from '@/components/ui/Stat';
import { CRM_SAVED, api, formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Customer health: one score per company from orders, tickets, ratings, payments, NPS, contact and subscriptions,
// plus the NPS surveys that feed it. Rules and numbers live in the database (crm.health_*, crm.nps_*).

export default function HealthPage() {
  return <AppShell><Health /></AppShell>;
}

type Tone = 'good' | 'warn' | 'bad' | 'info' | 'muted';
type Signal = { key: string; label: string; score: number | null; weight: number; share: number | null; points: number | null; lost: number | null; detail: string; facts: any };
type Customer = {
  id: string; name: string; industry: string | null; owner_id: string | null; owner: string | null; linked: boolean;
  score: number | null; band: string; previous: number | null; previous_on: string | null; change: number | null;
  reasons: Signal[]; nps: number | null;
};
type Overview = {
  can_write: boolean; can_manage: boolean; company_name: string; first_snapshot: string | null;
  settings: { weights: Record<string, number>; defaults: Record<string, number>; healthy_from: number; critical_below: number; updated_at: string | null };
  customers: Customer[]; nps_trend: { id: string; name: string; opened_at: string; answers: number; nps: number | null }[]; people: Person[];
};

const BANDS: Record<string, { label: string; tone: Tone }> = {
  critical: { label: 'Critical', tone: 'bad' },
  at_risk: { label: 'At risk', tone: 'warn' },
  healthy: { label: 'Healthy', tone: 'good' },
  unknown: { label: 'Not enough data', tone: 'muted' }
};
const SIGNALS: { key: string; label: string; help: string }[] = [
  { key: 'usage', label: 'Orders and usage', help: 'Orders and invoices in the last 90 days against the 90 before, and subscription usage this month against last' },
  { key: 'payments', label: 'Paying on time', help: 'Days late on open invoices and on invoices paid in the last 6 months' },
  { key: 'tickets', label: 'Open tickets', help: 'Open support tickets, overdue ones count double' },
  { key: 'nps', label: 'NPS', help: 'Each contact’s latest 0 to 10 answer in the last 12 months' },
  { key: 'ratings', label: 'Support ratings', help: 'Ticket and chat ratings from the last 6 months' },
  { key: 'contact', label: 'Last contact', help: 'Days since the last call, email or meeting' },
  { key: 'subscription', label: 'Subscription', help: 'Cancelling, cancelled, downgraded or past due subscriptions' }
];
const CATEGORY: Record<string, { label: string; tone: Tone }> = {
  promoter: { label: 'Promoter', tone: 'good' }, passive: { label: 'Passive', tone: 'muted' }, detractor: { label: 'Detractor', tone: 'bad' }
};
const scoreTone = (score: number | null, s?: Overview['settings']): 'good' | 'warn' | 'bad' =>
  score === null ? 'warn' : score >= (s?.healthy_from ?? 70) ? 'good' : score < (s?.critical_below ?? 40) ? 'bad' : 'warn';
const npsText = (v: number | null | undefined) => (v === null || v === undefined ? '-' : `${v > 0 ? '+' : ''}${v}`);
const changeText = (v: number | null) => (v === null ? '-' : v === 0 ? 'No change' : `${v > 0 ? '+' : ''}${v}`);
const surveyLink = (token: string) => `${typeof window === 'undefined' ? '' : window.location.origin}/nps/${token}`;

type Tab = 'customers' | 'nps' | 'scoring';
type BandFilter = 'all' | 'critical' | 'at_risk' | 'healthy';

function Health() {
  const [tab, setTab] = useState<Tab>('customers');
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('crm', 'health_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <div>
          <h1>Customer health</h1>
          <p className="muted">Who is happy, who is drifting, and why. Scores update every day from orders, support, payments and NPS.</p>
        </div>
      </div>
      <Tabs<Tab> value={tab} onChange={setTab} options={[
        { id: 'customers', label: 'Customers' }, { id: 'nps', label: 'NPS surveys' }, { id: 'scoring', label: 'Scoring' }
      ]} />
      <ErrorNotice title="Customer health didn’t load" message={error} onRetry={load} />
      {!data && !error && <div className="stack" role="status" aria-label="Loading customer health"><SkeletonStats count={4} /><SkeletonTable rows={6} columns={6} /></div>}
      {data && tab === 'customers' && <Customers data={data} />}
      {data && tab === 'nps' && <Nps onChanged={load} />}
      {data && tab === 'scoring' && <Scoring data={data} onSaved={load} />}
    </div>
  );
}

// ============================================================ customers
function Customers({ data }: { data: Overview }) {
  const [q, setQ] = useState('');
  const [band, setBand] = useState<BandFilter>('all');
  const [open, setOpen] = useState<Customer | null>(null);
  const list = data.customers;
  const count = (b: string) => list.filter((c) => c.band === b).length;
  const shown = list.filter((c) => (band === 'all' || c.band === band) && hasText(q, c.name, c.owner, c.industry));
  const latestNps = [...data.nps_trend].reverse().find((r) => r.answers > 0);
  const npsSpark = data.nps_trend.filter((r) => r.nps !== null).map((r) => Number(r.nps));
  const worse = list.filter((c) => (c.change ?? 0) <= -10).length;

  if (list.length === 0) {
    return <EmptyState icon="inbox" title="No companies yet" line="Add the companies you sell to in CRM and their health shows here." action={{ label: 'Go to companies', href: '/dashboard/crm/companies' }} />;
  }

  return (
    <>
      <div className="stats">
        <Stat label="Critical" value={count('critical')} tone={count('critical') ? 'bad' : undefined} note={`Below ${data.settings.critical_below}`} />
        <Stat label="At risk" value={count('at_risk')} tone={count('at_risk') ? 'warn' : undefined} note={`${data.settings.critical_below} to ${data.settings.healthy_from - 1}`} />
        <Stat label="Healthy" value={count('healthy')} tone="good" note={`${data.settings.healthy_from} and up`} />
        <Stat label="Latest NPS" value={npsText(latestNps?.nps)} note={latestNps ? `${latestNps.name}, ${latestNps.answers} answers` : 'No survey answers yet'}
          spark={npsSpark.length > 1 ? npsSpark : undefined} sparkLabel="NPS by survey round" />
      </div>
      {worse > 0 && <p className="notice">{worse} {worse === 1 ? 'customer has' : 'customers have'} dropped 10 points or more in the last 30 days.</p>}
      {!list.some((c) => c.previous !== null) && (
        <p className="muted small">The change against 30 days ago shows once there is a daily snapshot from 30 days back{data.first_snapshot ? ` (snapshots started ${formatDate(data.first_snapshot)})` : ''}.</p>
      )}

      <ListFilter<BandFilter> q={q} onQ={setQ} placeholder="Search customers or owners" value={band} onChange={setBand} shown={shown.length} noun="customers"
        options={[
          { value: 'all', label: `All ${list.length}` }, { value: 'critical', label: `Critical ${count('critical')}` },
          { value: 'at_risk', label: `At risk ${count('at_risk')}` }, { value: 'healthy', label: `Healthy ${count('healthy')}` }
        ]} />

      <div className="card table-wrap">
        <table>
          <thead><tr><th>Customer</th><th className="num">Score</th><th>Band</th><th className="num">30 days</th><th>Why</th><th>Owner</th><th className="num">NPS</th></tr></thead>
          <tbody>
            {shown.length === 0 && <tr><td colSpan={7}><EmptyState compact icon="search" title="No customers match" line="Try a different search or band." /></td></tr>}
            {shown.map((c) => (
              <tr key={c.id} {...openRow(() => setOpen(c))}>
                <td className="wrap"><strong>{c.name}</strong>{!c.linked && <div className="muted small">Not linked to a customer record</div>}</td>
                <td className="num" style={{ minWidth: 110 }}>
                  <strong>{c.score ?? '-'}</strong>
                  {c.score !== null && <Meter pct={c.score} tone={scoreTone(c.score, data.settings)} label={`${c.name} score ${c.score} of 100`} />}
                </td>
                <td><Pill tone={BANDS[c.band]?.tone || 'muted'}>{BANDS[c.band]?.label || c.band}</Pill></td>
                <td className="num"><span className={c.change !== null && c.change < 0 ? 'error' : undefined}>{changeText(c.change)}</span></td>
                <td className="wrap small">{c.reasons.length ? c.reasons.map((r) => r.detail).join('. ') : <span className="muted">Nothing pulling it down</span>}</td>
                <td>{c.owner || <span className="muted">No owner</span>}</td>
                <td className="num">{npsText(c.nps)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      <CustomerDrawer customer={open} settings={data.settings} people={data.people} canWrite={data.can_write} onClose={() => setOpen(null)} />
    </>
  );
}

function CustomerDrawer({ customer, settings, people, canWrite, onClose }: {
  customer: Customer | null; settings: Overview['settings']; people: Person[]; canWrite: boolean; onClose: () => void;
}) {
  const [detail, setDetail] = useState<any>(null);
  const [error, setError] = useState('');
  const [task, setTask] = useState(false);

  const load = useCallback(async () => {
    if (!customer) return;
    try {
      setDetail(await rpc('crm', 'health_detail', { p_company: customer.id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [customer]);
  useEffect(() => { setDetail(null); load(); }, [load]);

  const signals: Signal[] = detail?.signals || [];
  const history: { on: string; score: number }[] = detail?.history || [];
  const band = BANDS[detail?.band || customer?.band || 'unknown'];

  return (
    <Drawer open={!!customer} title={customer?.name || ''} subtitle={customer ? <Pill tone={band.tone}>{band.label}</Pill> : undefined} onClose={onClose} width={600}
      footer={canWrite && customer ? (
        <div className="row-actions">
          <Link className="button" href={`/dashboard/crm/company/${customer.id}`}>Open company</Link>
          <button className="primary" onClick={() => setTask(true)}>Create task</button>
        </div>
      ) : undefined}>
      <ErrorNotice message={error} onRetry={load} />
      {!detail && !error && <SkeletonTable rows={7} columns={3} />}
      {detail && (
        <div className="stack">
          <div className="stats">
            <Stat label="Score" value={detail.score ?? '-'} tone={scoreTone(detail.score, settings)} note="Out of 100"
              spark={history.length > 1 ? history.map((h) => Number(h.score)) : undefined} sparkLabel="Score over the last 120 days" />
            <Stat label="Against 30 days ago" value={changeText(customer?.change ?? null)}
              note={customer?.previous_on ? `${customer.previous} on ${formatDate(customer.previous_on)}` : 'No snapshot from then yet'} />
          </div>

          <Card title="Why this score">
            <p className="muted small">Each signal scores 0 to 100. Its share of the total comes from its weight; signals with no data are left out and the rest share their weight.</p>
            <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
              {signals.map((s) => (
                <li key={s.key}>
                  <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                    <strong>{s.label}</strong>
                    <span className="small">{s.score === null ? <span className="muted">Not counted</span> : <>{s.points} of {s.share} points</>}</span>
                  </div>
                  {s.score !== null && <Meter pct={s.score} tone={scoreTone(s.score, settings)} label={`${s.label} ${s.score} of 100`} />}
                  <div className="muted small">{s.detail}</div>
                  {s.key === 'payments' && s.facts?.ageing && Number(s.facts.invoices) > 0 && (
                    <div className="muted small">
                      Owed: current {num(s.facts.ageing.current)}, 1 to 30 days {num(s.facts.ageing.d1_30)}, 31 to 60 {num(s.facts.ageing.d31_60)},
                      61 to 90 {num(s.facts.ageing.d61_90)}, over 90 {num(s.facts.ageing.over_90)}
                    </div>
                  )}
                </li>
              ))}
            </ul>
          </Card>

          <Card title="NPS trend">
            {detail.nps_rounds.length === 0
              ? <p className="muted">No NPS answers from this customer yet.</p>
              : (
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Round</th><th className="num">Answers</th><th className="num">Average</th><th className="num">NPS</th></tr></thead>
                    <tbody>
                      {detail.nps_rounds.map((r: any) => (
                        <tr key={r.round + r.opened_at}><td>{r.round}<div className="muted small">{formatDate(r.opened_at)}</div></td>
                          <td className="num">{r.answers}</td><td className="num">{r.average}</td><td className="num">{npsText(r.nps)}</td></tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            {detail.answers.length > 0 && (
              <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: '12px 0 0' }}>
                {detail.answers.slice(0, 10).map((a: any) => (
                  <li key={a.id}>
                    <Pill tone={CATEGORY[a.category]?.tone || 'muted'}>{a.score}</Pill> <strong>{a.contact}</strong> <span className="muted small">{formatDate(a.at)}</span>
                    {a.comment && <div className="small" style={{ whiteSpace: 'pre-wrap' }}>{a.comment}</div>}
                  </li>
                ))}
              </ul>
            )}
          </Card>

          <Card title="Open tasks">
            {detail.open_tasks.length === 0
              ? <p className="muted">No open tasks for this customer.</p>
              : (
                <ul style={{ margin: 0, paddingLeft: 18 }}>
                  {detail.open_tasks.map((t: any) => <li key={t.id}>{t.subject}<span className="muted small"> {t.due_on ? `due ${formatDate(t.due_on)}` : 'no due date'}{t.owner ? `, ${t.owner}` : ''}</span></li>)}
                </ul>
              )}
            <Link href="/dashboard/crm/tasks" className="small">All activities</Link>
          </Card>
        </div>
      )}
      {task && customer && detail && (
        <TaskForm customer={customer} detail={detail} people={people} onClose={() => setTask(false)} onSaved={load} />
      )}
    </Drawer>
  );
}

const num = (v: unknown) => (Number(v) || 0).toLocaleString(undefined, { maximumFractionDigits: 2 });

// A follow-up task through the existing CRM activities endpoint, so it lands in Activities and on the timeline
function TaskForm({ customer, detail, people, onClose, onSaved }: { customer: Customer; detail: any; people: Person[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const worst = [...(detail.signals as Signal[])].filter((s) => s.score !== null && (s.lost ?? 0) > 0).sort((a, b) => (b.lost ?? 0) - (a.lost ?? 0))[0];
  const inAWeek = new Date(Date.now() + 7 * 86400000);
  const [form, setForm] = useState({
    subject: `Check in with ${customer.name}${worst ? `: ${worst.label.toLowerCase()}` : ''}`,
    body: `Health score ${detail.score ?? '-'} (${BANDS[detail.band]?.label || detail.band}).${worst ? ` ${worst.detail}.` : ''}`,
    due_on: new Date(inAWeek.getTime() - inAWeek.getTimezoneOffset() * 60000).toISOString().slice(0, 10),
    owner_id: customer.owner_id || people.find((p) => p.is_me)?.id || '',
    contact_id: ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      if (!form.subject.trim()) { setError('Add a subject'); return; }
      try {
        await api.post('/api/crm/activities', { kind: 'task', subject: form.subject.trim(), body: form.body, due_on: form.due_on,
          company_id: customer.id, contact_id: form.contact_id || undefined, owner_id: form.owner_id || undefined });
        toast.success('Task created', { detail: form.due_on ? `Due ${formatDate(form.due_on)} in Activities` : 'In Activities' });
        window.dispatchEvent(new Event(CRM_SAVED));
        onClose();
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Create task" onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <ErrorNotice message={error} />
        <label>Subject<input required maxLength={200} value={form.subject} onChange={(e) => set('subject', e.target.value)} /></label>
        <div className="form-grid">
          <label>Due<input type="date" min={today()} value={form.due_on} onChange={(e) => set('due_on', e.target.value)} /></label>
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} label="Owner" />
          <label>Contact
            <select value={form.contact_id} onChange={(e) => set('contact_id', e.target.value)}>
              <option value="">Whole company</option>
              {(detail.contacts || []).map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
        </div>
        <label>Notes<textarea rows={3} value={form.body} onChange={(e) => set('body', e.target.value)} /></label>
        <div className="row-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Create task'}</button>
        </div>
      </form>
    </Modal>
  );
}

// ============================================================ NPS
type Round = {
  id: string; name: string; question: string; audience: string; status: string; closes_on: string | null; opened_at: string;
  invited: number; sent: number; answers: number; promoters: number; passives: number; detractors: number; average: number | null; nps: number | null;
};
type NpsData = { can_write: boolean; can_manage: boolean; company_name: string; rounds: Round[]; audience: { all: number; customers: number }; companies: { id: string; name: string; contacts: number }[] };

function Nps({ onChanged }: { onChanged: () => Promise<void> }) {
  const [data, setData] = useState<NpsData | null>(null);
  const [error, setError] = useState('');
  const [creating, setCreating] = useState(false);
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc<NpsData>('crm', 'nps_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);
  const reload = async () => { await load(); await onChanged(); };

  if (error) return <ErrorNotice title="NPS surveys didn’t load" message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={4} columns={6} />;

  const answered = data.rounds.filter((r) => r.answers > 0);
  const latest = answered[0];
  const chart = [...answered].reverse().map((r) => ({ label: r.name.length > 14 ? `${r.name.slice(0, 13)}…` : r.name, parts: [r.promoters, r.passives, r.detractors] }));

  return (
    <>
      <div className="page-head">
        <p className="muted">Ask customer contacts how likely they are to recommend you, from 0 to 10. Promoters answer 9 or 10, passives 7 or 8, detractors 0 to 6. NPS is the % of promoters minus the % of detractors.</p>
        {data.can_write && <button className="primary" onClick={() => setCreating(true)}>New survey</button>}
      </div>
      {data.rounds.length === 0 ? (
        <EmptyState icon="inbox" title="No NPS surveys yet" line="Send the 0 to 10 question to your customers. Each contact gets a private link and can answer once."
          action={data.can_write ? { label: 'New survey', onClick: () => setCreating(true) } : undefined} />
      ) : (
        <>
          <div className="stats">
            <Stat label="Latest NPS" value={npsText(latest?.nps)} tone={latest?.nps === null || latest?.nps === undefined ? undefined : latest.nps >= 30 ? 'good' : latest.nps < 0 ? 'bad' : 'warn'}
              note={latest ? latest.name : 'No answers yet'} />
            <Stat label="Promoters" value={latest?.promoters ?? 0} />
            <Stat label="Passives" value={latest?.passives ?? 0} />
            <Stat label="Detractors" value={latest?.detractors ?? 0} tone={latest?.detractors ? 'bad' : undefined} />
          </div>
          {chart.length > 0 && (
            <Card title="Answers by round"><Bars rows={chart} series={['Promoters', 'Passives', 'Detractors']} format={(v) => String(v)} /></Card>
          )}
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Round</th><th>Status</th><th className="num">Invited</th><th className="num">Emailed</th><th className="num">Answers</th><th className="num">NPS</th></tr></thead>
              <tbody>
                {data.rounds.map((r) => (
                  <tr key={r.id} {...openRow(() => setOpen(r.id))}>
                    <td className="wrap"><strong>{r.name}</strong><div className="muted small">Opened {formatDate(r.opened_at)}{r.closes_on ? `, closes ${formatDate(r.closes_on)}` : ''}</div></td>
                    <td><Pill tone={r.status === 'open' ? 'info' : 'muted'}>{r.status === 'open' ? 'Open' : 'Closed'}</Pill></td>
                    <td className="num">{r.invited}</td>
                    <td className="num">{r.sent}</td>
                    <td className="num">{r.answers}{r.invited ? <span className="muted small"> ({Math.round((r.answers / r.invited) * 100)}%)</span> : null}</td>
                    <td className="num">{npsText(r.nps)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
      {creating && <RoundForm data={data} onClose={() => setCreating(false)} onSaved={async (id) => { await reload(); setOpen(id); }} />}
      <RoundDrawer id={open} companyName={data.company_name} onClose={() => setOpen(null)} onChanged={reload} />
    </>
  );
}

function RoundForm({ data, onClose, onSaved }: { data: NpsData; onClose: () => void; onSaved: (id: string) => Promise<void> }) {
  const month = new Date().toLocaleDateString('en-US', { month: 'long', year: 'numeric' });
  const [form, setForm] = useState({
    name: `NPS ${month}`, question: `How likely are you to recommend ${data.company_name} to a friend or colleague?`,
    audience: data.audience.customers > 0 ? 'customers' : 'all', closes_on: '', skip_recent_days: '90'
  });
  const [picked, setPicked] = useState<string[]>([]);
  const [q, setQ] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const withEmail = data.companies.filter((c) => c.contacts > 0);
  const reach = form.audience === 'all' ? data.audience.all : form.audience === 'customers' ? data.audience.customers
    : withEmail.filter((c) => picked.includes(c.id)).reduce((s, c) => s + c.contacts, 0);

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const res = await rpc<{ id: string; invited: number }>('crm', 'nps_round_save', {
          p_data: { ...form, company_ids: form.audience === 'companies' ? picked : [] }
        });
        toast.success('Survey created', { detail: `${res.invited} ${res.invited === 1 ? 'contact' : 'contacts'} invited. Email them from the survey.` });
        onClose();
        await onSaved(res.id);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="New NPS survey" onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <ErrorNotice message={error} />
        <label>Name<input required maxLength={160} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
        <label>Question<textarea rows={2} required maxLength={300} value={form.question} onChange={(e) => set('question', e.target.value)} /></label>
        <div className="form-grid">
          <label>Who to ask
            <select value={form.audience} onChange={(e) => set('audience', e.target.value)}>
              <option value="customers">Contacts at customers ({data.audience.customers})</option>
              <option value="all">Contacts at every company ({data.audience.all})</option>
              <option value="companies">Contacts at companies I choose</option>
            </select>
          </label>
          <label>Skip anyone who answered in the last
            <select value={form.skip_recent_days} onChange={(e) => set('skip_recent_days', e.target.value)}>
              <option value="0">Don’t skip anyone</option><option value="30">30 days</option><option value="90">90 days</option><option value="180">6 months</option>
            </select>
          </label>
          <label>Closes on <span className="muted small">(optional)</span><input type="date" min={today()} value={form.closes_on} onChange={(e) => set('closes_on', e.target.value)} /></label>
        </div>
        {form.audience === 'companies' && (
          <fieldset>
            <legend>Companies</legend>
            <input type="search" aria-label="Search companies" placeholder="Search companies" value={q} onChange={(e) => setQ(e.target.value)} />
            <div style={{ maxHeight: 220, overflowY: 'auto' }}>
              {withEmail.filter((c) => hasText(q, c.name)).map((c) => (
                <label key={c.id} className="check">
                  <input type="checkbox" checked={picked.includes(c.id)}
                    onChange={(e) => setPicked((p) => (e.target.checked ? [...p, c.id] : p.filter((x) => x !== c.id)))} />
                  {c.name} <span className="muted small">({c.contacts})</span>
                </label>
              ))}
              {withEmail.length === 0 && <p className="muted">No company has a contact with an email address yet.</p>}
            </div>
          </fieldset>
        )}
        <p className="muted small">Up to {reach} {reach === 1 ? 'contact' : 'contacts'} with an email address. Each gets a private link and can answer once in this round.</p>
        <div className="row-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Creating…' : 'Create survey'}</button>
        </div>
      </form>
    </Modal>
  );
}

function RoundDrawer({ id, companyName, onClose, onChanged }: { id: string | null; companyName: string; onClose: () => void; onChanged: () => Promise<void> }) {
  const [round, setRound] = useState<any>(null);
  const [error, setError] = useState('');
  const [emailReady, setEmailReady] = useState<boolean | null>(null);
  const [sending, setSending] = useState('');
  const [view, setView] = useState<'answers' | 'invites'>('answers');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    if (!id) return;
    try {
      setRound(await rpc('crm', 'nps_round_detail', { p_id: id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [id]);
  useEffect(() => { setRound(null); load(); }, [load]);
  useEffect(() => {
    if (!id) return;
    api.get('/api/crm/emails/status').then((s: any) => setEmailReady(!!s?.configured)).catch(() => setEmailReady(false));
  }, [id]);

  const unsent: any[] = useMemo(() => (round?.invites || []).filter((i: any) => !i.sent_at && !i.responded_at && i.token), [round]);

  const sendAll = () => run(async () => {
    const done: { id: string; activity_id: string | null }[] = [];
    let failed = '';
    for (let n = 0; n < unsent.length; n += 1) {
      const invite = unsent[n];
      setSending(`Sending ${n + 1} of ${unsent.length}…`);
      const first = String(invite.contact || '').trim().split(/\s+/)[0] || 'there';
      try {
        const res: any = await api.post('/api/crm/emails', {
          contact_id: invite.contact_id, to: invite.email,
          subject: `${companyName}: one quick question`,
          body: `Hi ${first},\n\n${round.question}\n\nAnswer from 0 to 10 here. It takes under a minute:\n${surveyLink(invite.token)}\n\nThank you,\n${companyName}`
        });
        done.push({ id: invite.id, activity_id: res?.activity_id || null });
      } catch (err: any) {
        failed = `${invite.contact}: ${err.message}`;
        if (/limit|isn.t set up/i.test(err.message)) break;
      }
    }
    setSending('');
    if (done.length) await rpc('crm', 'nps_invites_sent', { p_round: round.id, p_sent: done });
    if (failed) toast.error(`${done.length} sent, then one failed`, { detail: failed });
    else toast.success(`${done.length} ${done.length === 1 ? 'email' : 'emails'} sent`);
    window.dispatchEvent(new Event(CRM_SAVED));
    await load();
    await onChanged();
  });

  const copy = async (invite: any) => {
    try {
      await navigator.clipboard.writeText(surveyLink(invite.token));
      toast.success('Link copied', { detail: `Send it to ${invite.contact} yourself` });
    } catch {
      window.prompt('Copy this link', surveyLink(invite.token));
    }
  };
  const markSent = (invite: any) => run(async () => {
    try {
      await rpc('crm', 'nps_invites_sent', { p_round: round.id, p_sent: [{ id: invite.id }] });
      await load();
      await onChanged();
    } catch (err: any) { toast.error('Could not mark it sent', { detail: err.message }); }
  });
  const setStatus = (status: string) => run(async () => {
    try {
      await rpc('crm', 'nps_round_status', { p_id: round.id, p_status: status });
      toast.success(status === 'closed' ? 'Survey closed' : 'Survey reopened', { detail: status === 'closed' ? 'Links no longer take answers' : undefined });
      await load();
      await onChanged();
    } catch (err: any) { toast.error('Could not change the survey', { detail: err.message }); }
  });
  const removeRound = () => {
    if (!confirmDelete(`the survey “${round.name}” with its ${round.answers} answers`)) return;
    run(async () => {
      try {
        await rpc('crm', 'nps_round_delete', { p_id: round.id });
        toast.success('Survey deleted');
        onClose();
        await onChanged();
      } catch (err: any) { toast.error('Could not delete the survey', { detail: err.message }); }
    });
  };
  const removeAnswer = (a: any) => {
    if (!confirmDelete(`${a.contact}’s answer`)) return;
    run(async () => {
      try {
        await rpc('crm', 'nps_response_delete', { p_id: a.id });
        toast.success('Answer deleted', { detail: 'Their link stays used, so they can’t answer this round again' });
        await load();
        await onChanged();
      } catch (err: any) { toast.error('Could not delete the answer', { detail: err.message }); }
    });
  };

  return (
    <Drawer open={!!id} title={round?.name || 'Survey'} subtitle={round ? `${round.status === 'open' ? 'Open' : 'Closed'}, opened ${formatDate(round.opened_at)}` : undefined}
      onClose={onClose} width={620}
      footer={round && round.can_write ? (
        <div className="row-actions">
          {round.can_manage && <button type="button" className="ghost" disabled={busy} onClick={removeRound}>Delete</button>}
          <button type="button" disabled={busy} onClick={() => setStatus(round.status === 'open' ? 'closed' : 'open')}>{round.status === 'open' ? 'Close survey' : 'Reopen'}</button>
          {round.status === 'open' && unsent.length > 0 && emailReady && (
            <button className="primary" disabled={busy} onClick={sendAll}>{sending || `Email ${unsent.length} ${unsent.length === 1 ? 'invite' : 'invites'}`}</button>
          )}
        </div>
      ) : undefined}>
      <ErrorNotice message={error} onRetry={load} />
      {!round && !error && <SkeletonTable rows={6} columns={3} />}
      {round && (
        <div className="stack">
          <p className="muted">“{round.question}”</p>
          <div className="stats">
            <Stat label="NPS" value={npsText(round.nps)} note={round.answers ? `Average ${round.average} of 10` : 'No answers yet'} />
            <Stat label="Answers" value={`${round.answers} of ${round.invited}`} note={`${round.sent} emailed`} />
            <Stat label="Promoters" value={round.promoters} tone="good" />
            <Stat label="Detractors" value={round.detractors} tone={round.detractors ? 'bad' : undefined} note={`${round.passives} passives`} />
          </div>
          {round.can_write && round.status === 'open' && unsent.length > 0 && emailReady === false && (
            <p className="notice">Email sending isn’t set up for CRM yet, so copy each contact’s link from Invites and send it yourself, then mark it sent.</p>
          )}
          <Tabs<'answers' | 'invites'> value={view} onChange={setView} options={[
            { id: 'answers', label: `Answers ${round.answers}` }, { id: 'invites', label: `Invites ${round.invited}` }
          ]} />
          {view === 'answers' && (round.responses.length === 0
            ? <EmptyState compact icon="inbox" title="No answers yet" line="Answers and comments show here as contacts reply." />
            : (
              <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
                {round.responses.map((a: any) => (
                  <li key={a.id} className="card">
                    <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                      <span><Pill tone={CATEGORY[a.category]?.tone || 'muted'}>{a.score} {CATEGORY[a.category]?.label}</Pill> <strong>{a.contact}</strong>{a.company && <span className="muted"> at {a.company}</span>}</span>
                      <span className="muted small">{formatDate(a.at)}</span>
                    </div>
                    {a.comment ? <p style={{ whiteSpace: 'pre-wrap', margin: '6px 0 0' }}>{a.comment}</p> : <p className="muted small" style={{ margin: '6px 0 0' }}>No comment</p>}
                    {round.can_manage && <button type="button" className="ghost small" disabled={busy} onClick={() => removeAnswer(a)}>Delete answer</button>}
                  </li>
                ))}
              </ul>
            ))}
          {view === 'invites' && (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Contact</th><th>Status</th>{round.can_write && <th />}</tr></thead>
                <tbody>
                  {round.invites.map((i: any) => (
                    <tr key={i.id}>
                      <td className="wrap">{i.contact}{i.company && <span className="muted"> at {i.company}</span>}<div className="muted small">{i.email}</div></td>
                      <td>{i.responded_at ? <Pill tone="good">Answered</Pill> : i.sent_at ? <Pill tone="info">Emailed {formatDate(i.sent_at)}</Pill> : <Pill tone="muted">Not sent</Pill>}</td>
                      {round.can_write && (
                        <td className="num">
                          {i.token && round.status === 'open' && <button type="button" className="ghost small" onClick={() => copy(i)}>Copy link</button>}
                          {i.token && !i.sent_at && round.status === 'open' && <button type="button" className="ghost small" disabled={busy} onClick={() => markSent(i)}>Mark sent</button>}
                        </td>
                      )}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}
    </Drawer>
  );
}

// ============================================================ scoring
function Scoring({ data, onSaved }: { data: Overview; onSaved: () => Promise<void> }) {
  const s = data.settings;
  const [weights, setWeights] = useState<Record<string, string>>(() => Object.fromEntries(SIGNALS.map((x) => [x.key, String(s.weights[x.key] ?? 0)])));
  const [healthy, setHealthy] = useState(String(s.healthy_from));
  const [critical, setCritical] = useState(String(s.critical_below));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const total = Object.values(weights).reduce((a, v) => a + (Number(v) || 0), 0);
  const edit = data.can_manage;

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('crm', 'health_save_settings', { p_data: { weights, healthy_from: healthy, critical_below: critical } });
        toast.success('Scoring saved', { detail: 'Every customer’s score uses the new weights now' });
        setError('');
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const reset = () => {
    setWeights(Object.fromEntries(SIGNALS.map((x) => [x.key, String(s.defaults[x.key] ?? 0)])));
    setHealthy('70');
    setCritical('40');
  };

  return (
    <form className="card stack" onSubmit={save}>
      <p className="muted">How much each signal counts towards the score. Weights don’t need to add up to 100: each is shared out against the total of the signals a customer has data for.{!edit && ' Only owners and admins can change these.'}</p>
      <ErrorNotice message={error} />
      <div className="table-wrap">
        <table>
          <thead><tr><th>Signal</th><th className="num">Weight</th><th className="num">Share</th></tr></thead>
          <tbody>
            {SIGNALS.map((x) => (
              <tr key={x.key}>
                <td className="wrap"><strong>{x.label}</strong><div className="muted small">{x.help}</div></td>
                <td className="num">
                  <input type="number" min="0" max="100" step="1" inputMode="numeric" aria-label={`${x.label} weight`} disabled={!edit} style={{ width: 80 }}
                    value={weights[x.key]} onChange={(e) => setWeights((w) => ({ ...w, [x.key]: e.target.value }))} />
                </td>
                <td className="num">{total ? `${Math.round(((Number(weights[x.key]) || 0) / total) * 100)}%` : '-'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <div className="form-grid">
        <label>Healthy from<input type="number" min="1" max="100" disabled={!edit} value={healthy} onChange={(e) => setHealthy(e.target.value)} /></label>
        <label>Critical below<input type="number" min="0" max="99" disabled={!edit} value={critical} onChange={(e) => setCritical(e.target.value)} /></label>
      </div>
      <p className="muted small">Between the two is at risk. Scores are saved every morning so the list can show the change against 30 days ago.{s.updated_at ? ` Last changed ${formatDate(s.updated_at)}.` : ''}</p>
      {edit && (
        <div className="row-actions">
          <button type="button" onClick={reset}>Back to defaults</button>
          <button className="primary" disabled={busy || total === 0}>{busy ? 'Saving…' : 'Save scoring'}</button>
        </div>
      )}
    </form>
  );
}
