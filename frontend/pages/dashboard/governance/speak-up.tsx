import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { SkeletonText } from '@/components/Skeleton';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, Loading, Person, PersonSelect, Pill, Stat, Tabs, confirmDelete, day, daysFrom, dueText, useRpc, when, openRow, ListFilter, hasText } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function SpeakUp() {
  return <AppShell><SpeakUpApp /></AppShell>;
}

type Msg = { id: string; from_me: boolean; body: string; on: string };
type Mine = {
  id: string; reference: string; category: string; what_happened: string; happened_when: string; happened_where: string;
  anonymous: boolean; status: 'received' | 'investigating' | 'closed'; received_on: string; acknowledged_on: string | null;
  closed_on: string | null; messages: Msg[];
};
type Case = {
  id: string; reference: string; category: string; summary: string; anonymous: boolean; reporter: string | null; status: string;
  received_on: string; acknowledged_on: string | null; feedback_on: string | null; closed_on: string | null;
  ack_due: string; feedback_due: string; last_from_reporter: string | null;
};
type Handler = { id: string; name: string; added_at: string };
type Data = { mine: Mine[]; cases: Case[] | null; handlers: Handler[]; people: Person[]; can_handle: boolean; can_manage: boolean };
type Detail = {
  id: string; reference: string; category: string; what_happened: string; happened_when: string; happened_where: string;
  people_involved: string; involved: { id: string; name: string }[]; anonymous: boolean; can_reach_reporter: boolean;
  reporter: string | null; status: string; received_on: string; acknowledged_on: string | null; feedback_on: string | null;
  closed_on: string | null; ack_due: string; feedback_due: string; can_delete: boolean;
  messages: { id: string; kind: string; body: string; to_reporter: boolean; by: string | null; at: string }[];
};
type Filed = { id: string | null; reference: string; code: string | null };

const CATEGORY: Record<string, string> = {
  fraud: 'Fraud', bribery: 'Bribery or corruption', harassment: 'Harassment or bullying', safety: 'Health and safety',
  data: 'Data or privacy', discrimination: 'Discrimination', other: 'Something else'
};
const STATUS: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  received: { label: 'Received', tone: 'info' },
  investigating: { label: 'Investigating', tone: 'warn' },
  closed_substantiated: { label: 'Closed, substantiated', tone: 'good' },
  closed_unsubstantiated: { label: 'Closed, not substantiated', tone: 'muted' },
  closed_no_action: { label: 'Closed, no action', tone: 'muted' },
  closed: { label: 'Closed', tone: 'muted' }
};
const MINE_STATUS: Record<string, string> = {
  received: 'Received. A case handler will acknowledge it within 7 days.',
  investigating: 'A case handler is looking into it.',
  closed: 'This case is closed.'
};
const ACK_TEXT = 'Thank you for speaking up. We have received your report and a case handler will look into it. We will update you here within 3 months.';
const isOpen = (c: { status: string }) => !c.status.startsWith('closed');
const ackLate = (c: Case | Detail) => !c.acknowledged_on && (daysFrom(c.ack_due) ?? 0) < 0;
const feedbackLate = (c: Case | Detail) => isOpen(c) && !c.feedback_on && (daysFrom(c.feedback_due) ?? 0) < 0;
type View = 'open' | 'late' | 'closed' | 'all';
type Tab = 'cases' | 'mine' | 'handlers';
const TITLE = 'Speak-up reports';
const LINE = 'Raise a concern about fraud, bribery, harassment, safety, data or discrimination. You can stay anonymous. Only case handlers read reports, and never anyone named in one.';

function Due({ due, done }: { due: string; done: string | null }) {
  if (done) return <span className="muted small">Done {day(done)}</span>;
  const d = daysFrom(due) ?? 0;
  return <><span>{day(due)}</span><div><Pill tone={d < 0 ? 'bad' : d <= 3 ? 'warn' : 'muted'}>{dueText(due)}</Pill></div></>;
}

