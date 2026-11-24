import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { SkeletonText } from '@/components/Skeleton';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, Loading, Person, PersonSelect, Pill, Stat, day, daysFrom, dueText, todayIso, useRpc, when, openRow, ListFilter, hasText } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Privacy() {
  return <AppShell><PrivacyApp /></AppShell>;
}

type Req = {
  id: string; number: number; person_name: string; person_email: string; request_type: string; law: string; details: string;
  received_on: string; due_on: string; extended_days: number; extension_reason: string | null; status: string;
  owner_id: string | null; owner: string | null; response_note: string; completed_on: string | null; created_at: string;
};
type Data = { requests: Req[]; people: Person[]; can_manage: boolean };
type Area = { area: string; count: number; href: string; keep?: string; items: { label: string; sub: string | null; href: string }[] };
type Found = { areas: Area[]; total: number };
type Detail = { events: { id: string; kind: string; note: string; by: string | null; at: string }[]; found: Found };

const TYPE: Record<string, string> = {
  access: 'See their data', deletion: 'Delete their data', correction: 'Correct their data',
  portability: 'Get a copy to move', objection: 'Object to use', restriction: 'Limit use'
};
const LAW: Record<string, { label: string; days: number; extra: number }> = {
  gdpr: { label: 'GDPR (EU and UK)', days: 30, extra: 60 },
  ksa_pdpl: { label: 'Saudi PDPL', days: 30, extra: 30 },
  uae_pdpl: { label: 'UAE PDPL', days: 30, extra: 30 },
  ccpa: { label: 'CCPA (California)', days: 45, extra: 45 },
  other: { label: 'Other', days: 30, extra: 30 }
};
const STATUS: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  new: { label: 'New', tone: 'info' },
  verifying: { label: 'Checking identity', tone: 'warn' },
  in_progress: { label: 'In progress', tone: 'warn' },
  completed: { label: 'Completed', tone: 'good' },
  refused: { label: 'Refused', tone: 'muted' }
};
const isOpen = (r: Req) => r.status !== 'completed' && r.status !== 'refused';
type View = 'open' | 'late' | 'closed' | 'all';
const TITLE = 'Privacy requests';
const LINE = 'When someone asks to see, fix or delete their data, log it here. We work out the deadline from the law and find where their data lives.';

function DuePill({ r }: { r: Req }) {
  if (!isOpen(r)) return <span className="muted small">{r.completed_on ? `Closed ${day(r.completed_on)}` : 'Closed'}</span>;
  const d = daysFrom(r.due_on) ?? 0;
  return <Pill tone={d < 0 ? 'bad' : d <= 7 ? 'warn' : 'muted'}>{dueText(r.due_on)}</Pill>;
}

