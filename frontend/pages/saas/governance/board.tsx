import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { SkeletonText } from '@/components/Skeleton';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { Card, GovPage, Loading, Pill, Stat, confirmDelete, day, dueText, todayIso, useRpc, when } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import type { Gov, GovBoard, GovMeeting } from '@/lib/governance';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Board() {
  return <AppShell><BoardApp /></AppShell>;
}

type MeetingDetail = {
  meeting: { id: string; board_id: string; board: string; quorum: number; title: string; starts_at: string; location: string; status: string; attendees: string[]; minutes: string; minutes_approved_on: string | null };
  members: { name: string; role: string }[];
  agenda: { id: string; title: string; presenter: string; notes: string }[];
  resolutions: { id: string; ref: number; title: string; body: string; status: string; decided_on: string | null; votes: { voter: string; vote: string }[] }[];
  actions: { id: string; title: string; owner: string; due_on: string | null; done_at: string | null }[];
};
const MEMBER_ROLE: Record<string, string> = { chair: 'Chair', member: 'Member', secretary: 'Secretary', observer: 'Observer' };
const RES: Record<string, { label: string; tone: 'good' | 'bad' | 'info' | 'muted' }> = {
  proposed: { label: 'Proposed', tone: 'info' }, passed: { label: 'Passed', tone: 'good' }, failed: { label: 'Not passed', tone: 'bad' }, withdrawn: { label: 'Withdrawn', tone: 'muted' }
};
const TITLE = 'Board and meetings';
const LINE = 'Boards and committees, their meetings, agendas and minutes, the decisions they made and who is doing what next.';

function BoardApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Gov>('governance');
  const [openId, setOpenId] = useState<string | null>(null);
  const [board, setBoard] = useState<GovBoard | 'new' | null>(null);
  const [meeting, setMeeting] = useState<{ id?: string; board_id?: string } | null>(null);

  useEffect(() => {
    if (typeof router.query.meeting === 'string') setOpenId(router.query.meeting);
  }, [router.query.meeting]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const now = new Date().toISOString();
  const upcoming = data.meetings.filter((m) => m.status === 'scheduled' && m.starts_at >= now).sort((a, b) => a.starts_at.localeCompare(b.starts_at));
  const past = data.meetings.filter((m) => !(m.status === 'scheduled' && m.starts_at >= now));
  const unapproved = past.filter((m) => m.status === 'held' && !m.minutes_approved_on);
  const open = data.meetings.find((m) => m.id === openId) || null;
  const close = () => { setOpenId(null); if (router.query.meeting) router.replace('/saas/governance/board', undefined, { shallow: true }); };

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? <>
      <button onClick={() => setBoard('new')}>Add board or committee</button>
      {data.boards.length > 0 && <button className="primary" onClick={() => setMeeting({ board_id: data.boards[0].id })}>Schedule meeting</button>}
    </> : undefined}>
      <div className="stats">
        <Stat label="Next meeting" value={upcoming[0] ? day(upcoming[0].starts_at) : '-'} note={upcoming[0] ? `${upcoming[0].title}` : 'Nothing scheduled'} />
        <Stat label="Held this year" value={data.meetings.filter((m) => m.status === 'held' && m.starts_at.slice(0, 4) === now.slice(0, 4)).length} note="Board and committee meetings" />
        <Stat label="Minutes to approve" value={unapproved.length} tone={unapproved.length ? 'warn' : 'good'} note={unapproved.length ? 'Approve them at the next meeting' : 'All approved'} />
        <Stat label="Open actions" value={data.actions.length} tone={data.actions.some((a) => a.due_on && a.due_on < todayIso()) ? 'bad' : undefined} note={`${data.actions.filter((a) => a.due_on && a.due_on < todayIso()).length} past their date`} />
      </div>

      {data.boards.length === 0 ? (
        <div className="card"><EmptyState icon="company" title="No board or committees yet" line="Add your board of directors and any committees, with who sits on them." action={canEdit ? { label: 'Add board or committee', onClick: () => setBoard('new') } : undefined} /></div>
      ) : (
        <div className={g.grid3}>
          {data.boards.map((b) => (
            <Card key={b.id} title={b.name} aside={b.kind === 'board' ? 'Board' : 'Committee'}>
              {b.purpose && <p className="muted small" style={{ marginTop: 0 }}>{b.purpose}</p>}
              <ul className={g.list}>
                {b.members.map((m) => <li key={m.id}><span>{m.name}</span><span className="muted small">{MEMBER_ROLE[m.role]}</span></li>)}
              </ul>
              <p className="muted small">{b.entity || 'All companies'} · quorum {b.quorum}{b.next_meeting ? ` · next ${day(b.next_meeting)}` : ''}</p>
              {canEdit && <div className={g.actions}><button className="small" onClick={() => setBoard(b)}>Edit</button><button className="small" onClick={() => setMeeting({ board_id: b.id })}>Schedule meeting</button></div>}
            </Card>
          ))}
        </div>
      )}

      <div className={g.grid2}>
        <Card title="Coming up">
          {upcoming.length === 0 ? <span className="muted small">No meetings scheduled.</span> : <MeetingList meetings={upcoming} onOpen={setOpenId} />}
        </Card>
        <Card title="Open actions">
          {data.actions.length === 0 ? <EmptyState compact tone="done" icon="check" title="Nothing open" line="Every action from the minutes is done." /> : (
            <ul className={g.list}>
              {data.actions.map((a) => (
                <li key={a.id}>
                  <div className={g.grow}><strong>{a.title}</strong><span className="muted small">{a.owner || 'No owner'} · from {a.meeting}</span></div>
                  <Pill tone={a.due_on && a.due_on < todayIso() ? 'bad' : 'warn'}>{dueText(a.due_on)}</Pill>
                </li>
              ))}
            </ul>
          )}
        </Card>
      </div>

      <Card title="Past meetings">
        {past.length === 0 ? <span className="muted small">No meetings yet.</span> : <MeetingList meetings={past} onOpen={setOpenId} />}
      </Card>

      <Drawer open={!!open} title={open?.title || ''} subtitle={open ? `${open.board} · ${when(open.starts_at)}` : ''} width={660} onClose={close}
        footer={open && canEdit ? <button onClick={() => setMeeting({ id: open.id })}>Edit meeting</button> : undefined}>
        {open && <MeetingView id={open.id} canEdit={canEdit} onChanged={reload} />}
      </Drawer>

      {board && <BoardForm board={board === 'new' ? null : board} data={data} onClose={() => setBoard(null)} onSaved={() => { setBoard(null); reload(); }} />}
      {meeting && <MeetingForm id={meeting.id} boardId={meeting.board_id} boards={data.boards} onClose={() => setMeeting(null)} onSaved={(id) => { setMeeting(null); reload(); setOpenId(id); }} onDeleted={() => { setMeeting(null); close(); reload(); }} />}
    </GovPage>
  );
}

function MeetingList({ meetings, onOpen }: { meetings: GovMeeting[]; onOpen: (id: string) => void }) {
  return (
    <ul className={g.list}>
      {meetings.map((m) => (
        <li key={m.id}>
          <div className={g.grow}>
            <button type="button" className="link always" style={{ textAlign: 'left' }} onClick={() => onOpen(m.id)}>{m.title}</button>
            <span className="muted small">{m.board} · {when(m.starts_at)}{m.location ? ` · ${m.location}` : ''} · {m.agenda} agenda {m.agenda === 1 ? 'item' : 'items'}{m.resolutions ? `, ${m.resolutions} ${m.resolutions === 1 ? 'resolution' : 'resolutions'}` : ''}</span>
          </div>
          {m.status === 'cancelled' ? <Pill tone="muted">Cancelled</Pill>
            : m.status === 'held' ? (m.minutes_approved_on ? <Pill tone="good">Minutes approved</Pill> : m.minutes_done ? <Pill tone="warn">Minutes to approve</Pill> : <Pill tone="bad">No minutes</Pill>)
              : <Pill tone="info">Scheduled</Pill>}
        </li>
      ))}
    </ul>
  );
}