function SpeakUpApp() {
  const router = useRouter();
  const { data, error, reload } = useRpc<Data>('speakup');
  const [tab, setTab] = useState<Tab | null>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const [filing, setFiling] = useState(false);
  const [filed, setFiled] = useState<Filed | null>(null);
  const [checking, setChecking] = useState(false);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('open');

  useEffect(() => {
    if (typeof router.query.case === 'string') { setOpenId(router.query.case); setTab('cases'); }
  }, [router.query.case]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const cases = data.cases || [];
  const current = data.can_handle ? cases.find((c) => c.id === openId) || null : null;
  const shownTab: Tab = tab || (data.can_handle ? 'cases' : 'mine');
  const tabs: { id: Tab; label: string }[] = data.can_handle
    ? [{ id: 'cases', label: `Cases (${cases.filter(isOpen).length} open)` }, { id: 'mine', label: `My reports (${data.mine.length})` }, { id: 'handlers', label: 'Case handlers' }]
    : [{ id: 'mine', label: `My reports (${data.mine.length})` }, { id: 'handlers', label: 'Who reads reports' }];

  return (
    <GovPage title={TITLE} line={LINE} actions={<>
      <button onClick={() => setChecking(true)}>Check an anonymous report</button>
      <button className="primary" onClick={() => setFiling(true)}>Make a report</button>
    </>}>
      <Tabs<Tab> value={shownTab} options={tabs} onChange={setTab} />

      {shownTab === 'cases' && data.can_handle && (
        <CasesList cases={cases} q={q} setQ={setQ} view={view} setView={setView} onOpen={setOpenId} />
      )}
      {shownTab === 'mine' && <MyReports mine={data.mine} onFile={() => setFiling(true)} onChanged={reload} />}
      {shownTab === 'handlers' && <Handlers data={data} onChanged={reload} />}

      <Drawer open={!!current} title={current ? `${current.reference} · ${CATEGORY[current.category]}` : ''}
        subtitle={current ? `Received ${day(current.received_on)} · ${current.anonymous ? 'Anonymous' : `From ${current.reporter || 'a former team member'}`}` : ''} width={680}
        onClose={() => { setOpenId(null); if (router.query.case) router.replace('/dashboard/governance/speak-up', undefined, { shallow: true }); }}>
        {current && <CaseDetail id={current.id} people={data.people} onChanged={reload} onDeleted={() => { setOpenId(null); reload(); }} />}
      </Drawer>

      {filing && <FileForm people={data.people} onClose={() => setFiling(false)} onFiled={(f) => { setFiling(false); setFiled(f); reload(); if (!f.code) setTab('mine'); }} />}
      {filed && <FiledModal filed={filed} onClose={() => setFiled(null)} />}
      {checking && <CheckModal onClose={() => setChecking(false)} />}
    </GovPage>
  );
}

function CasesList({ cases, q, setQ, view, setView, onOpen }: {
  cases: Case[]; q: string; setQ: (v: string) => void; view: View; setView: (v: View) => void; onOpen: (id: string) => void;
}) {
  const open = cases.filter(isOpen);
  const lateAck = cases.filter(ackLate);
  const lateFb = cases.filter(feedbackLate);
  const late = (c: Case) => ackLate(c) || feedbackLate(c);
  const matching = cases.filter((c) => hasText(q, c.reference, CATEGORY[c.category], c.summary, c.reporter));
  const inView = (c: Case, v: View) => v === 'all' || (v === 'open' ? isOpen(c) : v === 'late' ? late(c) : !isOpen(c));
  const shown = matching.filter((c) => inView(c, view));
  const viewCount = (v: View) => matching.filter((c) => inView(c, v)).length;
  return (
    <>
      <div className="stats">
        <Stat label="Open cases" value={open.length} note={`${cases.length} in total`} />
        <Stat label="To acknowledge" value={cases.filter((c) => !c.acknowledged_on).length} tone={lateAck.length ? 'bad' : undefined} note={lateAck.length ? `${lateAck.length} past the 7 days` : 'Within 7 days of receipt'} />
        <Stat label="Feedback overdue" value={lateFb.length} tone={lateFb.length ? 'bad' : 'good'} note="Feedback is due within 3 months" />
        <Stat label="Closed" value={cases.length - open.length} note={`${cases.filter((c) => c.status === 'closed_substantiated').length} substantiated`} />
      </div>
      <div className="card table-wrap">
        {cases.length === 0 ? (
          <EmptyState icon="check" title="No reports to handle" line="New reports show here. You never see a report that names you." />
        ) : (
          <>
          <ListFilter<View> q={q} onQ={setQ} placeholder="Search by reference, category or text" value={view} onChange={setView} shown={shown.length} noun="cases"
            options={[{ value: 'open', label: `Open (${viewCount('open')})` }, { value: 'late', label: `Overdue (${viewCount('late')})` }, { value: 'closed', label: `Closed (${viewCount('closed')})` }, { value: 'all', label: `All (${viewCount('all')})` }]} />
          {shown.length === 0 ? <EmptyState compact tone={view === 'late' && !q ? 'done' : 'plain'} icon="check" title={view === 'late' && !q ? 'Nothing is overdue' : 'No cases match'} line="Try another search or filter." action={{ label: 'Show all', onClick: () => { setQ(''); setView('all'); } }} /> : (
          <table>
            <thead><tr><th>Case</th><th>Received</th><th>Acknowledge by</th><th>Feedback by</th><th>Status</th></tr></thead>
            <tbody>
              {shown.map((c) => (
                <tr key={c.id} {...openRow(() => onOpen(c.id))}>
                  <td className="wrap"><strong>{c.reference}</strong> <span className="muted small">{CATEGORY[c.category]}</span>
                    <div className="muted small">{c.summary}</div>
                    <div className="muted small">{c.anonymous ? 'Anonymous' : c.reporter}{c.last_from_reporter ? ` · reporter wrote ${day(c.last_from_reporter)}` : ''}</div></td>
                  <td>{day(c.received_on)}</td>
                  <td><Due due={c.ack_due} done={c.acknowledged_on} /></td>
                  <td>{isOpen(c) || c.feedback_on ? <Due due={c.feedback_due} done={c.feedback_on} /> : <span className="muted small">Closed {day(c.closed_on)}</span>}</td>
                  <td><Pill tone={STATUS[c.status].tone}>{STATUS[c.status].label}</Pill></td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
          </>
        )}
      </div>
    </>
  );
}

function CaseDetail({ id, people, onChanged, onDeleted }: { id: string; people: Person[]; onChanged: () => void; onDeleted: () => void }) {
  const { data, error, reload } = useRpc<Detail>('speakup_case', { p_case: id }, [id]);
  const [ack, setAck] = useState(ACK_TEXT);
  const [msg, setMsg] = useState('');
  const [toReporter, setToReporter] = useState(true);
  const [status, setStatus] = useState('');
  const [note, setNote] = useState('');
  const [reply, setReply] = useState('');
  const [named, setNamed] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { if (data) { setStatus(data.status); setToReporter(data.can_reach_reporter); } }, [data?.id, data?.status, data?.can_reach_reporter]); // eslint-disable-line react-hooks/exhaustive-deps
  const refresh = () => { reload(); onChanged(); };

  if (error) return <ErrorNotice message={error} />;
  if (!data) return <div role="status" aria-label="Loading"><SkeletonText lines={6} /></div>;
  const closing = status.startsWith('closed');

  const doAck = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'speakup_acknowledge', { p_case: id, p_body: ack }); toast.success('Acknowledged', { detail: 'The reporter can see your message.' }); refresh(); }
      catch (err: any) { toast.error('Couldn’t acknowledge it', { detail: err.message }); }
    });
  };
  const send = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'speakup_message', { p_case: id, p_body: msg, p_to_reporter: toReporter });
        toast.success(toReporter ? 'Reply sent to the reporter' : 'Private note added');
        setMsg(''); refresh();
      } catch (err: any) { toast.error('Couldn’t send it', { detail: err.message }); }
    });
  };
  const saveStatus = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'speakup_set_status', { p_case: id, p_status: status, p_note: note, p_reply: reply || null });
        toast.success(`Marked ${STATUS[status].label.toLowerCase()}`);
        setNote(''); setReply(''); refresh();
      } catch (err: any) { toast.error('Couldn’t change the status', { detail: err.message }); }
    });
  };
  const addNamed = async () => {
    const who = people.find((p) => p.id === named);
    if (!who) return;
    if (!(await confirmDialog(`Name ${who.name} in this case? They will never be able to see it${who.is_me ? ', and that includes you' : ''}. Names can’t be removed.`))) return;
    run(async () => {
      try { await rpc('grc', 'speakup_add_involved', { p_case: id, p_users: [named] }); toast.success(`${who.name} is named in the case`); setNamed(''); if (who.is_me) onDeleted(); else refresh(); }
      catch (err: any) { toast.error('Couldn’t add them', { detail: err.message }); }
    });
  };
  const remove = () => {
    if (!confirmDelete(`case ${data.reference} and all its messages`)) return;
    run(async () => {
      try { await rpc('grc', 'speakup_delete', { p_case: id }); toast.success('Case deleted'); onDeleted(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };
  const notNamed = people.filter((p) => !data.involved.some((i) => i.id === p.id));

  return (
    <div>
      <div className={g.section}>
        <h4>What happened<Pill tone={STATUS[data.status].tone}>{STATUS[data.status].label}</Pill></h4>
        <p style={{ whiteSpace: 'pre-wrap', margin: 0 }}>{data.what_happened}</p>
        <div className="muted small">
          {data.happened_when && <div>When: {data.happened_when}</div>}
          {data.happened_where && <div>Where: {data.happened_where}</div>}
          {data.people_involved && <div>People involved: {data.people_involved}</div>}
          {data.involved.length > 0 && <div>Named on the team: {data.involved.map((i) => i.name).join(', ')}. They can’t see this case.</div>}
          <div>Reporter: {data.anonymous ? (data.can_reach_reporter ? 'Anonymous. They read replies with their private code.' : 'Anonymous') : data.reporter || 'A former team member'}</div>
        </div>
      </div>

      <div className={g.section}>
        <h4>Deadlines<span className="muted small">EU Whistleblowing Directive</span></h4>
        <ul className={g.list}>
          <li><div className={g.grow}><strong>Acknowledge receipt</strong><span className="muted small">Within 7 days, by {day(data.ack_due)}</span></div>
            {data.acknowledged_on ? <Pill tone="good">Done {day(data.acknowledged_on)}</Pill> : <Pill tone={ackLate(data) ? 'bad' : 'warn'}>{dueText(data.ack_due)}</Pill>}</li>
          <li><div className={g.grow}><strong>Give feedback</strong><span className="muted small">Within 3 months of acknowledging, by {day(data.feedback_due)}</span></div>
            {data.feedback_on ? <Pill tone="good">Done {day(data.feedback_on)}</Pill> : !isOpen(data) ? <Pill tone="muted">Closed</Pill> : <Pill tone={feedbackLate(data) ? 'bad' : 'muted'}>{dueText(data.feedback_due)}</Pill>}</li>
        </ul>
        {!data.can_reach_reporter && <span className="muted small">This reporter chose not to keep a code, so they can’t read replies. Record what you did in private notes.</span>}
      </div>

      {!data.acknowledged_on && data.can_reach_reporter && (
        <div className={g.section}>
          <h4>Acknowledge receipt</h4>
          <form onSubmit={doAck} className={g.fields}>
            <label>Message to the reporter<textarea maxLength={10000} value={ack} onChange={(e) => setAck(e.target.value)} required /></label>
            <div className="form-actions"><button className="primary" disabled={busy || !ack.trim()}>Acknowledge</button></div>
          </form>
        </div>
      )}

      <div className={g.section}>
        <h4>Reply or note</h4>
        <form onSubmit={send} className={g.fields}>
          {data.can_reach_reporter && (
            <label className={g.check}><input type="checkbox" checked={toReporter} onChange={(e) => setToReporter(e.target.checked)} /> Send to the reporter (untick for a private note only handlers see)</label>
          )}
          <textarea aria-label={toReporter && data.can_reach_reporter ? 'Reply to the reporter' : 'Private note'} maxLength={10000} value={msg} onChange={(e) => setMsg(e.target.value)}
            placeholder={toReporter && data.can_reach_reporter ? 'What you are doing about it, or a question for them' : 'Only case handlers see this'} />
          <div className="form-actions"><button className="primary" disabled={busy || !msg.trim()}>{toReporter && data.can_reach_reporter ? 'Send reply' : 'Add note'}</button></div>
        </form>
      </div>

      <div className={g.section}>
        <h4>Status</h4>
        <form onSubmit={saveStatus} className={g.fields}>
          <label>Change to<select value={status} onChange={(e) => setStatus(e.target.value)}>
            {Object.entries(STATUS).filter(([k]) => k !== 'closed').map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}
          </select></label>
          <label>{closing ? 'Why you are closing it (required, private)' : 'Note (optional, private)'}<textarea maxLength={10000} value={note} onChange={(e) => setNote(e.target.value)} required={closing} /></label>
          {closing && data.can_reach_reporter && <label>Message to the reporter (optional, counts as feedback)<textarea maxLength={10000} value={reply} onChange={(e) => setReply(e.target.value)} placeholder="Thank them and say what happened, as far as you can" /></label>}
          <div className="form-actions"><button className="primary" disabled={busy || status === data.status}>Save status</button></div>
        </form>
      </div>

      <div className={g.section}>
        <h4>Name someone in the case</h4>
        <div className={g.actions}>
          <div style={{ flex: 1 }}><PersonSelect people={notNamed} value={named} onChange={setNamed} label="Person" /></div>
          <button className="small" disabled={busy || !named} onClick={addNamed}>Name them</button>
        </div>
        <span className="muted small">Anyone named loses access to this case straight away, even if they are a handler or an admin.</span>
      </div>

      <div className={g.section}>
        <h4>History</h4>
        {data.messages.length === 0 ? <p className="muted small">Nothing yet.</p> : (
          <ul className={g.list}>
            {data.messages.map((m) => (
              <li key={m.id}>
                <div className={g.grow}>
                  <span style={{ whiteSpace: 'pre-wrap' }}>{m.body}</span>
                  <span className="muted small">
                    {m.kind === 'reporter' ? 'From the reporter' : m.kind === 'note' ? `Private note by ${m.by || 'a handler'}` : m.kind === 'ack' ? `Acknowledged by ${m.by || 'a handler'}` : m.kind === 'reply' ? `Reply by ${m.by || 'a handler'}` : `${m.by || 'A handler'}`}
                    , {m.kind === 'reporter' && data.anonymous ? day(m.at) : when(m.at)}
                  </span>
                </div>
                {m.kind === 'reporter' ? <Pill tone="info">Reporter</Pill> : m.to_reporter ? <Pill tone="good">Sent</Pill> : m.kind === 'note' ? <Pill tone="muted">Private</Pill> : null}
              </li>
            ))}
          </ul>
        )}
      </div>

      {data.can_delete && (
        <div className="form-actions"><button className="danger" disabled={busy} onClick={remove}>Delete case</button></div>
      )}
    </div>
  );
}

function Thread({ messages, anonymous }: { messages: Msg[]; anonymous: boolean }) {
  if (messages.length === 0) return <p className="muted small">No replies yet.</p>;
  return (
    <ul className={g.list}>
      {messages.map((m) => (
        <li key={m.id}><div className={g.grow}><span style={{ whiteSpace: 'pre-wrap' }}>{m.body}</span>
          <span className="muted small">{m.from_me ? (anonymous ? 'From you' : 'You') : 'Case handler'}, {day(m.on)}</span></div></li>
      ))}
    </ul>
  );
}

function FollowUp({ onSend }: { onSend: (body: string) => Promise<void> }) {
  const [body, setBody] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await onSend(body); toast.success('Sent to the case handlers'); setBody(''); } catch (err: any) { toast.error('Couldn’t send it', { detail: err.message }); }
    });
  };
  return (
    <form onSubmit={submit} className={g.fields}>
      <textarea aria-label="Add information" maxLength={10000} value={body} onChange={(e) => setBody(e.target.value)} placeholder="Add information or answer a question" />
      <div className="form-actions"><button className="small" disabled={busy || !body.trim()}>Send</button></div>
    </form>
  );
}

