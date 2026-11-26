import { FormEvent, useEffect, useState } from 'react';
import st from '@/styles/school.module.css';
import Segmented from '@/components/ui/Segmented';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import SchoolNav, { className, Overview } from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Each parent gets a private link showing only their own children: attendance, report cards and fees.
export default function Parents() {
  return <AppShell><ParentsApp /></AppShell>;
}

type Guardian = { id: string; contact_id: string; name: string; email: string | null; phone: string | null; token: string | null; views: number; last_viewed_at: string | null; children: { contact_id: string; name: string }[] };
type Student = { contact_id: string; name: string; klass: string };

const linkFor = (token: string) => `${window.location.origin}/parent/${token}`;

function ParentsApp() {
  const [list, setList] = useState<Guardian[] | null>(null);
  const [students, setStudents] = useState<Student[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Partial<Guardian> | null>(null);
  const [children, setChildren] = useState<string[]>([]);
  const [form, setForm] = useState({ name: '', email: '', phone: '' });
  const [find, setFind] = useState('');
  const { busy, run } = useSubmit();
  const [who, setWho] = useState('');
  const [view, setView] = useState<'all' | 'never' | 'off'>('all');

  const load = async () => {
    try {
      setList(await rpc<Guardian[]>('learning', 'school_guardians_list'));
      setError('');
    } catch (err: any) { setError(err.message); }
  };

  useEffect(() => {
    load();
    rpc<Overview>('learning', 'school_overview').then(async (o) => {
      const classes = await Promise.all(o.classes.map((c) => rpc<any>('learning', 'school_class', { p_class: c.id })));
      const seen = new Map<string, Student>();
      classes.forEach((c) => c.students.forEach((s: any) => { if (!seen.has(s.contact_id)) seen.set(s.contact_id, { contact_id: s.contact_id, name: s.name, klass: className(c) }); }));
      setStudents(Array.from(seen.values()).sort((a, b) => a.name.localeCompare(b.name)));
    }).catch(() => undefined);
  }, []);

  const open = (g?: Guardian) => {
    setEditing(g || {});
    setChildren(g ? g.children.map((c) => c.contact_id) : []);
    setForm({ name: '', email: '', phone: '' });
    setFind('');
  };

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('learning', 'school_save_guardian', { p_data: editing?.contact_id ? { contact_id: editing.contact_id, children } : { ...form, children } });
        toast.success(editing?.id ? 'Children updated' : 'Parent added', { detail: 'Copy their private link to send it to them.' });
        setEditing(null);
        await load();
      } catch (err: any) {
        toast.error('Could not save the parent', { detail: err.message });
      }
    });
  };

  const copy = async (g: Guardian) => {
    if (!g.token) return;
    try {
      await navigator.clipboard.writeText(linkFor(g.token));
      toast.success('Link copied', { detail: `Send it to ${g.name}. Anyone with the link can see these children’s records, so share it only with them.` });
    } catch {
      window.prompt('Copy this link', linkFor(g.token));
    }
  };

  const relink = (g: Guardian, off: boolean) => run(async () => {
    const question = off ? `Switch off ${g.name}'s link? It stops working straight away.` : `Make a new link for ${g.name}? The old link stops working.`;
    if (!(await confirmDialog(question))) return;
    try {
      await rpc('learning', 'school_guardian_link', { p_guardian: g.id, p_off: off });
      toast.success(off ? 'Link switched off' : 'New link made', { detail: off ? undefined : 'Copy it and send it to the parent.' });
      await load();
    } catch (err: any) {
      toast.error('Could not change the link', { detail: err.message });
    }
  });

  const all = list || [];
  const never = all.filter((g) => g.token && !g.last_viewed_at);
  const off = all.filter((g) => !g.token);
  const q = who.trim().toLowerCase();
  const rows = (view === 'never' ? never : view === 'off' ? off : all)
    .filter((g) => `${g.name} ${g.email || ''} ${g.phone || ''} ${g.children.map((c) => c.name).join(' ')}`.toLowerCase().includes(q));
  const shown = students.filter((s) => !find || s.name.toLowerCase().includes(find.toLowerCase()));

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Parents</h1>
          <p className="muted">Give each parent a private link. It shows their own children’s attendance, report cards and fee balance, with no account needed.</p>
        </div>
        {list && <button className="primary" onClick={() => open()}>Add parent</button>}
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!list ? (error ? null : <SkeletonTable rows={4} columns={4} />) : list.length === 0 ? (
        <div className="card"><EmptyState icon="contact" title="No parents yet" line="Add a parent, pick their children, then send them their link." action={{ label: 'Add parent', onClick: () => open() }} /></div>
      ) : (
        <>
        <div className="report-filters">
          <label>Search<input type="search" aria-label="Search parents" placeholder="Parent or child name" value={who} onChange={(e) => setWho(e.target.value)} /></label>
          <div className={st.filterField}>
            <span className="stat-label">Show</span>
            <Segmented label="Show parents" value={view} onChange={setView} options={[
              { value: 'all', label: `All ${all.length}` },
              { value: 'never', label: `Never opened ${never.length}`, disabled: !never.length },
              { value: 'off', label: `Link off ${off.length}`, disabled: !off.length }
            ]} />
          </div>
        </div>
        {never.length > 0 && view === 'all' && <p className="muted" role="status">{never.length} {never.length === 1 ? 'parent has' : 'parents have'} not opened their link yet. Copy it and send it again.</p>}
        {rows.length === 0 ? (
          <div className="card"><EmptyState compact icon="search" title="No parents match" line="Try another name, or clear the filters." action={{ label: 'Clear filters', onClick: () => { setWho(''); setView('all'); } }} /></div>
        ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Parent</th><th>Children</th><th className={st.wide}>Last opened</th><th>Link</th></tr></thead>
            <tbody>
              {rows.map((g) => (
                <tr key={g.id}>
                  <td><strong>{g.name}</strong><div className="muted small">{[g.email, g.phone].filter(Boolean).join(' · ')}</div></td>
                  <td>{g.children.map((c) => c.name).join(', ') || <span className="muted">None</span>} <button className="ghost" aria-label={`Change children for ${g.name}`} onClick={() => open(g)}>Change</button></td>
                  <td className={st.wide}>{g.last_viewed_at ? `${formatDate(g.last_viewed_at)} · ${g.views} views` : <span className="muted">Not yet</span>}</td>
                  <td>
                    <div className="actions">
                      {g.token ? <button aria-label={`Copy link for ${g.name}`} onClick={() => copy(g)}>Copy link</button> : <span className="badge">Switched off</span>}
                      <button className="ghost" aria-label={`New link for ${g.name}`} disabled={busy} onClick={() => relink(g, false)}>New link</button>
                      {g.token && <button className="ghost" aria-label={`Switch off link for ${g.name}`} disabled={busy} onClick={() => relink(g, true)}>Switch off</button>}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          <p className="muted small" aria-live="polite">{rows.length} of {all.length} parents shown</p>
        </div>
        )}
        </>
      )}

      {editing && (
        <Modal title={editing.id ? `Children of ${editing.name}` : 'Add parent'} onClose={() => setEditing(null)}>
          <form className="stack" onSubmit={save}>
            {!editing.id && (
              <>
                <label>Name<input required autoFocus value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
                <div className="form-grid">
                  <label>Email<input type="email" value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
                  <label>Phone<input value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
                </div>
              </>
            )}
            <fieldset className="stack">
              <legend>Children</legend>
              <input aria-label="Find a student" placeholder="Find a student" value={find} onChange={(e) => setFind(e.target.value)} />
              <div className="stack" style={{ maxHeight: '16rem', overflow: 'auto' }}>
                {shown.length === 0 && <p className="muted small">No students found.</p>}
                {shown.map((s) => (
                  <label key={s.contact_id} className="checkbox">
                    <input type="checkbox" checked={children.includes(s.contact_id)}
                      onChange={(e) => setChildren(e.target.checked ? [...children, s.contact_id] : children.filter((id) => id !== s.contact_id))} />
                    {s.name} <span className="muted small">{s.klass}</span>
                  </label>
                ))}
              </div>
            </fieldset>
            <div className="actions"><button type="button" onClick={() => setEditing(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