function PrivacyApp() {
  const router = useRouter();
  const { data, error, reload } = useRpc<Data>('dsar_list');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Req | 'new' | null>(null);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('open');
  const [search, setSearch] = useState(false);

  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const can = data.can_manage;
  const open = data.requests.filter(isOpen);
  const late = open.filter((r) => (daysFrom(r.due_on) ?? 0) < 0);
  const soon = open.filter((r) => { const d = daysFrom(r.due_on) ?? 0; return d >= 0 && d <= 7; });
  const done = data.requests.filter((r) => !isOpen(r));
  const matching = data.requests.filter((r) => hasText(q, r.person_name, r.person_email, r.number, TYPE[r.request_type]));
  const inView = (r: Req, v: View) => v === 'all' || (v === 'open' ? isOpen(r) : v === 'late' ? isOpen(r) && (daysFrom(r.due_on) ?? 0) < 0 : !isOpen(r));
  const shownReqs = matching.filter((r) => inView(r, view));
  const viewCount = (v: View) => matching.filter((r) => inView(r, v)).length;
  const onTime = done.filter((r) => r.completed_on && r.completed_on <= r.due_on).length;
  const current = data.requests.find((r) => r.id === openId) || null;

  return (
    <GovPage title={TITLE} line={LINE} actions={<>
      <button onClick={() => setSearch(true)}>Find someone’s data</button>
      {can && <button className="primary" onClick={() => setEditing('new')}>Log a request</button>}
    </>}>
      <div className="stats">
        <Stat label="Open" value={open.length} note={`${data.requests.length} logged in total`} />
        <Stat label="Due in 7 days" value={soon.length} tone={soon.length ? 'warn' : 'good'} note="Answer these first" />
        <Stat label="Late" value={late.length} tone={late.length ? 'bad' : 'good'} note={late.length ? 'Past the legal deadline' : 'Nothing past its deadline'} />
        <Stat label="Answered on time" value={done.length ? `${Math.round((onTime / done.length) * 100)}%` : '-'} tone={done.length && onTime === done.length ? 'good' : done.length ? 'warn' : undefined} note={`${onTime} of ${done.length} closed requests`} />
      </div>

      <div className="card table-wrap">
        {data.requests.length === 0 ? (
          <EmptyState icon="docs" title="No privacy requests yet" line="When a customer, lead or employee asks about their data, log it here so you never miss the deadline." action={can ? { label: 'Log a request', onClick: () => setEditing('new') } : undefined} />
        ) : (
          <>
          <ListFilter<View> q={q} onQ={setQ} placeholder="Search by name, email or number" value={view} onChange={setView} shown={shownReqs.length} noun="requests"
            options={[{ value: 'open', label: `Open (${viewCount('open')})` }, { value: 'late', label: `Late (${viewCount('late')})` }, { value: 'closed', label: `Closed (${viewCount('closed')})` }, { value: 'all', label: `All (${viewCount('all')})` }]} />
          {shownReqs.length === 0 ? <EmptyState compact tone={view === 'late' && !q ? 'done' : 'plain'} icon="check" title={view === 'late' && !q ? 'Nothing is late' : 'No requests match'} line="Try another search or filter." action={{ label: 'Show all', onClick: () => { setQ(''); setView('all'); } }} /> : (
          <table>
            <thead><tr><th>#</th><th>Person</th><th>Asking to</th><th>Law</th><th>Due</th><th>Owner</th><th>Status</th></tr></thead>
            <tbody>
              {shownReqs.map((r) => (
                <tr key={r.id} {...openRow(() => setOpenId(r.id))}>
                  <td className="num">{r.number}</td>
                  <td className="wrap"><strong>{r.person_name}</strong><div className="muted small">{r.person_email || 'No email'}</div></td>
                  <td>{TYPE[r.request_type]}</td>
                  <td>{LAW[r.law]?.label}{r.extended_days > 0 && <div className="muted small">Extended {r.extended_days} days</div>}</td>
                  <td>{day(r.due_on)}<div><DuePill r={r} /></div></td>
                  <td>{r.owner || <span className="muted">No owner</span>}</td>
                  <td><Pill tone={STATUS[r.status].tone}>{STATUS[r.status].label}</Pill></td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
          </>
        )}
      </div>

      <Drawer open={!!current} title={current ? `#${current.number} ${current.person_name}` : ''}
        subtitle={current ? `${TYPE[current.request_type]} · ${LAW[current.law]?.label} · received ${day(current.received_on)}` : ''} width={680}
        onClose={() => { setOpenId(null); if (router.query.id) router.replace('/dashboard/governance/privacy', undefined, { shallow: true }); }}
        footer={current && can ? <button onClick={() => setEditing(current)}>Edit</button> : undefined}>
        {current && <RequestDetail req={current} can={can} onChanged={reload} />}
      </Drawer>

      {editing && <RequestForm req={editing === 'new' ? null : editing} people={data.people} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} />}
      {search && <SearchModal onClose={() => setSearch(false)} />}
    </GovPage>
  );
}

function FoundPanel({ found }: { found: Found }) {
  const hits = found.areas.filter((a) => a.count > 0);
  const misses = found.areas.filter((a) => a.count === 0);
  return (
    <div>
      {hits.length === 0 ? <p className="muted">We didn’t find this person anywhere in your records.</p> : (
        <ul className={g.list}>
          {hits.map((a) => (
            <li key={a.area} style={{ display: 'block' }}>
              <div className={g.actions} style={{ justifyContent: 'space-between' }}>
                <strong>{a.area}</strong>
                <span><Pill tone="info">{a.count}</Pill> <Link href={a.href} className="small">Open</Link></span>
              </div>
              {a.items.map((it, i) => (
                <div key={i} className="small"><Link href={it.href}>{it.label}</Link>{it.sub ? <span className="muted"> · {it.sub}</span> : null}</div>
              ))}
              {a.count > a.items.length && <div className="muted small">and {a.count - a.items.length} more</div>}
              {a.keep && <div className="muted small">{a.keep}</div>}
            </li>
          ))}
        </ul>
      )}
      {misses.length > 0 && <p className="muted small" style={{ marginBottom: 0 }}>Nothing in: {misses.map((a) => a.area).join(', ')}.</p>}
    </div>
  );
}

function RequestDetail({ req, can, onChanged }: { req: Req; can: boolean; onChanged: () => void }) {
  const { data, error, reload } = useRpc<Detail>('dsar_detail', { p_id: req.id }, [req.id, req.status, req.due_on, req.person_email, req.person_name]);
  const [status, setStatus] = useState(req.status);
  const [note, setNote] = useState('');
  const [extending, setExtending] = useState(false);
  const [reason, setReason] = useState('');
  const [logNote, setLogNote] = useState('');
  const { busy, run } = useSubmit();
  const refresh = () => { reload(); onChanged(); };
  useEffect(() => { setStatus(req.status); setNote(''); }, [req.id, req.status]);

  const closing = status === 'completed' || status === 'refused';
  const saveStatus = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'set_dsar_status', { p_id: req.id, p_status: status, p_note: note });
        toast.success(`Marked ${STATUS[status].label.toLowerCase()}`);
        setNote(''); refresh();
      } catch (err: any) { toast.error('Couldn’t change the status', { detail: err.message }); }
    });
  };
  const extend = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const d = await rpc<string>('grc', 'extend_dsar', { p_id: req.id, p_reason: reason });
        toast.success(`New deadline ${day(d)}`, { detail: 'Remember to tell the person why it is taking longer.' });
        setExtending(false); setReason(''); refresh();
      } catch (err: any) { toast.error('Couldn’t extend it', { detail: err.message }); }
    });
  };
  const addNote = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'add_dsar_note', { p_id: req.id, p_note: logNote }); setLogNote(''); reload(); } catch (err: any) { toast.error('Couldn’t add the note', { detail: err.message }); }
    });
  };

  return (
    <div>
      <div className={g.section}>
        <h4>Deadline<DuePill r={req} /></h4>
        <span>Due {day(req.due_on)}{req.extended_days > 0 ? `, extended by ${req.extended_days} days: ${req.extension_reason}` : ''}</span>
        {req.details && <p className="small" style={{ whiteSpace: 'pre-wrap' }}>{req.details}</p>}
        {req.response_note && <p className="small"><strong>Answer: </strong>{req.response_note}</p>}
        {can && isOpen(req) && req.extended_days === 0 && (
          extending ? (
            <form onSubmit={extend} className={g.fields}>
              <label>Why you need more time<input required minLength={5} maxLength={1000} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="e.g. many records across several systems" /></label>
              <span className="muted small">This adds {LAW[req.law]?.extra} days, once only. Tell the person within the first deadline.</span>
              <div className="form-actions"><button type="button" onClick={() => setExtending(false)}>Cancel</button><button className="primary" disabled={busy}>Extend</button></div>
            </form>
          ) : <div><button className="small" onClick={() => setExtending(true)}>Extend the deadline</button></div>
        )}
      </div>

      <div className={g.section}>
        <h4>Where their data is{data && <span className="muted small">{data.found.total} records</span>}</h4>
        {error ? <ErrorNotice message={error} /> : !data ? <p className="muted">Searching your records…</p> : <FoundPanel found={data.found} />}
        <span className="muted small">Matched on {req.person_email ? `${req.person_email} and ` : ''}the full name “{req.person_name}”.</span>
      </div>

      {can && (
        <div className={g.section}>
          <h4>Status<Pill tone={STATUS[req.status].tone}>{STATUS[req.status].label}</Pill></h4>
          <form onSubmit={saveStatus} className={g.fields}>
            <label>Change to<select value={status} onChange={(e) => setStatus(e.target.value)}>{Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
            <label>{closing ? (status === 'refused' ? 'Why you refused (required)' : 'What you sent them (required)') : 'Note (optional)'}
              <textarea maxLength={4000} value={note} onChange={(e) => setNote(e.target.value)} required={closing} />
            </label>
            <div className="form-actions"><button className="primary" disabled={busy || (status === req.status && !closing)}>Save status</button></div>
          </form>
        </div>
      )}

      <div className={g.section}>
        <h4>Log</h4>
        {can && (
          <form onSubmit={addNote} className={g.actions}>
            <input style={{ flex: 1 }} maxLength={2000} value={logNote} onChange={(e) => setLogNote(e.target.value)} placeholder="Add a note, like “ID checked by phone”" aria-label="Note" />
            <button className="small" disabled={busy || !logNote.trim()}>Add</button>
          </form>
        )}
        {data ? (
          <ul className={g.list}>
            {data.events.map((ev) => (
              <li key={ev.id}><div className={g.grow}><span>{ev.note || ev.kind}</span><span className="muted small">{ev.by || 'Someone'}, {when(ev.at)}</span></div></li>
            ))}
          </ul>
        ) : <div role="status" aria-label="Loading"><SkeletonText lines={4} /></div>}
      </div>
    </div>
  );
}