function MeetingView({ id, canEdit, onChanged }: { id: string; canEdit: boolean; onChanged: () => void }) {
  const { data, error, reload } = useRpc<MeetingDetail>('meeting_detail', { p_meeting: id }, [id]);
  const [resolution, setResolution] = useState<MeetingDetail['resolutions'][number] | 'new' | null>(null);
  const [action, setAction] = useState('');
  const [owner, setOwner] = useState('');
  const [due, setDue] = useState('');
  const { busy, run } = useSubmit();
  const refresh = () => { reload(); onChanged(); };
  if (error) return <ErrorNotice message={error} />;
  if (!data) return <div role="status" aria-label="Loading"><SkeletonText lines={4} /></div>;
  const m = data.meeting;
  const present = m.attendees.filter((a) => data.members.some((x) => x.name === a && x.role !== 'observer' && x.role !== 'secretary')).length;

  const addAction = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_action', { p_id: null, p_data: { meeting_id: id, title: action, owner, due_on: due } }); setAction(''); setOwner(''); setDue(''); refresh(); } catch (err: any) { toast.error('Couldn’t add it', { detail: err.message }); }
    });
  };
  const toggle = (a: MeetingDetail['actions'][number]) => run(async () => {
    try { await rpc('grc', 'save_action', { p_id: a.id, p_data: { title: a.title, owner: a.owner, due_on: a.due_on, done: !a.done_at } }); refresh(); } catch (err: any) { toast.error('Couldn’t save it', { detail: err.message }); }
  });

  return (
    <div>
      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Status</dt><dd>{m.status === 'held' ? 'Held' : m.status === 'cancelled' ? 'Cancelled' : 'Scheduled'}</dd></div>
          <div><dt>Where</dt><dd>{m.location || '-'}</dd></div>
          {m.status === 'held' && <div><dt>Quorum</dt><dd>{present} of {m.quorum} needed {present >= m.quorum ? '(met)' : '(not met)'}</dd></div>}
          {m.attendees.length > 0 && <div><dt>Attended</dt><dd>{m.attendees.join(', ')}</dd></div>}
          {m.minutes_approved_on && <div><dt>Minutes approved</dt><dd>{day(m.minutes_approved_on)}</dd></div>}
        </dl>
      </div>
      <div className={g.section}>
        <h4>Agenda</h4>
        {data.agenda.length === 0 ? <span className="muted small">No agenda yet.</span> : (
          <ol className="small" style={{ margin: 0, paddingLeft: 20, display: 'grid', gap: 4 }}>
            {data.agenda.map((a) => <li key={a.id}>{a.title}{a.presenter && <span className="muted"> · {a.presenter}</span>}{a.notes && <div className="muted">{a.notes}</div>}</li>)}
          </ol>
        )}
      </div>
      <div className={g.section}>
        <h4>Minutes</h4>
        {m.minutes ? <pre className={g.doc}>{m.minutes}</pre> : <span className="muted small">{m.status === 'held' ? 'No minutes written yet. Edit the meeting to add them.' : 'Written after the meeting.'}</span>}
      </div>
      <div className={g.section}>
        <h4>Resolutions {canEdit && <button className="small" onClick={() => setResolution('new')}>Add resolution</button>}</h4>
        {data.resolutions.length === 0 ? <span className="muted small">No resolutions.</span> : (
          <ul className={g.list}>
            {data.resolutions.map((r) => {
              const tally = (v: string) => r.votes.filter((x) => x.vote === v).length;
              return (
                <li key={r.id}>
                  <div className={g.grow}>
                    <strong>R{r.ref}. {r.title}</strong>
                    {r.body && <span className="small">{r.body}</span>}
                    {r.votes.length > 0 && <span className={g.votes}><span>For {tally('for')}</span><span>Against {tally('against')}</span><span>Abstained {tally('abstain')}</span></span>}
                    {canEdit && <span><button className="link small" onClick={() => setResolution(r)}>Edit</button></span>}
                  </div>
                  <Pill tone={RES[r.status].tone}>{RES[r.status].label}</Pill>
                </li>
              );
            })}
          </ul>
        )}
      </div>
      <div className={g.section}>
        <h4>Actions</h4>
        {data.actions.length === 0 && <span className="muted small">No actions.</span>}
        <ul className={g.list}>
          {data.actions.map((a) => (
            <li key={a.id}>
              <label className={g.grow} style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
                <input type="checkbox" checked={!!a.done_at} disabled={!canEdit || busy} onChange={() => toggle(a)} style={{ marginTop: 3 }} />
                <span><span style={{ textDecoration: a.done_at ? 'line-through' : undefined }}>{a.title}</span><span className="muted small" style={{ display: 'block' }}>{a.owner || 'No owner'}{a.due_on ? ` · ${day(a.due_on)}` : ''}</span></span>
              </label>
              {!a.done_at && a.due_on && <Pill tone={a.due_on < todayIso() ? 'bad' : 'warn'}>{dueText(a.due_on)}</Pill>}
            </li>
          ))}
        </ul>
        {canEdit && (
          <form onSubmit={addAction} className={g.row}>
            <label className="small">New action<input required maxLength={300} value={action} onChange={(e) => setAction(e.target.value)} /></label>
            <label className="small">Who<input maxLength={120} value={owner} onChange={(e) => setOwner(e.target.value)} list="board-people" /></label>
            <label className="small">By<input type="date" value={due} onChange={(e) => setDue(e.target.value)} /></label>
            <button disabled={busy}>Add</button>
            <datalist id="board-people">{data.members.map((x) => <option key={x.name} value={x.name} />)}</datalist>
          </form>
        )}
      </div>
      {resolution && <ResolutionForm meeting={m} members={data.members} resolution={resolution === 'new' ? null : resolution} onClose={() => setResolution(null)} onSaved={() => { setResolution(null); refresh(); }} />}
    </div>
  );
}