function ReportCard({ r, onSend }: { r: Mine; onSend: (body: string) => Promise<void> }) {
  return (
    <section className="card">
      <div className={g.section}>
        <h4>{r.reference} · {CATEGORY[r.category]}<Pill tone={STATUS[r.status].tone}>{STATUS[r.status].label}</Pill></h4>
        <span className="muted small">Sent {day(r.received_on)}{r.acknowledged_on ? ` · acknowledged ${day(r.acknowledged_on)}` : ''}{r.closed_on ? ` · closed ${day(r.closed_on)}` : ''}. {r.status === 'received' && r.acknowledged_on ? 'A case handler will look into it and update you within 3 months.' : MINE_STATUS[r.status]}</span>
        <p className="small" style={{ whiteSpace: 'pre-wrap' }}>{r.what_happened}</p>
      </div>
      <div className={g.section}>
        <h4>Replies</h4>
        <Thread messages={r.messages} anonymous={r.anonymous} />
        <FollowUp onSend={onSend} />
      </div>
    </section>
  );
}

function MyReports({ mine, onFile, onChanged }: { mine: Mine[]; onFile: () => void; onChanged: () => void }) {
  if (mine.length === 0) {
    return (
      <div className="card">
        <EmptyState icon="docs" title="You haven’t made a report" line="Reports you make with your name show here with their status and replies. Anonymous reports don’t: check them with your reference and code."
          action={{ label: 'Make a report', onClick: onFile }} />
      </div>
    );
  }
  return (
    <div className="stack">
      {mine.map((r) => (
        <ReportCard key={r.id} r={r} onSend={async (body) => { await rpc('grc', 'speakup_follow_up', { p_case: r.id, p_reference: null, p_code: null, p_body: body }); onChanged(); }} />
      ))}
    </div>
  );
}

