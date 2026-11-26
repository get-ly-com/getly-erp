import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Meter, Pill, Stat, Tabs, confirmDelete, day, hasText, openRow, todayIso } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import s from '@/styles/exit-interviews.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Exit interviews. HR sends a leaver a survey when offboarding starts, or records an interview held in person.
// Only HR managers see individual answers, and never the leaver's own line manager. Analytics hide any group
// smaller than 5 leavers so nobody can be picked out.
export default function ExitInterviews() {
  return <AppShell><ExitApp /></AppShell>;
}

type Interview = {
  id: string; employee_id: string; employee: string; job_title: string | null; has_login: boolean;
  department_id: string | null; department: string | null; offboarding_id: string | null;
  method: 'survey' | 'in_person'; status: 'sent' | 'completed' | 'declined';
  leaving_date: string | null; leaving_type: string | null; interviewer_id: string | null; interviewer: string | null;
  interviewed_on: string | null; self_completed: boolean; sent_at: string | null; completed_at: string | null; answers_hidden: boolean;
  primary_reason?: string | null; secondary_reason?: string | null;
  rating_manager?: number | null; rating_team?: number | null; rating_pay?: number | null;
  rating_growth?: number | null; rating_workload?: number | null; rating_culture?: number | null;
  would_return?: boolean | null; would_recommend?: boolean | null; comments?: string | null; regrettable?: boolean | null;
};
type ToAsk = { offboarding_id: string; employee_id: string; employee: string; job_title: string | null; last_day: string; reason: string; status: string; has_login: boolean };
type Person = { id: string; name: string; job_title: string | null; end_date: string | null; is_me: boolean; active: boolean };
type Mine = { id: string; status: string; leaving_date: string | null; sent_at: string | null; completed_at: string | null };
type Overview = { role: 'admin' | 'staff'; me: string | null; today: string; min_group: number; mine: Mine[]; interviews: Interview[]; to_ask: ToAsk[]; people: Person[] };
type Cut = { key: string; label: string; hidden: boolean; n?: number; headcount?: number; turnover_pct?: number | null;
  interviews?: number; avg_rating?: number | null; top_reason?: string | null;
  manager?: number | null; team?: number | null; pay?: number | null; growth?: number | null; workload?: number | null; culture?: number | null };
type Share = { key: string; count: number; pct: number | null };
type Analytics = {
  from: string; to: string; months: number; min_group: number; leavers: number | null; avg_headcount: number; turnover_pct: number | null;
  monthly: Cut[]; departments: Cut[]; status: { sent: number; completed: number; declined: number }; completed: number;
  reasons: Share[] | null; reasons_any: Share[] | null;
  ratings: { n: number; manager: number | null; team: number | null; pay: number | null; growth: number | null; workload: number | null; culture: number | null;
    would_return_pct: number | null; would_recommend_pct: number | null } | null;
  trend: Cut[]; regrettable: { regrettable: number; not_regrettable: number; not_flagged: number; pct: number } | null; flagged: number;
};

const LEAVING_TYPE: Record<string, string> = {
  resigned: 'Resigned', dismissed: 'Dismissed', redundancy: 'Redundancy', retired: 'Retirement', contract_end: 'End of contract', mutual: 'Mutual agreement'
};
const EXIT_REASON: Record<string, string> = {
  pay: 'Pay', career_growth: 'Career growth', manager: 'Manager', workload: 'Workload', culture: 'Culture', flexibility: 'Flexibility',
  relocation: 'Relocation', personal: 'Personal reasons', better_offer: 'Better offer', other: 'Other'
};
const STATUS: Record<string, { label: string; tone: 'good' | 'warn' | 'muted' }> = {
  sent: { label: 'Waiting for reply', tone: 'warn' }, completed: { label: 'Completed', tone: 'good' }, declined: { label: 'Declined', tone: 'muted' }
};
const RATINGS: { key: 'manager' | 'team' | 'pay' | 'growth' | 'workload' | 'culture'; label: string; question: string }[] = [
  { key: 'manager', label: 'Manager', question: 'Your manager' },
  { key: 'team', label: 'Team', question: 'Your team and colleagues' },
  { key: 'pay', label: 'Pay', question: 'Pay and benefits' },
  { key: 'growth', label: 'Growth', question: 'Chances to learn and grow' },
  { key: 'workload', label: 'Workload', question: 'Your workload' },
  { key: 'culture', label: 'Culture', question: 'The culture here' }
];
type View = 'all' | 'sent' | 'completed' | 'declined' | 'regrettable';
const TITLE = 'Exit interviews';
const LINE = 'Hear why people leave, from a survey they fill in or an interview in person. Only HR managers see individual answers, never the leaver’s own manager.';