function ResolutionForm({ meeting, members, resolution, onClose, onSaved }: {
  meeting: MeetingDetail['meeting']; members: MeetingDetail['members']; resolution: MeetingDetail['resolutions'][number] | null; onClose: () => void; onSaved: () => void;
}) {
  const voters = members.filter((x) => x.role !== 'secretary' && x.role !== 'observer').map((x) => x.name);
  const [title, setTitle] = useState(resolution?.title || '');
  const [body, setBody] = useState(resolution?.body || '');
  const [status, setStatus] = useState(resolution?.status || '');
  const [votes, setVotes] = useState<Record<string, string>>(Object.fromEntries((resolution?.votes || []).map((v) => [v.voter, v.vote])));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'save_resolution', { p_id: resolution?.id || null, p_data: {
          meeting_id: meeting.id, title, body, status: status || null,
          votes: Object.entries(votes).filter(([, v]) => v).map(([voter, vote]) => ({ voter, vote }))
        } });
        toast.success(resolution ? 'Resolution saved' : 'Resolution added');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!resolution || !confirmDelete(`resolution R${resolution.ref}`)) return;
    run(async () => { try { await rpc('grc', 'delete_record', { p_kind: 'resolution', p_id: resolution.id }); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={resolution ? `Resolution R${resolution.ref}` : 'Add resolution'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Title<input required maxLength={200} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="For example: Approve the 2027 budget" /></label>
        <label>Wording<textarea maxLength={10000} value={body} onChange={(e) => setBody(e.target.value)} placeholder="RESOLVED that…" /></label>
        {voters.length > 0 && (
          <div>
            <span className="small">Votes</span>
            <div className={g.checks}>
              {voters.map((v) => (
                <label key={v} style={{ justifyContent: 'space-between' }}>
                  <span>{v}</span>
                  <select value={votes[v] || ''} onChange={(e) => setVotes({ ...votes, [v]: e.target.value })}>
                    <option value="">Didn’t vote</option><option value="for">For</option><option value="against">Against</option><option value="abstain">Abstain</option>
                  </select>
                </label>
              ))}
            </div>
          </div>
        )}
        <label>Outcome<select value={status} onChange={(e) => setStatus(e.target.value)}>
          <option value="">Work it out from the votes</option>
          {Object.entries(RES).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}
        </select></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {resolution && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function BoardForm({ board, data, onClose, onSaved }: { board: GovBoard | null; data: Gov; onClose: () => void; onSaved: () => void }) {
  const account = useAccount();
  const [form, setForm] = useState({ name: board?.name || '', kind: board?.kind || 'board', entity_id: board?.entity_id || data.entities[0]?.id || '', purpose: board?.purpose || '', quorum: String(board?.quorum || 2) });
  const [members, setMembers] = useState<{ name: string; role: string }[]>(board?.members.map((m) => ({ name: m.name, role: m.role })) || [{ name: '', role: 'chair' }]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const directors = Array.from(new Set(data.entities.flatMap((e) => e.officers.filter((o) => o.current).map((o) => o.name))));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_board', { p_id: board?.id || null, p_data: { ...form, members } }); toast.success('Saved'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!board || !confirmDelete(`${board.name} and all its meetings`)) return;
    run(async () => { try { await rpc('grc', 'delete_record', { p_kind: 'board', p_id: board.id }); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={board ? `Edit ${board.name}` : 'Add board or committee'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="For example: Audit committee" /></label>
          <label>Type<select value={form.kind} onChange={(e) => set('kind', e.target.value)}><option value="board">Board</option><option value="committee">Committee</option></select></label>
          <label>Company<select value={form.entity_id} onChange={(e) => set('entity_id', e.target.value)}><option value="">All companies</option>{data.entities.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></label>
          <label>Quorum<input type="number" min={1} max={50} value={form.quorum} onChange={(e) => set('quorum', e.target.value)} /></label>
        </div>
        <label>What it does<textarea maxLength={1000} value={form.purpose} onChange={(e) => set('purpose', e.target.value)} /></label>
        <div>
          <span className="small">Members</span>
          <div className={g.fields}>
            {members.map((m, i) => (
              <div key={i} className={g.row}>
                <input aria-label="Name" list="directors" maxLength={120} value={m.name} onChange={(e) => setMembers(members.map((x, j) => (j === i ? { ...x, name: e.target.value } : x)))} placeholder="Name" />
                <select aria-label="Role" value={m.role} onChange={(e) => setMembers(members.map((x, j) => (j === i ? { ...x, role: e.target.value } : x)))}>{Object.entries(MEMBER_ROLE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>
                <button type="button" className="small ghost" onClick={() => setMembers(members.filter((_, j) => j !== i))} aria-label="Remove member">Remove</button>
              </div>
            ))}
            <div><button type="button" className="small" onClick={() => setMembers([...members, { name: '', role: 'member' }])}>Add member</button></div>
            <datalist id="directors">{directors.map((d) => <option key={d} value={d} />)}</datalist>
          </div>
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {board && account?.isManager && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

const localInput = (iso: string) => {
  const d = new Date(iso);
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
};

function MeetingForm({ id, boardId, boards, onClose, onSaved, onDeleted }: { id?: string; boardId?: string; boards: GovBoard[]; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void }) {
  const [form, setForm] = useState({ board_id: boardId || boards[0]?.id || '', title: '', starts_at: '', location: '', status: 'scheduled', minutes: '', minutes_approved_on: '' });
  const [agenda, setAgenda] = useState<{ title: string; presenter: string; notes: string }[]>([{ title: '', presenter: '', notes: '' }]);
  const [attendees, setAttendees] = useState<string[]>([]);
  const [loaded, setLoaded] = useState(!id);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const board = boards.find((b) => b.id === form.board_id);

  useEffect(() => {
    if (!id) return;
    rpc<MeetingDetail>('grc', 'meeting_detail', { p_meeting: id }).then((d) => {
      const m = d.meeting;
      setForm({ board_id: m.board_id, title: m.title, starts_at: localInput(m.starts_at), location: m.location, status: m.status, minutes: m.minutes, minutes_approved_on: m.minutes_approved_on || '' });
      setAgenda(d.agenda.length ? d.agenda.map((a) => ({ title: a.title, presenter: a.presenter, notes: a.notes })) : [{ title: '', presenter: '', notes: '' }]);
      setAttendees(m.attendees);
      setLoaded(true);
    }).catch((err) => setError(err.message));
  }, [id]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const saved = await rpc<string>('grc', 'save_meeting', { p_id: id || null, p_data: { ...form, starts_at: form.starts_at ? new Date(form.starts_at).toISOString() : '', agenda, attendees } });
        toast.success(id ? 'Meeting saved' : 'Meeting scheduled', { detail: id ? undefined : 'Owners and admins get a reminder the week before.' });
        onSaved(saved);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!id || !confirmDelete('this meeting, its agenda, minutes and actions')) return;
    run(async () => { try { await rpc('grc', 'delete_record', { p_kind: 'meeting', p_id: id }); onDeleted(); } catch (err: any) { setError(err.message); } });
  };

  return (
    <Modal title={id ? 'Edit meeting' : 'Schedule meeting'} onClose={onClose}>
      {!loaded ? <div role="status" aria-label="Loading"><SkeletonText lines={4} /></div> : (
        <form onSubmit={submit} className={g.fields}>
          <div className="form-grid">
            <label>Board or committee<select value={form.board_id} onChange={(e) => set('board_id', e.target.value)}>{boards.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</select></label>
            <label>Name<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="For example: Q4 board meeting" /></label>
            <label>Starts<input required type="datetime-local" value={form.starts_at} onChange={(e) => set('starts_at', e.target.value)} /></label>
            <label>Where<input maxLength={200} value={form.location} onChange={(e) => set('location', e.target.value)} placeholder="Office, video call, or both" /></label>
            {id && <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="scheduled">Scheduled</option><option value="held">Held</option><option value="cancelled">Cancelled</option></select></label>}
          </div>
          <div>
            <span className="small">Agenda</span>
            <div className={g.fields}>
              {agenda.map((a, i) => (
                <div key={i} className={g.row}>
                  <input aria-label={`Agenda item ${i + 1}`} maxLength={200} value={a.title} onChange={(e) => setAgenda(agenda.map((x, j) => (j === i ? { ...x, title: e.target.value } : x)))} placeholder={`${i + 1}. Item`} />
                  <input aria-label="Presenter" maxLength={120} value={a.presenter} onChange={(e) => setAgenda(agenda.map((x, j) => (j === i ? { ...x, presenter: e.target.value } : x)))} placeholder="Presenter" />
                  <button type="button" className="small ghost" onClick={() => setAgenda(agenda.filter((_, j) => j !== i))}>Remove</button>
                </div>
              ))}
              <div><button type="button" className="small" onClick={() => setAgenda([...agenda, { title: '', presenter: '', notes: '' }])}>Add item</button></div>
            </div>
          </div>
          {form.status === 'held' && (
            <>
              {board && board.members.length > 0 && (
                <div>
                  <span className="small">Who attended</span>
                  <div className={g.checks}>
                    {board.members.map((m) => (
                      <label key={m.id}><input type="checkbox" checked={attendees.includes(m.name)} onChange={(e) => setAttendees(e.target.checked ? [...attendees, m.name] : attendees.filter((x) => x !== m.name))} /> {m.name} <span className="muted">· {MEMBER_ROLE[m.role]}</span></label>
                    ))}
                  </div>
                </div>
              )}
              <label>Minutes<textarea style={{ minHeight: 200 }} maxLength={50000} value={form.minutes} onChange={(e) => set('minutes', e.target.value)} /></label>
              <label>Minutes approved on<input type="date" value={form.minutes_approved_on} onChange={(e) => set('minutes_approved_on', e.target.value)} /><span className="muted small">Usually at the next meeting.</span></label>
            </>
          )}
          {error && <ErrorNotice message={error} />}
          <div className="form-actions">
            {id && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
            <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}
    </Modal>
  );
}