function Handlers({ data, onChanged }: { data: Data; onChanged: () => void }) {
  const [pick, setPick] = useState('');
  const { busy, run } = useSubmit();
  const set = (user: string, on: boolean, name: string) => run(async () => {
    try {
      await rpc('grc', 'speakup_set_handler', { p_user: user, p_on: on });
      toast.success(on ? `${name} is a case handler` : `${name} is no longer a case handler`);
      setPick(''); onChanged();
    } catch (err: any) { toast.error('Couldn’t change handlers', { detail: err.message }); }
  });
  const admins = data.people.filter((p) => p.role === 'owner' || p.role === 'admin');
  const choices = data.people.filter((p) => !data.handlers.some((h) => h.id === p.id) && p.role !== 'owner' && p.role !== 'admin');
  return (
    <div className="card">
      <div className={g.section}>
        <h4>Who reads reports</h4>
        <p className="muted small" style={{ margin: 0 }}>Owners and admins, plus the case handlers below. Anyone named in a report never sees it, and handlers never see who sent an anonymous report.</p>
        <ul className={g.list}>
          {admins.map((p) => <li key={p.id}><div className={g.grow}><strong>{p.name}{p.is_me ? ' (you)' : ''}</strong><span className="muted small">{p.role === 'owner' ? 'Owner' : 'Admin'}</span></div></li>)}
          {data.handlers.map((h) => (
            <li key={h.id}>
              <div className={g.grow}><strong>{h.name}</strong><span className="muted small">Case handler since {day(h.added_at)}</span></div>
              {data.can_manage && <button className="small" disabled={busy} onClick={() => set(h.id, false, h.name)}>Remove</button>}
            </li>
          ))}
        </ul>
      </div>
      {data.can_manage && (
        <div className={g.section}>
          <h4>Add a case handler</h4>
          <div className={g.actions}>
            <div style={{ flex: 1 }}><PersonSelect people={choices} value={pick} onChange={setPick} label="Person" /></div>
            <button className="small primary" disabled={busy || !pick} onClick={() => set(pick, true, choices.find((p) => p.id === pick)?.name || 'They')}>Add</button>
          </div>
          <span className="muted small">Pick at least two people, so there is always someone who can handle a report that names one of them.</span>
        </div>
      )}
    </div>
  );
}

