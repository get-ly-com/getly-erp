import { useCallback, useEffect, useMemo, useState } from 'react';
import st from '@/styles/school.module.css';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import AppShell from '@/components/AppShell';
import Modal from '@/components/Modal';
import SchoolNav from '@/components/SchoolNav';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { confirmDialog } from '@/components/ConfirmDialog';
import { useSort, SortTh } from '@/components/AccountingKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Online admissions: a form parents fill in from the school's website, entrance tests, offers, and enrolling in one step.
export default function Admissions() {
  return <AppShell><AdmissionsApp /></AppShell>;
}

const STATUS: Record<string, { label: string; badge: string }> = {
  new: { label: 'New', badge: 'pending' }, test_booked: { label: 'Test booked', badge: 'pending' }, offered: { label: 'Place offered', badge: 'active' },
  rejected: { label: 'Not offered', badge: 'closed' }, enrolled: { label: 'Enrolled', badge: 'paid' }, withdrawn: { label: 'Withdrawn', badge: 'closed' }
};
const iso = (v?: string) => (v ? new Date(v).toISOString() : '');

function AdmissionsApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [settings, setSettings] = useState<Record<string, any> | null>(null);
  const [open, setOpen] = useState<any>(null);
  const [form, setForm] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();
  const [stage, setStage] = useState<'open' | 'new' | 'enrolled' | 'all'>('open');
  const load = useCallback(() => rpc('learning', 'school_admissions').then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), []);
  useEffect(() => { load(); }, [load]);
  const act = (task: () => Promise<any>, done: string, fail: string, after?: () => void) => run(async () => {
    try { await task(); toast.success(done); after?.(); await load(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });
  const link = data?.settings?.token && typeof window !== 'undefined' ? `${window.location.origin}/admissions/${data.settings.token}` : '';
  const show = (a: any) => { setOpen(a); setForm({ status: a.status, test_at: a.test_at ? a.test_at.slice(0, 16) : '', test_score: a.test_score ?? '', test_max: a.test_max ?? '', test_notes: a.test_notes || '', class_id: '', roll_no: '' }); };

  const apps: any[] = data?.applications || [];
  const inStage = (key: string) => apps.filter((a) => (key === 'open' ? ['new', 'test_booked', 'offered'].includes(a.status) : a.status === key));
  const [query, setQuery] = useState('');
  const staged = stage === 'all' ? apps : inStage(stage);
  const searched = useMemo(() => {
    const q = query.trim().toLowerCase();
    return q ? staged.filter((a) => [a.number, a.child_name, a.parent_name, a.email, a.phone, a.applying_for].some((v) => String(v || '').toLowerCase().includes(q))) : staged;
  }, [staged, query]);
  const { sorted: listed, sort, toggle } = useSort(searched, (a, key) => (key === 'test' ? (a.test_score ?? null) : a[key]));
  const saveSettings = async () => {
    if (settings?.new_link && !(await confirmDialog('Make a new form link? The old link stops working for anyone who already has it.', { confirmLabel: 'Make new link' }))) return;
    act(() => rpc('learning', 'school_admission_settings_save', { p_data: settings }), 'Saved', 'Could not save', () => setSettings(null));
  };
  const saveApplication = async () => {
    if (open && ['rejected', 'withdrawn'].includes(form.status) && form.status !== open.status
      && !(await confirmDialog(`Mark ${open.child_name}'s application as ${STATUS[form.status].label.toLowerCase()}? It leaves the in-progress list.`, { confirmLabel: STATUS[form.status].label }))) return;
    act(() => rpc('learning', 'school_application_update', { p_id: open.id, p_data: { ...form, test_at: iso(form.test_at), class_id: undefined, roll_no: undefined } }), 'Application updated', 'Could not update', () => setOpen(null));
  };
  const fresh = inStage('new').length;
  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div><h1>Admissions</h1><p className="muted">Parents apply online. Book an entrance test, record the score, offer a place and enrol the child (with their parent link) in one step.</p></div>
        {data?.can_admin && <button onClick={() => setSettings({ is_open: data.settings?.is_open ?? true, intro: data.settings?.intro || '', grades: data.settings?.grades || '' })}>{data.settings ? 'Form settings' : 'Turn on online admissions'}</button>}
      </div>
      {error ? <ErrorNotice title="Admissions didn’t load" message={error} onRetry={load} />
        : !data ? <div role="status" aria-label="Loading admissions"><SkeletonTable rows={5} columns={6} /></div>
        : (
          <>
            {link && (
              <section className="card stack">
                <p>Application form {data.settings.is_open ? <span className="badge active">Open</span> : <span className="badge closed">Closed</span>}: put this link on your website or send it to parents.</p>
                <code style={{ wordBreak: 'break-all' }}>{link}</code>
              </section>
            )}
            <section className="card">
              {apps.length === 0 ? (
                <EmptyState compact icon="docs" title="No applications yet" line={link ? 'Share the form link above with parents. New applications show up here.' : 'Turn on online admissions to get a form link for parents.'} />
              ) : (
                <>
                <div className="page-head">
                  <p className="muted" role="status" aria-live="polite">{fresh ? `${fresh} new ${fresh === 1 ? 'application' : 'applications'} to review.` : 'No new applications waiting.'}</p>
                  <Segmented label="Show applications" size="sm" value={stage} onChange={setStage} options={[
                    { value: 'open', label: `In progress ${inStage('open').length}` },
                    { value: 'new', label: `New ${fresh}` },
                    { value: 'enrolled', label: `Enrolled ${inStage('enrolled').length}` },
                    { value: 'all', label: `All ${apps.length}` }
                  ]} />
                </div>
                <label className="muted small">Find an application<input type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Child, parent, number or phone" /></label>
                {listed.length === 0 ? (query
                  ? <EmptyState compact icon="search" title="No applications match" line={`Nothing at this stage matches “${query}”.`} action={{ label: 'Clear search', onClick: () => setQuery('') }} />
                  : <EmptyState compact icon="search" title="None at this stage" line="Try another stage." action={{ label: 'Show all', onClick: () => setStage('all') }} />
                ) : (
                <div className="table-wrap"><table>
                  <thead><tr><SortTh className={st.wide} sortKey="number" sort={sort} onSort={toggle}>#</SortTh><SortTh sortKey="child_name" sort={sort} onSort={toggle}>Child</SortTh><SortTh className={st.wide} sortKey="applying_for" sort={sort} onSort={toggle}>For</SortTh><SortTh className={st.wide} sortKey="parent_name" sort={sort} onSort={toggle}>Parent</SortTh><SortTh className={st.wide} sortKey="test" sort={sort} onSort={toggle} numeric>Test</SortTh><SortTh sortKey="status" sort={sort} onSort={toggle}>Status</SortTh><SortTh className={st.wide} sortKey="created_at" sort={sort} onSort={toggle}>Applied</SortTh></tr></thead>
                  <tbody>{listed.map((a: any) => (
                    <tr key={a.id} onClick={() => show(a)} tabIndex={0} aria-label={`Open application ${a.number}, ${a.child_name}`} className={st.clickRow}
                      onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); show(a); } }}>
                      <td className={st.wide}>{a.number}</td><td>{a.child_name}{a.date_of_birth && <div className="muted small">born {formatDate(a.date_of_birth)}</div>}</td><td className={st.wide}>{a.applying_for || '—'}</td>
                      <td className={st.wide}>{a.parent_name}<div className="muted small">{[a.email, a.phone].filter(Boolean).join(', ')}</div></td>
                      <td className={st.wide}>{a.test_score !== null ? `${Number(a.test_score).toLocaleString()}${a.test_max ? ` / ${Number(a.test_max).toLocaleString()}` : ''}` : a.test_at ? new Date(a.test_at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : '—'}</td>
                      <td><span className={`badge ${STATUS[a.status].badge}`}>{STATUS[a.status].label}</span>{a.class && <div className="muted small">{a.class}</div>}</td>
                      <td className={st.wide}>{formatDate(a.created_at)}</td>
                    </tr>
                  ))}</tbody>
                </table></div>
                )}
                </>
              )}
            </section>
          </>
        )}

      {settings && (
        <Modal title="Online admissions" onClose={() => setSettings(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); saveSettings(); }}>
            <label className="checkbox"><input type="checkbox" checked={!!settings.is_open} onChange={(e) => setSettings({ ...settings, is_open: e.target.checked })} />Taking applications</label>
            <label>Welcome text<textarea rows={3} value={settings.intro} onChange={(e) => setSettings({ ...settings, intro: e.target.value })} placeholder="Admissions for the new school year are open…" /></label>
            <label>Classes parents can apply for<input value={settings.grades} onChange={(e) => setSettings({ ...settings, grades: e.target.value })} placeholder="Nursery, Grade 1, Grade 2" /></label>
            <label className="checkbox"><input type="checkbox" checked={!!settings.new_link} onChange={(e) => setSettings({ ...settings, new_link: e.target.checked ? 'true' : '' })} />Make a new link (the old one stops working)</label>
            <div className="actions"><button className="primary" disabled={busy}>Save</button><button type="button" className="ghost" onClick={() => setSettings(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}

      {open && (
        <Modal title={`Application ${open.number}: ${open.child_name}`} onClose={() => setOpen(null)}>
          <div className="stack">
            <p className="muted">{[open.applying_for && `For ${open.applying_for}`, open.previous_school && `from ${open.previous_school}`, open.address].filter(Boolean).join(' · ')}</p>
            {open.notes && <p>{open.notes}</p>}
            {data?.can_admin && open.status !== 'enrolled' && (
              <>
                <form className="form-grid" onSubmit={(e) => { e.preventDefault(); saveApplication(); }}>
                  <label>Stage<select value={form.status} onChange={(e) => setForm({ ...form, status: e.target.value })}>
                    {['new', 'test_booked', 'offered', 'rejected', 'withdrawn'].map((s) => <option key={s} value={s}>{STATUS[s].label}</option>)}
                  </select></label>
                  <label>Entrance test<input type="datetime-local" value={form.test_at} onChange={(e) => setForm({ ...form, test_at: e.target.value })} /></label>
                  <label>Score<input type="number" inputMode="decimal" min="0" step="0.5" value={form.test_score} onChange={(e) => setForm({ ...form, test_score: e.target.value })} /></label>
                  <label>Out of<input type="number" inputMode="decimal" min="0" step="0.5" value={form.test_max} onChange={(e) => setForm({ ...form, test_max: e.target.value })} /></label>
                  <label>Test notes<input value={form.test_notes} onChange={(e) => setForm({ ...form, test_notes: e.target.value })} /></label>
                  <div className="actions"><button disabled={busy}>Save</button></div>
                </form>
                {!['rejected', 'withdrawn'].includes(open.status) && (
                  <form className="form-grid" onSubmit={(e) => { e.preventDefault(); act(() => rpc('learning', 'school_application_enrol', { p_id: open.id, p_class: form.class_id, p_roll_no: form.roll_no || null }), `${open.child_name} enrolled. The parent is added with their own parent link.`, 'Could not enrol', () => setOpen(null)); }}>
                    <label>Enrol in class<select required value={form.class_id} onChange={(e) => setForm({ ...form, class_id: e.target.value })}><option value="">Choose</option>{data.classes.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
                    <label>Roll number<input value={form.roll_no} onChange={(e) => setForm({ ...form, roll_no: e.target.value })} /></label>
                    <div className="actions"><button className="primary" disabled={busy}>Enrol</button></div>
                  </form>
                )}
              </>
            )}
          </div>
        </Modal>
      )}
    </div>
  );
}
