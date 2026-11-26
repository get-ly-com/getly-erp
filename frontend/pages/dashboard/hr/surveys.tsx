import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Meter, Pill, Stat, Tabs, confirmDelete, day, hasText, openRow, todayIso } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import s from '@/styles/surveys.module.css';

// Staff surveys: engagement and eNPS pulse surveys. HR managers build a survey (anonymous by default), choose who it
// is for, open it (the audience gets a bell alert), remind the people who have not answered, and read the results.
// Results never show for fewer than 5 answers, for the survey, a question, a department or a location.
// Everyone sees "Surveys for you" and answers on a screen that works on a phone.
export default function Surveys() {
  return <AppShell><SurveysApp /></AppShell>;
}

type Tone = 'good' | 'warn' | 'bad' | 'info' | 'muted';
type Kind = 'enps' | 'scale' | 'choice' | 'text';
type Enps = { hidden: boolean; answers: number; score?: number; promoters?: number; passives?: number; detractors?: number };
type SurveyRow = {
  id: string; series_id: string; round: number; title: string; intro: string | null; anonymous: boolean;
  audience: 'everyone' | 'department' | 'location'; department_id: string | null; location: string | null; audience_label: string;
  opens_on: string; closes_on: string; status: 'draft' | 'open' | 'closed'; state: State; repeat_weeks: number | null;
  questions: number; audience_count: number; responded: number; rate: number | null; enps: Enps;
  created_by: string | null; created_at: string; updated_at: string;
};
type State = 'draft' | 'scheduled' | 'open' | 'closed';
type ForMe = { id: string; title: string; intro: string | null; anonymous: boolean; closes_on: string; state: State; questions: number; responded: boolean };
type Department = { id: string; name: string; people: number };
type Location = { name: string; people: number };
type Person = { id: string; name: string; role: string; is_me: boolean; employee_id: string | null; department: string | null; location: string | null };
type QuestionDraft = { id?: string; kind: Kind; body: string; options: string[]; required: boolean };
type Overview = {
  role: 'admin' | 'staff'; k: number; today: string; for_me: ForMe[]; surveys: SurveyRow[];
  departments: Department[]; locations: Location[]; people: Person[]; template: QuestionDraft[];
  can: { manage: boolean; delete: boolean };
};
type Detail = SurveyRow & { question_list: QuestionDraft[]; locked: boolean; rounds: number };
type Dist = { value: number | string; count: number }[];
type QResult = {
  id: string; kind: Kind; body: string; hidden: boolean; answers?: number; average?: number | null; favourable?: number | null;
  distribution?: Dist | null; enps?: Enps | null;
};
type Group = { key: string; label: string; hidden: boolean; responses?: number; enps?: Enps; favourable?: number | null; questions?: { id: string; average: number | null }[] };
type TrendRow = { id: string; round: number; opens_on: string; closes_on: string; state: State; responded: number; rate: number | null; enps: Enps; favourable: number | null };
type Results = {
  survey: SurveyRow; k: number; responses: number; hidden: boolean; questions: QResult[];
  comments: { question_id: string; body: string; by: string | null }[];
  by_department: Group[]; by_location: Group[]; trend: TrendRow[] | null;
};
type TakeData = {
  id: string; title: string; intro: string | null; anonymous: boolean; opens_on: string; closes_on: string; state: State; responded: boolean;
  questions: (QuestionDraft & { id: string })[];
};

const TITLE = 'Staff surveys';
const LINE = 'Ask your people how it feels to work here, with eNPS and engagement pulse surveys. Answers are anonymous by default, and small groups are never shown.';
const KIND: Record<Kind, string> = { enps: 'eNPS, 0 to 10', scale: 'Agreement, 1 to 5', choice: 'Single choice', text: 'Free text' };
const STATE: Record<State, { label: string; tone: Tone }> = {
  draft: { label: 'Draft', tone: 'muted' }, scheduled: { label: 'Scheduled', tone: 'info' },
  open: { label: 'Open', tone: 'good' }, closed: { label: 'Closed', tone: 'muted' }
};
const AGREE = ['Strongly disagree', 'Disagree', 'Neutral', 'Agree', 'Strongly agree'];
const HIDDEN_TEXT = 'Not enough responses to show';
const enpsTone = (score: number): 'good' | 'warn' | 'bad' => (score >= 20 ? 'good' : score >= 0 ? 'warn' : 'bad');
const signed = (n: number) => (n > 0 ? `+${n}` : `${n}`);
const pct = (part: number, whole: number) => (whole > 0 ? Math.round((part / whole) * 100) : 0);
const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
const blankQuestion = (kind: Kind): QuestionDraft => ({
  kind, required: kind !== 'text', options: kind === 'choice' ? ['', ''] : [],
  body: kind === 'enps' ? 'How likely are you to recommend working here to a friend?' : ''
});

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