function FileForm({ people, onClose, onFiled }: { people: Person[]; onClose: () => void; onFiled: (f: Filed) => void }) {
  const [form, setForm] = useState({ category: 'fraud', what_happened: '', happened_when: '', happened_where: '', people_involved: '', anonymous: false });
  const [named, setNamed] = useState<string[]>([]);
  const [pick, setPick] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string | boolean) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const f = await rpc<Filed>('grc', 'speakup_file', { p_data: { ...form, involved_users: named } });
        toast.success(`Report ${f.reference} sent`, { detail: 'A case handler will acknowledge it within 7 days.' });
        onFiled(f);
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Make a report" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>What is it about<select value={form.category} onChange={(e) => set('category', e.target.value)}>{Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>When<input maxLength={200} value={form.happened_when} onChange={(e) => set('happened_when', e.target.value)} placeholder="For example: most Fridays since June" /></label>
          <label>Where<input maxLength={300} value={form.happened_where} onChange={(e) => set('happened_where', e.target.value)} placeholder="For example: the Riyadh warehouse" /></label>
        </div>
        <label>What happened<textarea required maxLength={10000} style={{ minHeight: 160 }} value={form.what_happened} onChange={(e) => set('what_happened', e.target.value)} placeholder="Say what you saw or know, with as much detail as you can" /></label>
        <label>People involved<input maxLength={2000} value={form.people_involved} onChange={(e) => set('people_involved', e.target.value)} placeholder="Names, roles or a description, inside or outside the company" /></label>
        <div>
          <div className={g.actions}>
            <div style={{ flex: 1 }}><PersonSelect people={people.filter((p) => !named.includes(p.id))} value={pick} onChange={setPick} label="Name someone on the team (optional)" /></div>
            <button type="button" className="small" disabled={!pick} onClick={() => { setNamed((n) => [...n, pick]); setPick(''); }}>Add</button>
          </div>
          {named.length > 0 && (
            <div className={g.actions} style={{ flexWrap: 'wrap', marginTop: 8 }}>
              {named.map((id) => (
                <button type="button" key={id} className="small" onClick={() => setNamed((n) => n.filter((x) => x !== id))} aria-label={`Remove ${people.find((p) => p.id === id)?.name}`}>
                  {people.find((p) => p.id === id)?.name} ×
                </button>
              ))}
            </div>
          )}
          <span className="muted small">People you name here can never open this report, even if they handle reports.</span>
        </div>
        <label className={g.check}><input type="checkbox" checked={form.anonymous} onChange={(e) => set('anonymous', e.target.checked)} /> Send it anonymously</label>
        <p className="muted small" style={{ margin: 0 }}>
          {form.anonymous
            ? 'Your name is not stored with the report and nobody can see who sent it. You get a reference and a private code to read replies. Leave out details that would identify you.'
            : 'Case handlers will see your name. You can follow the report and read replies under My reports.'}
        </p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || !form.what_happened.trim()}>Send report</button></div>
      </form>
    </Modal>
  );
}