const yesNo = (v: boolean | null | undefined) => (v === true ? 'Yes' : v === false ? 'No' : '-');
const fmt = (v: number | null | undefined, digits = 1) => (v === null || v === undefined ? '-' : Number(v).toFixed(digits));
const pct = (v: number | null | undefined) => (v === null || v === undefined ? '-' : `${Number(v).toFixed(0)}%`);
const showWarnings = (title: string, warnings: string[] | undefined) => {
  if (warnings && warnings.length) toast.info(title, { detail: warnings.join(' ') });
  else toast.success(title);
};

function Page({ actions, children }: { actions?: ReactNode; children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>{TITLE}</h1>
          <p className="muted">{LINE}</p>
        </div>
        {actions && <div className={g.actions}>{actions}</div>}
      </div>
      {children}
    </div>
  );
}

function ExitApp() {
  const router = useRouter();
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'interviews' | 'analytics'>('interviews');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('all');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Interview | { employee_id?: string } | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('hr', 'exit_interviews_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const take = typeof router.query.take === 'string' ? router.query.take : null;
  const home = () => { router.push('/dashboard/hr/exit-interviews', undefined, { shallow: true }); load(); };

  if (!data) {
    return (
      <Page>
        {error
          ? <ErrorNotice title="Exit interviews didn’t load" message={error} onRetry={load} />
          : <div className="stack" role="status" aria-label="Loading exit interviews"><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></div>}
      </Page>
    );
  }

  if (take && data.mine.some((m) => m.id === take)) return <Page><TakeSurvey id={take} onDone={home} /></Page>;

  // Anyone without an HR role sees only their own survey
  if (data.role === 'staff') {
    const waiting = data.mine.filter((m) => m.status === 'sent');
    return (
      <Page>
        <div className="card">
          {waiting.length ? (
            <EmptyState icon="hr" title="Your exit survey" line="Before you go, please tell us about your time here. It takes about five minutes. Only HR sees your answers, not your manager."
              action={{ label: 'Fill in the survey', onClick: () => router.push({ pathname: '/dashboard/hr/exit-interviews', query: { take: waiting[0].id } }, undefined, { shallow: true }) }} />
          ) : data.mine.length ? (
            <EmptyState icon="check" tone="done" title="Thank you" line="Your exit survey is done. We wish you well in what comes next." />
          ) : (
            <EmptyState icon="hr" title="Nothing for you here" line="If you are leaving, HR may send you a short exit survey. It shows up here and in your notifications." />
          )}
        </div>
      </Page>
    );
  }

  const send = (row: ToAsk) => run(async () => {
    try {
      await rpc('hr', 'exit_interview_send', { p_employee: row.employee_id });
      toast.success('Exit survey sent', { detail: `${row.employee} gets a notification and can fill it in while their login is active.` });
      load();
    } catch (err: any) { toast.error('Couldn’t send the survey', { detail: err.message }); }
  });

  const rows = data.interviews;
  const inView = (x: Interview, v: View) => v === 'all' || (v === 'regrettable' ? x.regrettable === true : x.status === v);
  const matching = rows.filter((x) => hasText(q, x.employee, x.department, x.job_title, x.interviewer,
    x.primary_reason ? EXIT_REASON[x.primary_reason] : '', x.leaving_type ? LEAVING_TYPE[x.leaving_type] : ''));
  const shown = matching.filter((x) => inView(x, view));
  const count = (v: View) => matching.filter((x) => inView(x, v)).length;
  const open = rows.find((x) => x.id === openId) || null;
  const yearAgo = `${Number(data.today.slice(0, 4)) - 1}${data.today.slice(4)}`;
  const recent = rows.filter((x) => (x.leaving_date || x.completed_at || '') >= yearAgo);
  const completed = recent.filter((x) => x.status === 'completed').length;
  const replied = recent.filter((x) => x.status !== 'sent').length;

  return (
    <Page actions={<button className="primary" onClick={() => setEditing({})}>Record an interview</button>}>
      <Tabs<'interviews' | 'analytics'> value={tab} onChange={setTab}
        options={[{ id: 'interviews', label: 'Interviews' }, { id: 'analytics', label: 'Analytics' }]} />

      {tab === 'analytics' ? <AnalyticsView /> : (
        <>
          <div className="stats">
            <Stat label="Leavers to ask" value={data.to_ask.length} tone={data.to_ask.length ? 'warn' : undefined} note="In offboarding with no interview yet" />
            <Stat label="Waiting for reply" value={rows.filter((x) => x.status === 'sent').length} note="Surveys sent, not answered" />
            <Stat label="Completed in 12 months" value={completed} note={replied ? `${Math.round((completed / replied) * 100)}% of those who replied` : 'None yet'} />
            <Stat label="Regrettable leavers" value={recent.filter((x) => x.regrettable).length} note={`${recent.filter((x) => x.regrettable === undefined || x.regrettable === null).length} not flagged yet`} />
          </div>

          {data.to_ask.length > 0 && (
            <div className="card table-wrap">
              <h2 style={{ marginTop: 0 }}>Leavers to ask</h2>
              <table>
                <thead><tr><th>Person</th><th>Last day</th><th>Offboarding</th><th /></tr></thead>
                <tbody>
                  {data.to_ask.map((row) => (
                    <tr key={row.offboarding_id}>
                      <td className="wrap">{row.employee}{row.job_title && <div className="muted small">{row.job_title}</div>}</td>
                      <td>{day(row.last_day)}</td>
                      <td>{row.status === 'open' ? <Pill tone="info">Leaving</Pill> : <Pill tone="muted">Left</Pill>}</td>
                      <td className="row-actions">
                        {row.has_login
                          ? <button className="small primary" disabled={busy} onClick={() => send(row)}>Send survey</button>
                          : <span className="muted small">No login</span>}
                        <button className="small" disabled={busy} onClick={() => setEditing({ employee_id: row.employee_id })}>Record in person</button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          <div className="card table-wrap">
            {rows.length === 0 ? (
              <EmptyState icon="hr" title="No exit interviews yet"
                line="When someone hands in notice, start their offboarding and send them the exit survey from there, or record an interview you held in person."
                action={{ label: 'Record an interview', onClick: () => setEditing({}) }} />
            ) : (
              <>
                <ListFilter<View> q={q} onQ={setQ} placeholder="Search exit interviews" value={view} onChange={setView} shown={shown.length} noun="interviews"
                  options={[{ value: 'all', label: `All (${count('all')})` }, { value: 'sent', label: `Waiting (${count('sent')})` },
                    { value: 'completed', label: `Completed (${count('completed')})` }, { value: 'declined', label: `Declined (${count('declined')})` },
                    { value: 'regrettable', label: `Regrettable (${count('regrettable')})` }]} />
                {shown.length === 0 ? (
                  <EmptyState compact icon="hr" title="No interviews match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} />
                ) : (
                  <table>
                    <thead><tr><th>Person</th><th>Left</th><th>How</th><th>Main reason</th><th>Regrettable</th><th>Status</th></tr></thead>
                    <tbody>
                      {shown.map((x) => (
                        <tr key={x.id} {...openRow(() => setOpenId(x.id))}>
                          <td className="wrap">{x.employee}<div className="muted small">{[x.job_title, x.department].filter(Boolean).join(', ')}</div></td>
                          <td>{day(x.leaving_date)}<div className="muted small">{x.leaving_type ? LEAVING_TYPE[x.leaving_type] : ''}</div></td>
                          <td>{x.method === 'survey' ? 'Survey' : 'In person'}{x.interviewer && <div className="muted small">{x.interviewer}</div>}</td>
                          <td>{x.answers_hidden ? <span className="muted">Hidden</span> : x.primary_reason ? EXIT_REASON[x.primary_reason] : '-'}</td>
                          <td>{x.answers_hidden ? '-' : x.regrettable === true ? <Pill tone="bad">Regrettable</Pill> : x.regrettable === false ? 'No' : <span className="muted">Not flagged</span>}</td>
                          <td><Pill tone={STATUS[x.status].tone}>{STATUS[x.status].label}</Pill></td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                )}
              </>
            )}
            <p className="muted small">Only HR managers see answers. If you are the leaver’s line manager, their answers stay hidden from you and another HR manager handles the interview.</p>
          </div>
        </>
      )}

      <Drawer open={!!open} width={620} onClose={() => setOpenId(null)} title={open ? open.employee : ''}
        subtitle={open ? [open.job_title, open.department].filter(Boolean).join(', ') : ''}
        footer={open && !open.answers_hidden ? <button onClick={() => setEditing(open)}>Edit</button> : undefined}>
        {open && <Detail key={open.id} x={open} onChanged={load} />}
      </Drawer>

      {editing && (
        <InterviewForm item={'id' in editing ? editing as Interview : null} employeeId={'id' in editing ? undefined : (editing as { employee_id?: string }).employee_id}
          people={data.people} onClose={() => setEditing(null)}
          onSaved={(id) => { setEditing(null); load(); setOpenId(id); }}
          onDeleted={() => { setEditing(null); setOpenId(null); load(); }} />
      )}
    </Page>
  );
}

function Detail({ x, onChanged }: { x: Interview; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const flag = (value: boolean | null) => run(async () => {
    try { await rpc('hr', 'exit_interview_flag', { p_id: x.id, p_regrettable: value }); toast.success('Flag saved'); onChanged(); }
    catch (err: any) { toast.error('Couldn’t save the flag', { detail: err.message }); }
  });
  return (
    <div>
      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Status</dt><dd>{STATUS[x.status].label}</dd></div>
          <div><dt>Leaving date</dt><dd>{day(x.leaving_date)}</dd></div>
          <div><dt>How they left</dt><dd>{x.leaving_type ? LEAVING_TYPE[x.leaving_type] : '-'}</dd></div>
          <div><dt>Interview</dt><dd>{x.method === 'survey' ? (x.self_completed ? 'Survey, filled in by them' : 'Survey') : `In person${x.interviewed_on ? `, ${day(x.interviewed_on)}` : ''}`}</dd></div>
          {x.interviewer && <div><dt>Interviewed by</dt><dd>{x.interviewer}</dd></div>}
          {x.sent_at && <div><dt>Survey sent</dt><dd>{day(x.sent_at.slice(0, 10))}</dd></div>}
        </dl>
      </div>
      {x.answers_hidden ? (
        <div className={g.section}>
          <p className="muted" style={{ margin: 0 }}>You are their line manager, so their answers are hidden from you. Another HR manager can see and edit this interview.</p>
        </div>
      ) : (
        <>
          <div className={g.section}>
            <h4>Regrettable leaver</h4>
            <div className={g.actions}>
              {([[true, 'Regrettable'], [false, 'Not regrettable'], [null, 'Not decided']] as [boolean | null, string][]).map(([v, label]) => (
                <button key={label} className={`small ${x.regrettable === v || (v === null && (x.regrettable === undefined || x.regrettable === null)) ? 'primary' : ''}`}
                  disabled={busy} aria-pressed={x.regrettable === v} onClick={() => flag(v)}>{label}</button>
              ))}
            </div>
            <p className="muted small" style={{ margin: 0 }}>Regrettable means you would have wanted to keep them. Only HR sees this.</p>
          </div>
          {x.status === 'completed' ? (
            <>
              <div className={g.section}>
                <h4>Why they left</h4>
                <p style={{ margin: 0 }}>{x.primary_reason ? EXIT_REASON[x.primary_reason] : 'No reason given'}{x.secondary_reason ? `, and ${EXIT_REASON[x.secondary_reason].toLowerCase()}` : ''}</p>
              </div>
              <div className={g.section}>
                <h4>Ratings<span className="muted small">1 is poor, 5 is excellent</span></h4>
                <dl className={s.ratings}>
                  {RATINGS.map((r) => <div key={r.key}><dt>{r.label}</dt><dd>{(x as any)[`rating_${r.key}`] ?? '-'}</dd></div>)}
                  <div><dt>Would come back</dt><dd>{yesNo(x.would_return)}</dd></div>
                  <div><dt>Would recommend us</dt><dd>{yesNo(x.would_recommend)}</dd></div>
                </dl>
              </div>
              {x.comments && (
                <div className={g.section}>
                  <h4>Comments</h4>
                  <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{x.comments}</p>
                </div>
              )}
            </>
          ) : (
            <div className={g.section}>
              <p className="muted" style={{ margin: 0 }}>{x.status === 'sent' ? 'They have not filled in the survey yet. It stays open while their login is active.' : 'They chose not to take part.'}</p>
            </div>
          )}
        </>
      )}
    </div>
  );
}

function InterviewForm({ item, employeeId, people, onClose, onSaved, onDeleted }: {
  item: Interview | null; employeeId?: string; people: Person[]; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void;
}) {
  const r = (k: string) => (item && (item as any)[`rating_${k}`] != null ? String((item as any)[`rating_${k}`]) : '');
  const tri = (v: boolean | null | undefined) => (v === true ? 'true' : v === false ? 'false' : '');
  const [form, setForm] = useState({
    employee_id: item?.employee_id || employeeId || '', leaving_date: item?.leaving_date || '', leaving_type: item?.leaving_type || '',
    status: item?.status || 'completed', interviewer_id: item?.interviewer_id || '', interviewed_on: item?.interviewed_on || (item ? '' : todayIso()),
    primary_reason: item?.primary_reason || '', secondary_reason: item?.secondary_reason || '',
    rating_manager: r('manager'), rating_team: r('team'), rating_pay: r('pay'), rating_growth: r('growth'), rating_workload: r('workload'), rating_culture: r('culture'),
    would_return: tri(item?.would_return), would_recommend: tri(item?.would_recommend), comments: item?.comments || '', regrettable: tri(item?.regrettable)
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const person = people.find((p) => p.id === form.employee_id);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const payload: Record<string, unknown> = { ...form };
        if (item) delete payload.employee_id;
        if (!payload.leaving_date && person?.end_date) payload.leaving_date = person.end_date;
        const result = await rpc<{ id: string; warnings: string[] }>('hr', 'exit_interview_save', { p_id: item?.id || null, p_data: payload });
        showWarnings(item ? 'Exit interview saved' : 'Exit interview recorded', result.warnings);
        onSaved(result.id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!item || !confirmDelete(`the exit interview for ${item.employee}`)) return;
    run(async () => {
      try { await rpc('hr', 'exit_interview_delete', { p_id: item.id }); toast.success('Exit interview deleted'); onDeleted(); }
      catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={item ? `Exit interview, ${item.employee}` : 'Record an exit interview'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          {!item && (
            <label>Person leaving
              <select required value={form.employee_id} onChange={(e) => set('employee_id', e.target.value)}>
                <option value="">Choose</option>
                {people.filter((p) => !p.is_me).map((p) => <option key={p.id} value={p.id}>{p.name}{p.active ? '' : ' (left)'}</option>)}
              </select>
            </label>
          )}
          <label>Leaving date<input type="date" value={form.leaving_date || (item ? '' : person?.end_date || '')} onChange={(e) => set('leaving_date', e.target.value)} /></label>
          <label>How they left
            <select value={form.leaving_type} onChange={(e) => set('leaving_type', e.target.value)}>
              <option value="">Not set</option>
              {Object.entries(LEAVING_TYPE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label>Status
            <select value={form.status} onChange={(e) => set('status', e.target.value)}>
              {item?.method === 'survey' && <option value="sent">Waiting for reply</option>}
              <option value="completed">Completed</option>
              <option value="declined">Declined</option>
            </select>
          </label>
          {item?.method !== 'survey' && (
            <>
              <label>Interviewed by
                <select value={form.interviewer_id} onChange={(e) => set('interviewer_id', e.target.value)}>
                  <option value="">Choose</option>
                  {people.filter((p) => p.active && p.id !== form.employee_id).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
                </select>
              </label>
              <label>Interview date<input type="date" value={form.interviewed_on} onChange={(e) => set('interviewed_on', e.target.value)} /></label>
            </>
          )}
        </div>

        {form.status === 'completed' && (
          <>
            <div className="form-grid">
              <label>Main reason
                <select value={form.primary_reason} onChange={(e) => set('primary_reason', e.target.value)}>
                  <option value="">Choose</option>
                  {Object.entries(EXIT_REASON).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select>
              </label>
              <label>Second reason
                <select value={form.secondary_reason} disabled={!form.primary_reason} onChange={(e) => set('secondary_reason', e.target.value)}>
                  <option value="">None</option>
                  {Object.entries(EXIT_REASON).filter(([k]) => k !== form.primary_reason).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select>
              </label>
            </div>
            <div className="form-grid">
              {RATINGS.map((rt) => (
                <label key={rt.key}>{rt.question}
                  <select value={(form as any)[`rating_${rt.key}`]} onChange={(e) => set(`rating_${rt.key}` as keyof typeof form, e.target.value)}>
                    <option value="">Not rated</option>
                    {[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{n}{n === 1 ? ', poor' : n === 5 ? ', excellent' : ''}</option>)}
                  </select>
                </label>
              ))}
              <label>Would come back
                <select value={form.would_return} onChange={(e) => set('would_return', e.target.value)}>
                  <option value="">Not asked</option><option value="true">Yes</option><option value="false">No</option>
                </select>
              </label>
              <label>Would recommend us
                <select value={form.would_recommend} onChange={(e) => set('would_recommend', e.target.value)}>
                  <option value="">Not asked</option><option value="true">Yes</option><option value="false">No</option>
                </select>
              </label>
            </div>
            <label>Comments<textarea maxLength={10000} value={form.comments} onChange={(e) => set('comments', e.target.value)}
              placeholder="What they said, in their words where you can" /></label>
          </>
        )}
        <label>Regrettable leaver
          <select value={form.regrettable} onChange={(e) => set('regrettable', e.target.value)}>
            <option value="">Not decided</option><option value="true">Yes, we wanted to keep them</option><option value="false">No</option>
          </select>
        </label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {item && <button type="button" className="danger" disabled={busy} onClick={remove}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{item ? 'Save' : 'Record interview'}</button>
        </div>
      </form>
    </Modal>
  );
}

// The leaver's own survey
function TakeSurvey({ id, onDone }: { id: string; onDone: () => void }) {
  const [data, setData] = useState<{ id: string; status: string; company: string | null; name: string } | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Record<string, string | number | boolean | null>>({ primary_reason: '', secondary_reason: '', comments: '' });
  const [missing, setMissing] = useState(false);
  const [done, setDone] = useState<'' | 'completed' | 'declined'>('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('hr', 'exit_interview_take', { p_id: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);
  const set = (k: string, v: string | number | boolean | null) => setForm((now) => ({ ...now, [k]: v }));

  const back = <div><button className="small" onClick={onDone}>Back</button></div>;
  if (error) return <div className={s.take}>{back}<ErrorNotice message={error} onRetry={load} /></div>;
  if (!data) return <div className={s.take} role="status" aria-label="Loading survey"><SkeletonText lines={8} /></div>;
  if (done || data.status !== 'sent') {
    const declined = done === 'declined' || (!done && data.status === 'declined');
    return (
      <div className={s.take}>
        <div className="card">
          <EmptyState icon="check" tone="done" title={declined ? 'No problem' : 'Thank you'}
            line={declined ? 'You chose not to take the survey. We wish you well.' : 'Your answers went to HR only. We wish you well in what comes next.'}
            action={{ label: 'Done', onClick: onDone }} />
        </div>
      </div>
    );
  }

  const send = async (decline: boolean) => {
    if (!decline && !form.primary_reason) {
      setMissing(true);
      document.getElementById('q-reason')?.scrollIntoView({ behavior: 'smooth', block: 'center' });
      return;
    }
    if (decline && !(await confirmDialog('Skip the exit survey? You will not be asked again.'))) return;
    run(async () => {
      try {
        const r = await rpc<{ status: 'completed' | 'declined' }>('hr', 'exit_interview_submit', { p_id: data.id, p_data: decline ? { decline: true } : form });
        setDone(r.status);
        window.scrollTo({ top: 0, behavior: 'smooth' });
      } catch (err: any) { toast.error('Your answers weren’t sent', { detail: err.message }); }
    });
  };

  return (
    <form className={s.take} onSubmit={(e) => { e.preventDefault(); send(false); }} noValidate>
      {back}
      <div>
        <h2 style={{ margin: '0 0 6px' }}>Your exit survey</h2>
        <p style={{ margin: 0 }}>Thank you for your time{data.company ? ` at ${data.company}` : ''}. Honest answers help us make it a better place to work.</p>
      </div>
      <div className={s.notice}>
        <Icon name="info" size={16} />
        <span>Only HR managers see your answers. Your manager does not. Reports only show groups of 5 or more leavers.</span>
      </div>

      <div id="q-reason" className={`${s.tq} ${missing && !form.primary_reason ? s.tqMissing : ''}`}>
        <fieldset>
          <legend>1. What is the main reason you are leaving?</legend>
          <select aria-label="Main reason" value={String(form.primary_reason || '')} onChange={(e) => { set('primary_reason', e.target.value); setMissing(false); }}>
            <option value="">Choose</option>
            {Object.entries(EXIT_REASON).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </fieldset>
        {missing && !form.primary_reason && <span className={`small ${g.bad}`}>This one needs an answer</span>}
        <fieldset>
          <legend>Is there a second reason? <span className="muted small">(optional)</span></legend>
          <select aria-label="Second reason" value={String(form.secondary_reason || '')} disabled={!form.primary_reason} onChange={(e) => set('secondary_reason', e.target.value)}>
            <option value="">None</option>
            {Object.entries(EXIT_REASON).filter(([k]) => k !== form.primary_reason).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </fieldset>
      </div>

      <div className={s.tq}>
        <fieldset>
          <legend>2. How would you rate these? <span className="muted small">1 is poor, 5 is excellent</span></legend>
          <div className={s.rate}>
            {RATINGS.map((rt) => (
              <RateRow key={rt.key} label={rt.question} value={form[`rating_${rt.key}`] as number | undefined} onChange={(n) => set(`rating_${rt.key}`, n)} />
            ))}
          </div>
        </fieldset>
      </div>

      <div className={s.tq}>
        <YesNo legend="3. Would you consider coming back one day?" value={form.would_return as boolean | undefined} onChange={(v) => set('would_return', v)} />
        <YesNo legend="4. Would you recommend us as a place to work?" value={form.would_recommend as boolean | undefined} onChange={(v) => set('would_recommend', v)} />
      </div>

      <div className={s.tq}>
        <fieldset>
          <legend>5. Anything else you would like to tell us? <span className="muted small">(optional)</span></legend>
          <textarea aria-label="Comments" rows={5} maxLength={10000} value={String(form.comments || '')} onChange={(e) => set('comments', e.target.value)}
            placeholder="What worked, what did not, and what would have made you stay" />
        </fieldset>
      </div>

      <div className={s.actionsBar}>
        <button type="button" className="ghost" disabled={busy} onClick={() => send(true)}>I’d rather not</button>
        <button className="primary always" disabled={busy}>Send my answers</button>
      </div>
    </form>
  );
}

function RateRow({ label, value, onChange }: { label: string; value: number | undefined; onChange: (n: number) => void }) {
  return (
    <>
      <span className="small">{label}</span>
      <div className={s.scale} role="radiogroup" aria-label={`${label}, 1 is poor, 5 is excellent`}>
        {[1, 2, 3, 4, 5].map((n) => (
          <button key={n} type="button" role="radio" aria-checked={value === n} className={s.pick} onClick={() => onChange(n)}>{n}</button>
        ))}
      </div>
    </>
  );
}

function YesNo({ legend, value, onChange }: { legend: string; value: boolean | undefined; onChange: (v: boolean) => void }) {
  return (
    <fieldset>
      <legend>{legend}</legend>
      <div className={s.scale} style={{ gridTemplateColumns: 'repeat(2, minmax(0, 1fr))' }} role="radiogroup" aria-label={legend}>
        <button type="button" role="radio" aria-checked={value === true} className={s.pick} onClick={() => onChange(true)}>Yes</button>
        <button type="button" role="radio" aria-checked={value === false} className={s.pick} onClick={() => onChange(false)}>No</button>
      </div>
    </fieldset>
  );
}

function AnalyticsView() {
  const [months, setMonths] = useState(12);
  const [data, setData] = useState<Analytics | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setData(await rpc<Analytics>('hr', 'exit_interview_analytics', { p_months: months })); setError(''); } catch (err: any) { setError(err.message); }
  }, [months]);
  useEffect(() => { setData(null); load(); }, [load]);

  if (error) return <ErrorNotice title="Analytics didn’t load" message={error} onRetry={load} />;
  if (!data) return <div className="stack" role="status" aria-label="Loading analytics"><SkeletonStats count={4} /><SkeletonTable rows={6} columns={4} /></div>;
  const k = data.min_group;
  const few = `Fewer than ${k}`;
  const hiddenNote = <p className="muted small" style={{ margin: 0 }}>To protect privacy, any group with fewer than {k} leavers is hidden, and so is the next smallest group when the hidden one could be worked out from the total.</p>;

  return (
    <div className="stack">
      <div className={g.actions} style={{ justifyContent: 'space-between' }}>
        <span className="muted small">{day(data.from)} to {day(data.to)}</span>
        <select aria-label="Period" value={months} onChange={(e) => setMonths(Number(e.target.value))}>
          <option value={6}>Last 6 months</option><option value={12}>Last 12 months</option><option value={24}>Last 24 months</option>
        </select>
      </div>
      <div className="stats">
        <Stat label="Leavers" value={data.leavers ?? few} note={`Average headcount ${fmt(data.avg_headcount)}`} />
        <Stat label="Turnover" value={data.turnover_pct === null ? '-' : `${fmt(data.turnover_pct)}%`} note="Leavers over average headcount" />
        <Stat label="Interviews completed" value={data.completed} note={`${data.status.sent} waiting, ${data.status.declined} declined`} />
        <Stat label="Regrettable" value={data.regrettable ? `${fmt(data.regrettable.pct, 0)}%` : '-'}
          note={data.regrettable ? `${data.regrettable.regrettable} of ${data.flagged} flagged leavers` : `Shows once ${k} leavers are flagged`} />
      </div>

      <div className={s.grid2}>
        <div className="card table-wrap">
          <h2 style={{ marginTop: 0 }}>Leavers by month</h2>
          <table>
            <thead><tr><th>Month</th><th className="num">Leavers</th><th className="num">Headcount</th><th className="num">Turnover</th></tr></thead>
            <tbody>
              {data.monthly.map((m) => (
                <tr key={m.key}>
                  <th scope="row">{m.label}</th>
                  {m.hidden ? <td className="muted" colSpan={3}>{few} leavers, hidden</td> : (
                    <><td className="num">{m.n}</td><td className="num">{fmt(m.headcount)}</td><td className="num">{m.turnover_pct == null ? '-' : `${fmt(m.turnover_pct)}%`}</td></>
                  )}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="card table-wrap">
          <h2 style={{ marginTop: 0 }}>By department</h2>
          {data.departments.length === 0 ? <p className="muted">No departments yet.</p> : (
            <table>
              <thead><tr><th>Department</th><th className="num">Leavers</th><th className="num">Turnover</th><th className="num">Avg rating</th><th>Top reason</th></tr></thead>
              <tbody>
                {data.departments.map((d) => (
                  <tr key={d.key}>
                    <th scope="row" className="wrap">{d.label}</th>
                    {d.hidden ? <td className="muted" colSpan={4}>{few} leavers, hidden</td> : (
                      <><td className="num">{d.n}</td><td className="num">{d.turnover_pct == null ? '-' : `${fmt(d.turnover_pct)}%`}</td>
                        <td className="num">{fmt(d.avg_rating)}</td><td>{d.top_reason ? EXIT_REASON[d.top_reason] : <span className="muted">-</span>}</td></>
                    )}
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          <p className="muted small">Ratings and reasons for a department show once {k} interviews back them.</p>
        </div>
      </div>

      <div className={s.grid2}>
        <div className="card">
          <h2 style={{ marginTop: 0 }}>Why people leave</h2>
          {!data.reasons ? <p className="muted">Shows once {k} or more interviews are completed in this period. {data.completed} so far.</p> : (
            <>
              <p className="muted small">Main reason, as a share of {data.completed} completed interviews.</p>
              <ul className={s.bars}>
                {data.reasons.filter((r) => r.count > 0).map((r) => (
                  <li key={r.key}><span>{EXIT_REASON[r.key]}</span><Meter pct={r.pct || 0} tone="warn" label={`${EXIT_REASON[r.key]} ${pct(r.pct)}`} /><span>{pct(r.pct)}</span></li>
                ))}
              </ul>
              {data.reasons_any && (
                <details className={g.asTable}>
                  <summary>Main or second reason</summary>
                  <ul className={s.bars}>
                    {data.reasons_any.filter((r) => r.count > 0).map((r) => (
                      <li key={r.key}><span>{EXIT_REASON[r.key]}</span><Meter pct={r.pct || 0} tone="warn" label={`${EXIT_REASON[r.key]} ${pct(r.pct)}`} /><span>{pct(r.pct)}</span></li>
                    ))}
                  </ul>
                </details>
              )}
            </>
          )}
        </div>
        <div className="card">
          <h2 style={{ marginTop: 0 }}>Average ratings</h2>
          {!data.ratings ? <p className="muted">Shows once {k} or more interviews are completed in this period.</p> : (
            <>
              <ul className={s.bars}>
                {RATINGS.map((rt) => {
                  const v = data.ratings![rt.key];
                  return <li key={rt.key}><span>{rt.label}</span><Meter pct={v ? (v / 5) * 100 : 0} label={`${rt.label} ${fmt(v)} out of 5`} /><span>{fmt(v)}</span></li>;
                })}
              </ul>
              <p className="muted small">Out of 5. {pct(data.ratings.would_return_pct)} would come back, {pct(data.ratings.would_recommend_pct)} would recommend us.</p>
            </>
          )}
        </div>
      </div>

      <div className="card table-wrap">
        <h2 style={{ marginTop: 0 }}>Rating trend by quarter</h2>
        {data.trend.length === 0 ? <p className="muted">No completed interviews in this period yet.</p> : (
          <table>
            <thead><tr><th>Quarter</th>{RATINGS.map((rt) => <th key={rt.key} className="num">{rt.label}</th>)}<th className="num">Interviews</th></tr></thead>
            <tbody>
              {data.trend.map((t, i) => {
                const prev = data.trend.slice(0, i).reverse().find((p) => !p.hidden);
                return (
                  <tr key={t.key}>
                    <th scope="row">{t.label}</th>
                    {t.hidden ? <td className="muted" colSpan={RATINGS.length + 1}>{few} interviews, hidden</td> : (
                      <>
                        {RATINGS.map((rt) => {
                          const v = t[rt.key]; const p = prev ? prev[rt.key] : null;
                          const move = v != null && p != null ? Number(v) - Number(p) : 0;
                          return <td key={rt.key} className="num">{fmt(v)}{move >= 0.25 ? <span className={g.good} aria-label="up"> ↑</span> : move <= -0.25 ? <span className={g.bad} aria-label="down"> ↓</span> : null}</td>;
                        })}
                        <td className="num">{t.n}</td>
                      </>
                    )}
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
        {hiddenNote}
      </div>
    </div>
  );
}