function SurveysApp() {
  const router = useRouter();
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'manage' | 'mine'>('manage');
  const [building, setBuilding] = useState<string | 'new' | null>(null);
  const [locations, setLocations] = useState(false);
  const [version, setVersion] = useState(0);

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('hr', 'survey_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const take = typeof router.query.take === 'string' ? router.query.take : null;
  const results = typeof router.query.results === 'string' ? router.query.results : null;
  const go = (query: Record<string, string>) => router.push({ pathname: '/dashboard/hr/surveys', query }, undefined, { shallow: true });
  const home = () => { go({}); load(); };

  if (!data) {
    return (
      <Page>
        {error
          ? <ErrorNotice title="Surveys didn’t load" message={error} onRetry={load} />
          : <div className="stack" role="status" aria-label="Loading surveys"><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></div>}
      </Page>
    );
  }

  if (take) return <Page><TakeSurvey id={take} onDone={home} /></Page>;
  if (results && data.can.manage) {
    return (
      <Page>
        <ResultsView key={`${results}-${version}`} id={results} k={data.k} onBack={home} onEdit={(id) => setBuilding(id)} onChanged={load} onOpenRound={(id) => go({ results: id })} />
        {building && <Builder id={building === 'new' ? null : building} data={data} onClose={() => setBuilding(null)}
          onSaved={(saved) => { setBuilding(null); load(); if (saved !== results) go({ results: saved }); else setVersion((v) => v + 1); }} />}
      </Page>
    );
  }

  const manager = data.can.manage;
  const shown = manager ? tab : 'mine';
  const openForMe = data.for_me.filter((f) => f.state === 'open' && !f.responded).length;
  const actions = manager ? (
    <>
      <button onClick={() => setLocations(true)}><Icon name="team" size={16} /> Work locations</button>
      <button className="primary always" onClick={() => setBuilding('new')}><Icon name="plus" size={16} /> New survey</button>
    </>
  ) : undefined;

  return (
    <Page actions={actions}>
      {manager && (
        <Tabs<'manage' | 'mine'> value={shown} onChange={setTab}
          options={[{ id: 'manage', label: `All surveys (${data.surveys.length})` }, { id: 'mine', label: `Surveys for you${openForMe ? ` (${openForMe})` : ''}` }]} />
      )}
      {shown === 'manage'
        ? <ManageList data={data} onNew={() => setBuilding('new')}
            onOpen={(r) => (r.status === 'draft' ? setBuilding(r.id) : go({ results: r.id }))} />
        : <ForMeList rows={data.for_me} onTake={(id) => go({ take: id })} />}

      {building && <Builder id={building === 'new' ? null : building} data={data} onClose={() => setBuilding(null)}
        onSaved={(id, opened) => { setBuilding(null); load(); if (opened) go({ results: id }); }} />}
      {manager && (
        <Drawer open={locations} width={680} onClose={() => setLocations(false)} title="Work locations"
          subtitle="Where each person works. Used to send a survey to one location and to break results down by location.">
          {locations && <LocationsEditor people={data.people} onChanged={load} />}
        </Drawer>
      )}
    </Page>
  );
}

// Managers: every survey ---------------------------------------------------------------------------------------------

type View = 'active' | 'draft' | 'closed' | 'all';

function ManageList({ data, onNew, onOpen }: { data: Overview; onNew: () => void; onOpen: (r: SurveyRow) => void }) {
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('all');
  const rows = data.surveys;
  const inView = (r: SurveyRow, v: View) => v === 'all' || (v === 'active' ? r.state === 'open' || r.state === 'scheduled' : v === 'draft' ? r.state === 'draft' : r.state === 'closed');
  const matching = rows.filter((r) => hasText(q, r.title, r.audience_label));
  const list = matching.filter((r) => inView(r, view));
  const count = (v: View) => matching.filter((r) => inView(r, v)).length;
  const open = rows.filter((r) => r.state === 'open');
  const avgRate = open.length ? Math.round(open.reduce((sum, r) => sum + (r.rate || 0), 0) / open.length) : null;
  const latest = rows.filter((r) => r.state !== 'draft' && !r.enps.hidden).sort((a, b) => b.opens_on.localeCompare(a.opens_on))[0];

  return (
    <>
      <div className="stats">
        <Stat label="Open now" value={open.length} note={open.length ? `${open.reduce((n, r) => n + r.responded, 0)} answers so far` : 'No survey is running'} />
        <Stat label="Response rate" value={avgRate === null ? '-' : `${avgRate}%`} tone={avgRate === null ? undefined : avgRate >= 70 ? 'good' : avgRate >= 40 ? 'warn' : 'bad'}
          note={avgRate === null ? 'Across open surveys' : 'Average across open surveys'} />
        <Stat label="Latest eNPS" value={latest ? signed(latest.enps.score!) : '-'} tone={latest ? enpsTone(latest.enps.score!) : undefined}
          note={latest ? latest.title : `Shows once ${data.k} people answer`} />
        <Stat label="Drafts" value={rows.filter((r) => r.state === 'draft').length} note="Not sent yet" />
      </div>

      <div className="card table-wrap">
        {rows.length === 0 ? (
          <EmptyState icon="analytics" title="No surveys yet"
            line="Start with the 11 standard engagement questions, including eNPS. Answers are anonymous by default."
            action={{ label: 'New survey', onClick: onNew }} />
        ) : (
          <>
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search surveys" value={view} onChange={setView} shown={list.length} noun="surveys"
              options={[{ value: 'active', label: `Open and scheduled (${count('active')})` }, { value: 'draft', label: `Drafts (${count('draft')})` },
                { value: 'closed', label: `Closed (${count('closed')})` }, { value: 'all', label: `All (${count('all')})` }]} />
            {list.length === 0 ? (
              <EmptyState compact icon="analytics" title="No surveys match" line="Try another search or filter."
                action={{ label: 'Show all', onClick: () => { setQ(''); setView('all'); } }} />
            ) : (
              <table>
                <thead><tr><th>Survey</th><th>Who it’s for</th><th>Dates</th><th>Answered</th><th>eNPS</th><th>Status</th></tr></thead>
                <tbody>
                  {list.map((r) => (
                    <tr key={r.id} {...openRow(() => onOpen(r))}>
                      <td className="wrap"><strong>{r.title}</strong>
                        <div className="muted small">
                          {r.anonymous ? 'Anonymous' : 'Named'}
                          {r.repeat_weeks ? `, pulse every ${plural(r.repeat_weeks, 'week')}, round ${r.round}` : ''}
                          {`, ${plural(r.questions, 'question')}`}
                        </div>
                      </td>
                      <td>{r.audience_label}<div className="muted small">{plural(r.audience_count, 'person', 'people')}</div></td>
                      <td>{day(r.opens_on)}<div className="muted small">to {day(r.closes_on)}</div></td>
                      <td style={{ minWidth: 120 }}>
                        {r.state === 'draft' ? <span className="muted">-</span> : (
                          <>
                            <span className="small">{r.responded} of {r.audience_count}{r.rate !== null ? ` (${r.rate}%)` : ''}</span>
                            <Meter pct={r.rate || 0} label={`${r.rate || 0}% answered`} />
                          </>
                        )}
                      </td>
                      <td>{r.state === 'draft' ? <span className="muted">-</span> : r.enps.hidden
                        ? <span className="muted small">{r.questions ? HIDDEN_TEXT : '-'}</span>
                        : <strong className={g[enpsTone(r.enps.score!)]}>{signed(r.enps.score!)}</strong>}</td>
                      <td><Pill tone={STATE[r.state].tone}>{STATE[r.state].label}</Pill></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </>
        )}
        <p className="muted small">Results for any group, question or survey with fewer than {data.k} answers are never shown. Nobody sees who has or hasn’t answered an anonymous survey.</p>
      </div>
    </>
  );
}

// Everyone: surveys for you ------------------------------------------------------------------------------------------

function ForMeList({ rows, onTake }: { rows: ForMe[]; onTake: (id: string) => void }) {
  if (rows.length === 0) {
    return (
      <div className="card">
        <EmptyState icon="analytics" tone="done" title="No surveys for you right now"
          line="When HR asks for your views, the survey shows up here and in your notifications." />
      </div>
    );
  }
  return (
    <div className={s.forMe}>
      {rows.map((f) => {
        const canTake = f.state === 'open' && !f.responded;
        return (
          <div key={f.id} className="card">
            <div className={s.qhead}>
              <strong>{f.title}</strong>
              {f.responded ? <Pill tone="good">Answered</Pill> : <Pill tone={STATE[f.state].tone}>{f.state === 'open' ? 'Waiting for you' : STATE[f.state].label}</Pill>}
            </div>
            {f.intro && <p className="muted small" style={{ margin: 0 }}>{f.intro}</p>}
            <p className="small" style={{ margin: 0 }}>
              {plural(f.questions, 'question')}, about {Math.max(1, Math.round(f.questions * 0.3))} min. {f.anonymous ? 'Anonymous.' : 'Your name is kept with your answers.'}
            </p>
            <p className="muted small" style={{ margin: 0 }}>{f.state === 'closed' ? `Closed ${day(f.closes_on)}` : `Open until ${day(f.closes_on)}`}</p>
            {canTake && <div><button className="primary always" onClick={() => onTake(f.id)}>Start survey</button></div>}
          </div>
        );
      })}
    </div>
  );
}

// Take a survey (phone friendly) -------------------------------------------------------------------------------------

type Answer = number | string;

function TakeSurvey({ id, onDone }: { id: string; onDone: () => void }) {
  const [data, setData] = useState<TakeData | null>(null);
  const [error, setError] = useState('');
  const [answers, setAnswers] = useState<Record<string, Answer>>({});
  const [missing, setMissing] = useState<string[]>([]);
  const [sent, setSent] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<TakeData>('hr', 'survey_take', { p_id: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  const back = <div><button className="small" onClick={onDone}>Back to surveys</button></div>;
  if (error) return <div className={s.take}>{back}<ErrorNotice message={error} onRetry={load} /></div>;
  if (!data) return <div className={s.take} role="status" aria-label="Loading survey"><SkeletonText lines={8} /></div>;

  if (sent || data.responded) {
    return (
      <div className={s.take}>
        <div className="card">
          <EmptyState icon="check" tone="done" title={sent ? 'Thank you' : 'You have already answered'}
            line={data.anonymous
              ? 'Your answers are anonymous. They are only ever shown combined with at least 4 other people.'
              : 'Thanks for taking part. HR will share what they hear and what happens next.'}
            action={{ label: 'Back to surveys', onClick: onDone }} />
        </div>
      </div>
    );
  }
  if (data.state !== 'open') {
    return (
      <div className={s.take}>
        <div className="card">
          <EmptyState icon="clock" title={data.state === 'scheduled' ? `Opens ${day(data.opens_on)}` : 'This survey has closed'}
            line={data.state === 'scheduled' ? 'Come back on the day it opens.' : `It closed on ${day(data.closes_on)}.`}
            action={{ label: 'Back to surveys', onClick: onDone }} />
        </div>
      </div>
    );
  }

  const isAnswered = (q: TakeData['questions'][number]) => answers[q.id!] !== undefined && String(answers[q.id!]).trim() !== '';
  const answeredCount = data.questions.filter(isAnswered).length;
  const set = (qid: string, v: Answer) => { setAnswers((now) => ({ ...now, [qid]: v })); setMissing((m) => m.filter((x) => x !== qid)); };

  const submit = (e: FormEvent) => {
    e.preventDefault();
    const gaps = data.questions.filter((q) => q.required && !isAnswered(q)).map((q) => q.id!);
    if (gaps.length) {
      setMissing(gaps);
      toast.error(`${plural(gaps.length, 'question')} still ${gaps.length === 1 ? 'needs' : 'need'} an answer`);
      document.getElementById(`q-${gaps[0]}`)?.scrollIntoView({ behavior: 'smooth', block: 'center' });
      return;
    }
    run(async () => {
      try {
        const clean: Record<string, Answer> = {};
        Object.entries(answers).forEach(([k, v]) => { if (String(v).trim() !== '') clean[k] = v; });
        await rpc('hr', 'survey_submit', { p_id: data.id, p_answers: clean });
        setSent(true);
        window.scrollTo({ top: 0, behavior: 'smooth' });
      } catch (err: any) { toast.error('Your answers weren’t sent', { detail: err.message }); }
    });
  };

  return (
    <form className={s.take} onSubmit={submit} noValidate>
      {back}
      <div>
        <h2 style={{ margin: '0 0 6px' }}>{data.title}</h2>
        {data.intro && <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{data.intro}</p>}
      </div>
      <div className={s.notice}>
        <Icon name="info" size={16} />
        <span>{data.anonymous
          ? 'This survey is anonymous. Your name is not stored with your answers, and results only show for groups of 5 or more.'
          : 'This survey is not anonymous. HR can see your name next to your answers.'} Open until {day(data.closes_on)}.</span>
      </div>

      {data.questions.map((q, i) => (
        <div key={q.id} id={`q-${q.id}`} className={`${s.tq} ${missing.includes(q.id!) ? s.tqMissing : ''}`}>
          <fieldset>
            <legend>{i + 1}. {q.body}{!q.required && <span className="muted small"> (optional)</span>}</legend>
            <QuestionInput q={q} value={answers[q.id!]} onChange={(v) => set(q.id!, v)} />
          </fieldset>
          {missing.includes(q.id!) && <span className={`small ${g.bad}`}>This one needs an answer</span>}
        </div>
      ))}

      <div className={s.progress}>
        <span className="small">{answeredCount} of {data.questions.length} answered</span>
        <button className="primary always" disabled={busy}>Send my answers</button>
      </div>
    </form>
  );
}

function QuestionInput({ q, value, onChange }: { q: QuestionDraft & { id?: string }; value: Answer | undefined; onChange: (v: Answer) => void }) {
  if (q.kind === 'enps') {
    return (
      <>
        <div className={s.enps} role="radiogroup" aria-label="0 is not at all likely, 10 is extremely likely">
          {Array.from({ length: 11 }, (_, n) => (
            <button key={n} type="button" role="radio" aria-checked={value === n} className={s.pick} onClick={() => onChange(n)}>{n}</button>
          ))}
        </div>
        <div className={s.ends}><span>0, not at all likely</span><span>10, extremely likely</span></div>
      </>
    );
  }
  if (q.kind === 'scale') {
    return (
      <div className={s.scale} role="radiogroup" aria-label="1 is strongly disagree, 5 is strongly agree">
        {AGREE.map((label, i) => (
          <button key={label} type="button" role="radio" aria-checked={value === i + 1} className={s.pick} onClick={() => onChange(i + 1)}>
            <strong>{i + 1}</strong><small>{label}</small>
          </button>
        ))}
      </div>
    );
  }
  if (q.kind === 'choice') {
    return (
      <div className={s.options}>
        {q.options.map((o) => (
          <label key={o} className={s.option}>
            <input type="radio" name={`q-${q.id}`} checked={value === o} onChange={() => onChange(o)} /> <span>{o}</span>
          </label>
        ))}
      </div>
    );
  }
  return (
    <label className="small">
      <span className="muted">{'Write as much or as little as you like. Avoid details that could identify you if you want to stay anonymous.'}</span>
      <textarea maxLength={4000} rows={4} value={(value as string) || ''} onChange={(e) => onChange(e.target.value)} />
    </label>
  );
}

// Results ------------------------------------------------------------------------------------------------------------

function ResultsView({ id, k, onBack, onEdit, onChanged, onOpenRound }: {
  id: string; k: number; onBack: () => void; onEdit: (id: string) => void; onChanged: () => void; onOpenRound: (id: string) => void;
}) {
  const [data, setData] = useState<Results | null>(null);
  const [error, setError] = useState('');
  const [by, setBy] = useState<'department' | 'location'>('department');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Results>('hr', 'survey_results', { p_id: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  const back = <div><button className="small" onClick={onBack}>Back to surveys</button></div>;
  if (error) return <div className="stack">{back}<ErrorNotice message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" role="status" aria-label="Loading results">{back}<SkeletonStats count={3} /><SkeletonText lines={8} /></div>;

  const sv = data.survey;
  const act = (work: () => Promise<unknown>, done: (r: any) => string) => run(async () => {
    try { const r = await work(); toast.success(done(r)); await load(); onChanged(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const remind = () => act(() => rpc('hr', 'survey_remind', { p_id: sv.id }),
    (r: { sent: number; pending: number }) => r.pending === 0 ? 'Everyone has answered' : r.sent ? `Reminder sent to ${plural(r.sent, 'person', 'people')}` : 'Everyone left was already reminded today');
  const setStatus = (status: string) => act(() => rpc('hr', 'survey_set_status', { p_id: sv.id, p_status: status }),
    (r: { alerted: number }) => status === 'open' ? (r.alerted ? `Survey open. ${plural(r.alerted, 'person', 'people')} alerted.` : 'Survey open') : 'Survey closed');
  const nextRound = () => run(async () => {
    try { const r = await rpc<{ id: string; round: number }>('hr', 'survey_next_round', { p_id: sv.id }); toast.success(`Round ${r.round} created as a draft`); onChanged(); onEdit(r.id); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const remove = () => {
    if (!confirmDelete(`"${sv.title}"${sv.round > 1 ? ` round ${sv.round}` : ''} and all of its answers`)) return;
    run(async () => {
      try { await rpc('hr', 'survey_delete', { p_id: sv.id }); toast.success('Survey deleted'); onBack(); }
      catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };

  const enpsQ = data.questions.find((q) => q.kind === 'enps' && !q.hidden);
  const scale = data.questions.filter((q) => q.kind === 'scale' && !q.hidden && q.favourable !== null && q.favourable !== undefined);
  const favourable = scale.length ? Math.round(scale.reduce((n, q) => n + (q.favourable || 0), 0) / scale.length) : null;
  const groups = by === 'department' ? data.by_department : data.by_location;
  const scaleQs = data.questions.filter((q) => q.kind === 'scale' || q.kind === 'enps');
  const trend = (data.trend || []).filter((t) => t.state !== 'draft');

  return (
    <div className="stack">
      {back}
      <div className="card">
        <div className={s.qhead}>
          <div>
            <h2 style={{ margin: 0 }}>{sv.title}{sv.round > 1 ? <span className="muted"> · round {sv.round}</span> : null}</h2>
            <p className="muted small" style={{ margin: '4px 0 0' }}>
              {sv.audience_label}, {day(sv.opens_on)} to {day(sv.closes_on)}. {sv.anonymous ? 'Anonymous.' : 'Named.'}
              {sv.repeat_weeks ? ` Pulse every ${plural(sv.repeat_weeks, 'week')}.` : ''}
            </p>
          </div>
          <Pill tone={STATE[sv.state].tone}>{STATE[sv.state].label}</Pill>
        </div>
        <div className={g.actions} style={{ marginTop: 'var(--s-3)' }}>
          {sv.state === 'open' && <button className="primary small always" disabled={busy} onClick={remind}><Icon name="bell" size={14} /> Send reminder</button>}
          {(sv.state === 'open' || sv.state === 'scheduled') && <button className="small" disabled={busy} onClick={() => setStatus('closed')}>Close survey</button>}
          {sv.state === 'closed' && sv.closes_on >= todayIso() && <button className="small" disabled={busy} onClick={() => setStatus('open')}>Reopen</button>}
          {sv.state === 'closed' && <button className="small" disabled={busy} onClick={nextRound}>Run it again</button>}
          <button className="small" disabled={busy} onClick={() => onEdit(sv.id)}>Edit</button>
          <button className="small danger" disabled={busy} onClick={remove}>Delete</button>
        </div>
      </div>

      <div className="stats">
        <Stat label="Answered" value={`${sv.responded} of ${sv.audience_count}`} note={sv.rate !== null ? `${sv.rate}% response rate` : 'Nobody in the audience yet'}
          tone={sv.rate === null ? undefined : sv.rate >= 70 ? 'good' : sv.rate >= 40 ? 'warn' : 'bad'} />
        <Stat label="eNPS" value={enpsQ?.enps && !enpsQ.enps.hidden ? signed(enpsQ.enps.score!) : '-'}
          tone={enpsQ?.enps && !enpsQ.enps.hidden ? enpsTone(enpsQ.enps.score!) : undefined}
          note={enpsQ?.enps && !enpsQ.enps.hidden ? `${enpsQ.enps.promoters} promoters, ${enpsQ.enps.passives} passives, ${enpsQ.enps.detractors} detractors` : data.hidden ? HIDDEN_TEXT : 'No eNPS question'} />
        <Stat label="Favourable" value={favourable === null ? '-' : `${favourable}%`} tone={favourable === null ? undefined : favourable >= 70 ? 'good' : favourable >= 50 ? 'warn' : 'bad'}
          note="Agree or strongly agree, across agreement questions" />
      </div>

      {data.hidden ? (
        <div className="card">
          <EmptyState icon="info" title={HIDDEN_TEXT}
            line={`Results appear once at least ${k} people have answered. ${data.responses === 0 ? 'Nobody has answered yet.' : `${plural(data.responses, 'person has', 'people have')} answered so far.`}`}
            action={sv.state === 'open' ? { label: 'Send reminder', onClick: remind } : undefined} />
        </div>
      ) : (
        <>
          <div className="card">
            <h2 style={{ marginTop: 0 }}>Questions</h2>
            {data.questions.map((q, i) => <QuestionResult key={q.id} q={q} n={i + 1} comments={data.comments.filter((c) => c.question_id === q.id)} k={k} />)}
          </div>

          <div className="card table-wrap">
            <div className={s.qhead}>
              <h2 style={{ margin: 0 }}>Breakdown</h2>
              <Tabs<'department' | 'location'> value={by} onChange={setBy} options={[{ id: 'department', label: 'By department' }, { id: 'location', label: 'By location' }]} />
            </div>
            {groups.length === 0 ? <p className="muted small">No answers yet.</p> : (
              <table>
                <thead>
                  <tr><th>{by === 'department' ? 'Department' : 'Location'}</th><th>Answers</th><th>eNPS</th><th>Favourable</th>
                    {scaleQs.map((q, i) => <th key={q.id} title={q.body}>Q{data.questions.indexOf(q) + 1 || i + 1}</th>)}</tr>
                </thead>
                <tbody>
                  {groups.map((grp) => grp.hidden ? (
                    <tr key={grp.key}><td>{grp.label}</td><td colSpan={3 + scaleQs.length} className="muted small">{HIDDEN_TEXT}</td></tr>
                  ) : (
                    <tr key={grp.key}>
                      <td>{grp.label}</td>
                      <td>{grp.responses}</td>
                      <td>{grp.enps && !grp.enps.hidden ? <strong className={g[enpsTone(grp.enps.score!)]}>{signed(grp.enps.score!)}</strong> : <span className="muted">-</span>}</td>
                      <td>{grp.favourable === null || grp.favourable === undefined ? <span className="muted">-</span> : `${grp.favourable}%`}</td>
                      {scaleQs.map((q) => {
                        const a = grp.questions?.find((x) => x.id === q.id)?.average;
                        return <td key={q.id}>{a === null || a === undefined ? <span className="muted">-</span> : a}</td>;
                      })}
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
            <p className="muted small">
              Groups with fewer than {k} answers are hidden. When hidden groups add up to fewer than {k}, the next smallest group is hidden too, so nobody can work them out from the total.
              {by === 'department' ? ' People in departments of fewer than 5 are counted under "small teams".' : ' Set where people work under Work locations.'}
            </p>
          </div>
        </>
      )}

      {trend.length > 1 && (
        <div className="card table-wrap">
          <h2 style={{ marginTop: 0 }}>Trend across rounds</h2>
          <table>
            <thead><tr><th>Round</th><th>Dates</th><th>Answered</th><th>eNPS</th><th>Favourable</th><th /></tr></thead>
            <tbody>
              {trend.map((t) => (
                <tr key={t.id} {...(t.id !== sv.id ? openRow(() => onOpenRound(t.id)) : {})}>
                  <td><strong>{t.round}</strong>{t.id === sv.id && <span className="muted small"> (this one)</span>}</td>
                  <td>{day(t.opens_on)} to {day(t.closes_on)}</td>
                  <td>{t.responded}{t.rate !== null ? ` (${t.rate}%)` : ''}</td>
                  <td>{t.enps.hidden ? <span className="muted small">{HIDDEN_TEXT}</span> : <strong className={g[enpsTone(t.enps.score!)]}>{signed(t.enps.score!)}</strong>}</td>
                  <td>{t.favourable === null ? <span className="muted">-</span> : `${t.favourable}%`}</td>
                  <td style={{ minWidth: 120 }}>{!t.enps.hidden && <Meter pct={(t.enps.score! + 100) / 2} tone={enpsTone(t.enps.score!)} label={`eNPS ${t.enps.score}`} />}</td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className="muted small">eNPS runs from -100 to +100: the share of promoters (9 or 10) minus the share of detractors (0 to 6).</p>
        </div>
      )}
    </div>
  );
}

function QuestionResult({ q, n, comments, k }: { q: QResult; n: number; comments: { body: string; by: string | null }[]; k: number }) {
  const head = (figure?: ReactNode) => (
    <div className={s.qhead}>
      <span><span className="muted small">{n}. {KIND[q.kind]}</span><br /><strong>{q.body}</strong></span>
      {figure}
    </div>
  );
  if (q.hidden) {
    return (
      <div className={s.qcard}>
        {head()}
        <div className={s.hiddenNote}><Icon name="info" size={14} /> {HIDDEN_TEXT}. Shows once {k} people answer this question.</div>
      </div>
    );
  }
  const dist = q.distribution || [];
  const total = q.answers || 0;
  if (q.kind === 'scale') {
    return (
      <div className={s.qcard}>
        {head(<span className={s.figure}>{q.average} <span className="muted small">of 5</span></span>)}
        <div className={s.dist} role="img" aria-label={dist.map((d) => `${AGREE[Number(d.value) - 1]} ${pct(d.count, total)}%`).join(', ')}>
          {dist.map((d) => <span key={d.value} className={s[`v${d.value}`]} style={{ width: `${pct(d.count, total)}%` }} />)}
        </div>
        <div className={s.legend}>
          {dist.map((d) => <span key={d.value}><i className={s[`v${d.value}`]} />{AGREE[Number(d.value) - 1]} {pct(d.count, total)}%</span>)}
        </div>
        <span className="muted small">{q.favourable}% favourable, {plural(total, 'answer')}</span>
      </div>
    );
  }
  if (q.kind === 'enps') {
    const max = Math.max(1, ...dist.map((d) => d.count));
    const e = q.enps;
    return (
      <div className={s.qcard}>
        {head(e && !e.hidden ? <span className={`${s.figure} ${g[enpsTone(e.score!)]}`}>eNPS {signed(e.score!)}</span> : undefined)}
        <div className={s.cols} role="img" aria-label={dist.map((d) => `${d.value}: ${d.count}`).join(', ')}>
          {dist.map((d) => {
            const v = Number(d.value);
            return (
              <div key={d.value} className={s.col}>
                <span className={v >= 9 ? s.good : v >= 7 ? s.mid : s.bad} style={{ height: `${(d.count / max) * 100}%` }} />
                <small>{v}</small>
              </div>
            );
          })}
        </div>
        {e && !e.hidden && (
          <div className={s.legend}>
            <span><i className={s.good} />Promoters {pct(e.promoters!, total)}%</span>
            <span><i className={s.mid} />Passives {pct(e.passives!, total)}%</span>
            <span><i className={s.bad} />Detractors {pct(e.detractors!, total)}%</span>
            <span>Average {q.average} of 10, {plural(total, 'answer')}</span>
          </div>
        )}
      </div>
    );
  }
  if (q.kind === 'choice') {
    return (
      <div className={s.qcard}>
        {head()}
        <div className={s.bars}>
          {dist.map((d) => (
            <div key={d.value} className={s.barRow}>
              <span className="small">{d.value}</span>
              <div className={s.track}><span style={{ width: `${pct(d.count, total)}%` }} /></div>
              <span>{pct(d.count, total)}% <span className="muted">({d.count})</span></span>
            </div>
          ))}
        </div>
        <span className="muted small">{plural(total, 'answer')}</span>
      </div>
    );
  }
  return (
    <div className={s.qcard}>
      {head(<span className="muted small">{plural(comments.length, 'comment')}</span>)}
      <ul className={s.comments}>
        {comments.map((c, i) => <li key={i}>{c.body}{c.by && <div className="muted small">{c.by}</div>}</li>)}
      </ul>
    </div>
  );
}

// Builder ------------------------------------------------------------------------------------------------------------

type Form = {
  title: string; intro: string; anonymous: boolean; audience: 'everyone' | 'department' | 'location'; department_id: string; location: string;
  opens_on: string; closes_on: string; pulse: boolean; repeat_weeks: number; questions: QuestionDraft[];
};

const addDays = (iso: string, days: number) => {
  const d = new Date(`${iso}T00:00:00`);
  d.setDate(d.getDate() + days);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

function Builder({ id, data, onClose, onSaved }: { id: string | null; data: Overview; onClose: () => void; onSaved: (id: string, opened: boolean) => void }) {
  const [detail, setDetail] = useState<Detail | null>(null);
  const [form, setForm] = useState<Form | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!id) {
      const today = todayIso();
      setForm({ title: '', intro: 'This takes about 3 minutes. Please be honest: your answers help us make this a better place to work.', anonymous: true,
        audience: 'everyone', department_id: '', location: '', opens_on: today, closes_on: addDays(today, 14), pulse: false, repeat_weeks: 4,
        questions: data.template.map((q) => ({ ...q, options: [...q.options] })) });
      return;
    }
    rpc<Detail>('hr', 'survey_get', { p_id: id }).then((d) => {
      setDetail(d);
      setForm({ title: d.title, intro: d.intro || '', anonymous: d.anonymous, audience: d.audience, department_id: d.department_id || '',
        location: d.location || '', opens_on: d.opens_on, closes_on: d.closes_on, pulse: !!d.repeat_weeks, repeat_weeks: d.repeat_weeks || 4,
        questions: d.question_list.map((q) => ({ ...q, options: [...(q.options || [])] })) });
    }).catch((err) => setError(err.message));
  }, [id, data.template]);

  const audienceSize = useMemo(() => {
    if (!form) return null;
    if (form.audience === 'everyone') return data.people.length;
    if (form.audience === 'department') return data.departments.find((d) => d.id === form.department_id)?.people ?? null;
    return data.locations.find((l) => l.name.toLowerCase() === form.location.trim().toLowerCase())?.people ?? null;
  }, [form, data]);

  const title = id ? 'Edit survey' : 'New survey';
  if (error && !form) return <Drawer open width={780} title={title} onClose={onClose}><ErrorNotice message={error} /></Drawer>;
  if (!form) return <Drawer open width={780} title={title} onClose={onClose}><SkeletonText lines={8} /></Drawer>;

  const locked = !!detail?.locked;
  const set = <K extends keyof Form>(key: K, value: Form[K]) => setForm((now) => (now ? { ...now, [key]: value } : now));
  const setQ = (i: number, patch: Partial<QuestionDraft>) => set('questions', form.questions.map((q, j) => (j === i ? { ...q, ...patch } : q)));
  const move = (i: number, by: number) => {
    const list = [...form.questions];
    const [item] = list.splice(i, 1);
    list.splice(i + by, 0, item);
    set('questions', list);
  };
  const isDraft = !detail || detail.status === 'draft';
  const tooSmall = audienceSize !== null && audienceSize < data.k;

  const save = (open: boolean) => (e?: FormEvent) => {
    e?.preventDefault();
    run(async () => {
      try {
        const saved = await rpc<{ id: string; warnings: string[] }>('hr', 'survey_save', {
          p_data: {
            id: detail?.id || null, title: form.title, intro: form.intro, anonymous: form.anonymous, audience: form.audience,
            department_id: form.audience === 'department' ? form.department_id : null, location: form.audience === 'location' ? form.location : null,
            opens_on: form.opens_on, closes_on: form.closes_on, repeat_weeks: form.pulse ? form.repeat_weeks : null,
            questions: form.questions.map((q) => ({ kind: q.kind, body: q.body, options: q.kind === 'choice' ? q.options : [], required: q.required }))
          }
        });
        if (open) {
          const r = await rpc<{ alerted: number; state: State }>('hr', 'survey_set_status', { p_id: saved.id, p_status: 'open' });
          toast.success(r.state === 'scheduled' ? `Scheduled to open ${day(form.opens_on)}` : `Survey open. ${plural(r.alerted, 'person', 'people')} alerted.`,
            saved.warnings.length ? { detail: saved.warnings.join(' ') } : undefined);
        } else {
          toast.success('Survey saved', saved.warnings.length ? { detail: saved.warnings.join(' ') } : undefined);
        }
        onSaved(saved.id, open);
      } catch (err: any) { setError(err.message); }
    });
  };

  const footer = (
    <div className="form-actions" style={{ width: '100%' }}>
      <button type="button" onClick={onClose}>Cancel</button>
      <button type="button" disabled={busy || !form.title.trim()} className={isDraft ? '' : 'primary'} onClick={() => save(false)()}>Save{isDraft ? ' draft' : ''}</button>
      {isDraft && <button type="button" className="primary always" disabled={busy || !form.title.trim() || form.questions.length === 0} onClick={() => save(true)()}>
        {form.opens_on > todayIso() ? 'Schedule' : 'Save and open'}</button>}
    </div>
  );

  return (
    <Drawer open width={780} title={title} subtitle={detail ? `${detail.title}${detail.round > 1 ? `, round ${detail.round}` : ''}` : 'Starts with the standard engagement questions'}
      onClose={onClose} footer={footer}>
      <form onSubmit={save(false)}>
        <div className={g.section}>
          <h4>About the survey</h4>
          <div className={g.fields}>
            <label>Title<input required maxLength={150} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="For example, Spring engagement survey" /></label>
            <label>Intro<textarea maxLength={2000} rows={3} value={form.intro} onChange={(e) => set('intro', e.target.value)} placeholder="Why you are asking and what you will do with the answers" /></label>
            <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
              <input type="checkbox" checked={form.anonymous} disabled={locked} onChange={(e) => set('anonymous', e.target.checked)} style={{ marginTop: 3 }} />
              <span>Anonymous<span className="muted small" style={{ display: 'block' }}>
                {form.anonymous ? 'No name or time is stored with answers. A separate list only records that someone has answered, so they can’t answer twice and reminders skip them.'
                  : 'Names are stored with answers and shown next to comments. People see this before they start.'}
                {locked ? ' This can’t change now that people have answered.' : ''}</span></span>
            </label>
          </div>
        </div>

        <div className={g.section}>
          <h4>Who it’s for</h4>
          <div className="form-grid">
            <label>Audience
              <select value={form.audience} disabled={locked} onChange={(e) => set('audience', e.target.value as Form['audience'])}>
                <option value="everyone">Everyone ({data.people.length})</option>
                <option value="department">One department</option>
                <option value="location">One location</option>
              </select>
            </label>
            {form.audience === 'department' && (
              <label>Department
                <select value={form.department_id} disabled={locked} onChange={(e) => set('department_id', e.target.value)}>
                  <option value="">Choose a department</option>
                  {data.departments.map((d) => <option key={d.id} value={d.id}>{d.name} ({d.people})</option>)}
                </select>
              </label>
            )}
            {form.audience === 'location' && (
              <label>Location
                <input list="survey-locations" maxLength={120} disabled={locked} value={form.location} onChange={(e) => set('location', e.target.value)} placeholder="For example, Leeds office" />
                <datalist id="survey-locations">{data.locations.map((l) => <option key={l.name} value={l.name}>{`${l.people} people`}</option>)}</datalist>
              </label>
            )}
          </div>
          {audienceSize !== null && (
            <p className={`small ${tooSmall ? g.warn : 'muted'}`} style={{ margin: 0 }}>
              {plural(audienceSize, 'person', 'people')} will get this survey.
              {tooSmall ? ` That is fewer than ${data.k}, so results will stay hidden.` : ''}
            </p>
          )}
          {form.audience === 'location' && data.locations.length === 0 && (
            <p className="muted small" style={{ margin: 0 }}>No work locations are set yet. Use Work locations on the surveys page first.</p>
          )}
        </div>

        <div className={g.section}>
          <h4>When</h4>
          <div className="form-grid">
            <label>Opens<input type="date" required value={form.opens_on} onChange={(e) => set('opens_on', e.target.value)} /></label>
            <label>Closes<input type="date" required min={form.opens_on} value={form.closes_on} onChange={(e) => set('closes_on', e.target.value)} /></label>
          </div>
          <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
            <input type="checkbox" checked={form.pulse} onChange={(e) => set('pulse', e.target.checked)} /> Repeat as a pulse survey
          </label>
          {form.pulse && (
            <label>Every how many weeks
              <input type="number" min={1} max={52} value={form.repeat_weeks} onChange={(e) => set('repeat_weeks', Number(e.target.value))} />
              <span className="muted small">After it closes, the next round opens {plural(form.repeat_weeks || 0, 'week')} after this one opened, with the same questions, and the audience gets an alert. Results show the trend across rounds.</span>
            </label>
          )}
        </div>

        <div className={g.section}>
          <h4>Questions<span className="muted small">{plural(form.questions.length, 'question')}</span></h4>
          {locked && <p className={`small ${g.warn}`} style={{ margin: 0 }}>People have already answered, so questions can’t be added, removed or changed. Wording fixes are not possible either, to keep results comparable.</p>}
          {form.questions.length === 0 && <p className="muted small" style={{ margin: 0 }}>No questions yet. Add some below, or use the standard set.</p>}
          {form.questions.map((q, i) => (
            <div key={i} className={s.qedit}>
              <div className={s.qeditHead}>
                <strong className="small">{i + 1}.</strong>
                <select aria-label="Question type" value={q.kind} disabled={locked}
                  onChange={(e) => setQ(i, { kind: e.target.value as Kind, options: e.target.value === 'choice' && q.options.length < 2 ? ['', ''] : q.options })}>
                  {(Object.keys(KIND) as Kind[]).map((kk) => <option key={kk} value={kk}>{KIND[kk]}</option>)}
                </select>
                <span className={s.grow} />
                <label className="small" style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                  <input type="checkbox" checked={q.required} disabled={locked} onChange={(e) => setQ(i, { required: e.target.checked })} /> Required
                </label>
                {!locked && (
                  <>
                    <button type="button" className="small" aria-label="Move up" disabled={i === 0} onClick={() => move(i, -1)}>Up</button>
                    <button type="button" className="small" aria-label="Move down" disabled={i === form.questions.length - 1} onClick={() => move(i, 1)}>Down</button>
                    <button type="button" className="small" aria-label="Remove question" onClick={() => set('questions', form.questions.filter((_, j) => j !== i))}><Icon name="x" size={14} /></button>
                  </>
                )}
              </div>
              <input aria-label="Question" maxLength={300} disabled={locked} value={q.body} onChange={(e) => setQ(i, { body: e.target.value })}
                placeholder={q.kind === 'scale' ? 'A statement people agree or disagree with, for example, I feel valued at work.' : 'Write the question'} />
              {q.kind === 'choice' && (
                <label className="small">Choices, one per line
                  <textarea rows={Math.max(3, q.options.length)} disabled={locked} value={q.options.join('\n')}
                    onChange={(e) => setQ(i, { options: e.target.value.split('\n').slice(0, 12) })} />
                </label>
              )}
              {q.kind === 'enps' && <span className="muted small">People pick 0 to 10. eNPS is the share of 9s and 10s minus the share of 0 to 6.</span>}
              {q.kind === 'text' && <span className="muted small">Comments show only once {data.k} people have written one, and never with a name on anonymous surveys.</span>}
            </div>
          ))}
          {!locked && (
            <div className={s.addRow}>
              {(Object.keys(KIND) as Kind[]).map((kk) => (
                <button key={kk} type="button" className="small" onClick={() => set('questions', [...form.questions, blankQuestion(kk)])}><Icon name="plus" size={14} /> {KIND[kk]}</button>
              ))}
              <button type="button" className="small" onClick={() => set('questions', [...form.questions, ...data.template.map((q) => ({ ...q, options: [...q.options] }))])}>
                Add the {data.template.length} standard questions</button>
            </div>
          )}
        </div>
        {error && <ErrorNotice message={error} />}
      </form>
    </Drawer>
  );
}

// Work locations -----------------------------------------------------------------------------------------------------

function LocationsEditor({ people, onChanged }: { people: Person[]; onChanged: () => void }) {
  const [values, setValues] = useState<Record<string, string>>(() => Object.fromEntries(people.map((p) => [p.id, p.location || ''])));
  const [q, setQ] = useState('');
  const { busy, run } = useSubmit();
  const known = Array.from(new Set(people.map((p) => p.location).filter(Boolean))) as string[];
  const shown = people.filter((p) => hasText(q, p.name, p.department, values[p.id]));

  const save = (p: Person) => run(async () => {
    try {
      await rpc('hr', 'survey_set_location', { p_employee: p.employee_id, p_location: values[p.id] });
      toast.success(values[p.id].trim() ? `${p.name} works at ${values[p.id].trim()}` : `Location cleared for ${p.name}`);
      onChanged();
    } catch (err: any) { toast.error('Couldn’t save it', { detail: err.message }); }
  });

  return (
    <div className={g.fields}>
      <input type="search" aria-label="Search people" placeholder="Search people" value={q} onChange={(e) => setQ(e.target.value)} />
      <datalist id="survey-known-locations">{known.map((l) => <option key={l} value={l} />)}</datalist>
      <ul className={g.list}>
        {shown.map((p) => (
          <li key={p.id}>
            <div className={g.grow}>
              <strong className="small">{p.name}{p.is_me ? ' (you)' : ''}</strong>
              <span className="muted small">{p.department || 'No department'}</span>
            </div>
            {p.employee_id ? (
              <form style={{ display: 'flex', gap: 6, alignItems: 'center' }} onSubmit={(e) => { e.preventDefault(); save(p); }}>
                <input list="survey-known-locations" aria-label={`Work location for ${p.name}`} maxLength={120} style={{ width: 180 }}
                  value={values[p.id]} onChange={(e) => setValues((v) => ({ ...v, [p.id]: e.target.value }))} placeholder="Location" />
                <button className="small" disabled={busy || (values[p.id] || '') === (p.location || '')}>Save</button>
              </form>
            ) : <span className="muted small">No HR record yet</span>}
          </li>
        ))}
      </ul>
      <p className="muted small" style={{ margin: 0 }}>A location with fewer than 5 people is never stored on an anonymous answer, so it can’t be shown in results.</p>
    </div>
  );
}