function FiledModal({ filed, onClose }: { filed: Filed; onClose: () => void }) {
  const copy = () => {
    navigator.clipboard?.writeText(`Reference ${filed.reference}, code ${filed.code}`).then(() => toast.success('Copied')).catch(() => toast.error('Couldn’t copy. Write it down instead.'));
  };
  return (
    <Modal title="Report sent" onClose={onClose}>
      <div className={g.fields}>
        <p style={{ margin: 0 }}>Your case reference is <strong>{filed.reference}</strong>.</p>
        {filed.code ? (
          <>
            <p className="notice" style={{ margin: 0 }}>Your private code is <strong style={{ fontFamily: 'monospace', fontSize: '1.1em' }}>{filed.code}</strong>. Save it now: it is shown only once and we can’t recover it.</p>
            <p className="muted small" style={{ margin: 0 }}>Use Check an anonymous report with your reference and code to read replies and add information. Expect an acknowledgement within 7 days.</p>
          </>
        ) : <p className="muted small" style={{ margin: 0 }}>Follow it under My reports. A case handler will acknowledge it within 7 days and give you feedback within 3 months.</p>}
        <div className="form-actions">
          {filed.code && <button type="button" onClick={copy}>Copy reference and code</button>}
          <button type="button" className="primary" onClick={onClose}>Done</button>
        </div>
      </div>
    </Modal>
  );
}