function SearchModal({ onClose }: { onClose: () => void }) {
  const [email, setEmail] = useState('');
  const [name, setName] = useState('');
  const [found, setFound] = useState<Found | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { setError(''); setFound(await rpc<Found>('grc', 'dsar_find_person', { p_email: email, p_name: name })); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Find someone’s data" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Email<input type="email" value={email} onChange={(e) => setEmail(e.target.value)} /></label>
          <label>Full name<input value={name} onChange={(e) => setName(e.target.value)} /></label>
        </div>
        <span className="muted small">We search CRM, customers, invoices, support, chat, marketing, bookings, shop orders, employees and applicants.</span>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Close</button><button className="primary" disabled={busy || (!email.trim() && !name.trim())}>Search</button></div>
      </form>
      {found && <div style={{ marginTop: 16 }}><h4>{found.total} records found</h4><FoundPanel found={found} /></div>}
    </Modal>
  );
}

function RequestForm({ req, people, onClose, onSaved }: { req: Req | null; people: Person[]; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState({
    person_name: req?.person_name || '', person_email: req?.person_email || '', request_type: req?.request_type || 'access',
    law: req?.law || 'gdpr', received_on: req?.received_on || todayIso(), owner_id: req?.owner_id || people.find((p) => p.is_me)?.id || '',
    details: req?.details || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const due = (() => {
    const d = new Date(`${form.received_on || todayIso()}T00:00:00`);
    d.setDate(d.getDate() + (LAW[form.law]?.days || 30) + (req?.extended_days || 0));
    return d.toISOString().slice(0, 10);
  })();

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_dsar', { p_id: req?.id || null, p_data: form });
        toast.success(req ? 'Saved' : 'Request logged', { detail: `Due ${day(due)}` });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={req ? `Edit request #${req.number}` : 'Log a privacy request'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Person’s name<input required maxLength={200} value={form.person_name} onChange={(e) => set('person_name', e.target.value)} /></label>
          <label>Email<input type="email" maxLength={200} value={form.person_email} onChange={(e) => set('person_email', e.target.value)} /></label>
          <label>They are asking to<select value={form.request_type} onChange={(e) => set('request_type', e.target.value)}>{Object.entries(TYPE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Law<select value={form.law} onChange={(e) => set('law', e.target.value)}>{Object.entries(LAW).map(([k, v]) => <option key={k} value={k}>{v.label} · {v.days} days</option>)}</select></label>
          <label>Received on<input type="date" required max={todayIso()} value={form.received_on} onChange={(e) => set('received_on', e.target.value)} /></label>
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
        </div>
        <label>What they asked<textarea maxLength={4000} value={form.details} onChange={(e) => set('details', e.target.value)} placeholder="Paste their email or write a short summary" /></label>
        <p className="muted small" style={{ margin: 0 }}>Answer by <strong>{day(due)}</strong>. Check who they are before you send any data.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{req ? 'Save' : 'Log request'}</button></div>
      </form>
    </Modal>
  );
}
