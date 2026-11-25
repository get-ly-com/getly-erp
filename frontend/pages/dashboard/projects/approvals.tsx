import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { Avatar } from '@/components/ProjectForms';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { api, formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/projects.module.css';

export default function Approvals() {
  return <AppShell><ApprovalsApp /></AppShell>;
}

type Show = 'all' | 'billable' | 'unbilled';
const daysAgo = (iso: string) => Math.round((Date.parse(`${today()}T00:00:00Z`) - Date.parse(`${String(iso).slice(0, 10)}T00:00:00Z`)) / 86400000);

// Time people sent for approval on the projects you lead. Approved time can then be invoiced.
function ApprovalsApp() {
  const [rows, setRows] = useState<any[] | null>(null);
  const [chosen, setChosen] = useState<Set<string>>(new Set());
  const [error, setError] = useState('');
  const [show, setShow] = useState<Show>('all');
  const [search, setSearch] = useState('');
  const [sendingBack, setSendingBack] = useState(false);
  const [note, setNote] = useState('');
  const [said, setSaid] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const list = await api.get('/api/projects/approvals');
      setRows(list);
      setChosen(new Set(list.map((row: any) => row.id)));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const words = search.trim().toLowerCase();
  const counts = {
    all: (rows || []).length,
    billable: (rows || []).filter((row) => row.billable).length,
    unbilled: (rows || []).filter((row) => !row.billable).length
  };
  const shown = useMemo(() => (rows || [])
    .filter((row) => show === 'all' || (show === 'billable' ? row.billable : !row.billable))
    .filter((row) => !words || `${row.person} ${row.project_number} ${row.project_name} ${row.task_title || ''} ${row.note || ''}`.toLowerCase().includes(words)), [rows, show, words]);
  const picked = (rows || []).filter((row) => chosen.has(row.id));
  const total = useMemo(() => picked.reduce((sum, row) => sum + Number(row.hours || 0), 0), [picked]);
  const allHours = (rows || []).reduce((sum, row) => sum + Number(row.hours || 0), 0);
  const allValue = (rows || []).filter((row) => row.billable).reduce((sum, row) => sum + Number(row.value || 0), 0);
  const stale = (rows || []).filter((row) => daysAgo(row.entry_date) > 7);
  const shownAllChosen = shown.length > 0 && shown.every((row) => chosen.has(row.id));

  const decide = (status: 'approved' | 'rejected', why: string | null) => run(async () => {
    try {
      const result = await api.post('/api/projects/time/decide', { entries: Array.from(chosen), status, note: why });
      const hours = Number(result.hours || total);
      toast.success(status === 'approved' ? 'Time approved' : 'Time sent back', { detail: `${hours} hours` });
      setSaid(`${hours} hours ${status === 'approved' ? 'approved' : 'sent back'}`);
      setSendingBack(false);
      setNote('');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const toggle = (id: string) => setChosen((current) => {
    const next = new Set(current);
    if (next.has(id)) next.delete(id); else next.add(id);
    return next;
  });
  const toggleShown = (on: boolean) => setChosen((current) => {
    const next = new Set(current);
    for (const row of shown) { if (on) next.add(row.id); else next.delete(row.id); }
    return next;
  });
  const clear = () => { setShow('all'); setSearch(''); };

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Approvals</h1>
          <p className="muted">Hours people sent for approval on projects you manage. Approved hours are ready to invoice.</p>
        </div>
        {rows && rows.length > 0 && (
          <div style={{ display: 'flex', gap: 'var(--s-2)', flexWrap: 'wrap' }}>
            <button type="button" disabled={busy || chosen.size === 0} onClick={() => setSendingBack(true)}>Send back</button>
            <button type="button" className="primary" disabled={busy || chosen.size === 0} aria-busy={busy || undefined} onClick={() => decide('approved', null)}>
              {busy ? 'Saving…' : `Approve ${total} hours`}
            </button>
          </div>
        )}
      </div>
      <span className="sr-only" role="status" aria-live="polite">{said || (rows ? `${chosen.size} chosen, ${total} hours` : '')}</span>

      <ErrorNotice message={error} onRetry={() => load()} />

      {rows && rows.length > 0 && (
        <p className={s.headline}>
          <span className="num">{allHours}</span> hours from {new Set(rows.map((row) => row.person)).size} people waiting, worth <span className="num">{money(allValue)}</span> once approved.
        </p>
      )}
      {stale.length > 0 && (
        <p className={s.callout} role="status">
          <b>{stale.length} entr{stale.length === 1 ? 'y has' : 'ies have'} waited over a week.</b> They are marked “waiting” below; decide on them first so people can be paid and customers billed.
        </p>
      )}

      {rows && rows.length > 0 && (
        <div className={s.toolbar}>
          <input type="search" aria-label="Search time to approve" placeholder="Search by person, project or task" value={search} onChange={(e) => setSearch(e.target.value)} />
          <Segmented label="Show time" value={show} onChange={setShow}
            options={[{ value: 'all', label: `All ${counts.all}` }, { value: 'billable', label: `Billable ${counts.billable}` }, { value: 'unbilled', label: `Not billed ${counts.unbilled}` }]} />
          {(show !== 'all' || search) && <button type="button" className="small ghost always" onClick={clear}>Clear filters</button>}
          <span className={s.toolbarEnd}>{chosen.size} chosen</span>
        </div>
      )}

      {!rows ? (error ? null : <SkeletonTable rows={4} columns={6} />) : rows.length === 0 ? (
        <div className="card"><EmptyState tone="done" icon="inbox" title="Nothing waiting" line="When someone sends their week, their hours show up here." action={{ label: 'Go to timesheet', href: '/dashboard/projects/timesheet' }} /></div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or filter." action={{ label: 'Clear filters', onClick: clear }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">Time waiting for approval</caption>
            <thead>
              <tr>
                <th scope="col"><input type="checkbox" aria-label="Choose all shown" checked={shownAllChosen} onChange={(e) => toggleShown(e.target.checked)} /></th>
                <th scope="col">Person</th><th scope="col" className={s.hideSm}>Day</th><th scope="col">Project</th><th scope="col" className={s.hideSm}>Task</th><th scope="col" className="num">Hours</th><th scope="col" className={`num ${s.hideSm}`}>Value</th>
              </tr>
            </thead>
            <tbody>
              {shown.map((row) => {
                const old = daysAgo(row.entry_date) > 7;
                return (
                  <tr key={row.id}>
                    <td><input type="checkbox" aria-label={`Choose ${row.person} ${formatDate(row.entry_date)}, ${Number(row.hours)} hours`} checked={chosen.has(row.id)} onChange={() => toggle(row.id)} /></td>
                    <td><span style={{ display: 'inline-flex', alignItems: 'center', gap: 'var(--s-2)' }}><Avatar name={row.person || 'Someone'} size={24} />{row.person}</span></td>
                    <td className={s.hideSm}>{formatDate(row.entry_date)}{old && <span className="badge waiting" style={{ marginLeft: 'var(--s-2)' }}>Waiting {daysAgo(row.entry_date)} d</span>}</td>
                    <td className="wrap"><Link href={`/dashboard/projects/${row.project_id}`}>{row.project_number} {row.project_name}</Link></td>
                    <td className={`wrap ${s.hideSm}`}>{row.task_title || <span className="muted">—</span>}{row.note && <div className="muted">{row.note}</div>}</td>
                    <td className="num">{Number(row.hours)}</td>
                    <td className={`num ${s.hideSm}`}>{row.billable ? money(row.value) : <span className="muted">Not billed</span>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {sendingBack && (
        <Modal title={`Send back ${total} hours`} onClose={() => setSendingBack(false)}>
          <form onSubmit={(e: FormEvent) => { e.preventDefault(); decide('rejected', note.trim() || null); }}>
            <label>Why is this going back? The person sees this note.
              <textarea rows={3} autoFocus required maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} />
            </label>
            <div className="form-actions">
              <button className="danger" disabled={busy || !note.trim()} aria-busy={busy || undefined}>{busy ? 'Sending…' : `Send back ${chosen.size} entr${chosen.size === 1 ? 'y' : 'ies'}`}</button>
              <button type="button" onClick={() => setSendingBack(false)}>Cancel</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