function CheckModal({ onClose }: { onClose: () => void }) {
  const [ref, setRef] = useState('');
  const [code, setCode] = useState('');
  const [found, setFound] = useState<Mine | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const look = () => rpc<Mine>('grc', 'speakup_lookup', { p_reference: ref, p_code: code });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { setError(''); setFound(await look()); } catch (err: any) { setFound(null); setError(err.message); }
    });
  };
  return (
    <Modal title="Check an anonymous report" onClose={() => { setFound(null); setCode(''); onClose(); }}>
      {!found ? (
        <form onSubmit={submit} className={g.fields}>
          <div className="form-grid">
            <label>Reference<input required autoComplete="off" maxLength={20} value={ref} onChange={(e) => setRef(e.target.value)} placeholder="SU-1A2B3C4D" /></label>
            <label>Private code<input required autoComplete="off" maxLength={40} value={code} onChange={(e) => setCode(e.target.value)} placeholder="XXXX-XXXX-XXXX-XXXX" /></label>
          </div>
          <span className="muted small">Checking doesn’t record who you are.</span>
          {error && <ErrorNotice message={error} />}
          <div className="form-actions"><button type="button" onClick={onClose}>Close</button><button className="primary" disabled={busy}>Check</button></div>
        </form>
      ) : (
        <div className={g.fields}>
          <ReportCard r={found} onSend={async (body) => { await rpc('grc', 'speakup_follow_up', { p_case: null, p_reference: ref, p_code: code, p_body: body }); setFound(await look()); }} />
          <div className="form-actions"><button type="button" className="primary" onClick={() => { setFound(null); setCode(''); onClose(); }}>Close</button></div>
        </div>
      )}
    </Modal>
  );
}
