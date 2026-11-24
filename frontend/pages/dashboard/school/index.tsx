import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Stat from '@/components/ui/Stat';
import Segmented from '@/components/ui/Segmented';
import st from '@/styles/school.module.css';
import Modal from '@/components/Modal';
import SchoolNav, { className, Overview } from '@/components/SchoolNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { plural } from '@/lib/format';

// Classes and sections, plus the terms and subjects report cards use. Students are CRM contacts.
export default function School() {
  return <AppShell><SchoolApp /></AppShell>;
}

function SchoolApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<'class' | 'term' | 'subject' | null>(null);
  const [form, setForm] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'active' | 'unmarked' | 'archived'>('active');

  const load = async () => {
    try {
      setData(await rpc<Overview>('learning', 'school_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const open = (kind: 'class' | 'term' | 'subject') => { setForm(kind === 'subject' ? { max_marks: '100' } : {}); setEditing(kind); };
  const set = (key: string) => (e: { target: { value: string } }) => setForm({ ...form, [key]: e.target.value });

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const fn = editing === 'class' ? 'school_save_class' : editing === 'term' ? 'school_save_term' : 'school_save_subject';
        await rpc('learning', fn, { p_data: form });
        toast.success(editing === 'class' ? 'Class added' : editing === 'term' ? 'Term added' : 'Subject added', { detail: form.name });
        setEditing(null);
        await load();
      } catch (err: any) {
        toast.error('Could not save that', { detail: err.message });
      }
    });
  };

  const active = data?.classes.filter((c) => c.is_active) || [];
  const students = active.reduce((n, c) => n + Number(c.students), 0);
  const marked = active.reduce((n, c) => n + Number(c.marked_today), 0);
  const present = active.reduce((n, c) => n + Number(c.present_today), 0);
  const unmarked = active.filter((c) => Number(c.students) > 0 && !Number(c.marked_today));
  const archived = (data?.classes || []).filter((c) => !c.is_active);
  const query = search.trim().toLowerCase();
  const visible = (show === 'active' ? active : show === 'unmarked' ? unmarked : archived)
    .filter((c) => `${className(c)} ${c.year_label || ''} ${c.teacher || ''}`.toLowerCase().includes(query));
  const rate = marked ? Math.round((present / marked) * 100) : 0;

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Classes</h1>
          <p className="muted">Each class or section with its students. Students are contacts, so their fees run through Subscriptions and invoices like any customer.</p>
        </div>
        {data?.can_admin && <button className="primary" onClick={() => open('class')}>New class</button>}
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data ? (error ? null : <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={4} /></>) : (
        <>
          <div className="stats">
            <Stat label="In today" value={marked ? `${rate}%` : 'Not marked'} note={marked ? `${present} of ${marked} marked students` : 'No register taken yet today'} tone={marked && rate < 85 ? 'warn' : undefined} href="/dashboard/school/attendance" />
            <Stat label="Registers to take" value={unmarked.length} note={unmarked.length ? `${plural(unmarked.length, 'class', 'classes')} not marked today` : 'Every class is marked'} tone={unmarked.length ? 'warn' : 'good'} />
            <Stat label="Students" value={students} note={`in ${plural(active.length, 'class', 'classes')}`} />
          </div>

          {unmarked.length > 0 && (
            <section className={`card ${st.attention}`} aria-labelledby="school-attention">
              <h2 id="school-attention">Needs attention</h2>
              <ul>
                {unmarked.slice(0, 5).map((c) => (
                  <li key={c.id}>
                    <span className={st.dot} aria-hidden="true" />
                    <span>{className(c)} has no register yet today{c.teacher ? ` (${c.teacher})` : ''}</span>
                    <Link className="button small" href={`/dashboard/school/attendance?class=${c.id}`}>Take register</Link>
                  </li>
                ))}
              </ul>
              {unmarked.length > 5 && <button type="button" className="small" onClick={() => setShow('unmarked')}>Show all {unmarked.length}</button>}
            </section>
          )}

          {data.classes.length > 0 && (
            <div className="report-filters">
              <label>Search<input type="search" aria-label="Search classes" placeholder="Class, year or teacher" value={search} onChange={(e) => setSearch(e.target.value)} /></label>
              <div className={st.filterField}>
                <span className="stat-label">Show</span>
                <Segmented label="Show classes" value={show} onChange={setShow} options={[
                  { value: 'active', label: `Active ${active.length}` },
                  { value: 'unmarked', label: `Not marked ${unmarked.length}`, disabled: !unmarked.length },
                  { value: 'archived', label: `Archived ${archived.length}`, disabled: !archived.length }
                ]} />
              </div>
            </div>
          )}

          {data.classes.length === 0 ? (
            <div className="card">
              <EmptyState icon="docs" title="No classes yet" line="Add a class such as Grade 5, section A, then add its students."
                action={data.can_admin ? { label: 'New class', onClick: () => open('class') } : undefined} />
            </div>
          ) : visible.length === 0 ? (
            <div className="card">
              <EmptyState compact icon="search" title="No classes match" line="Try a different name, or clear the filters."
                action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('active'); } }} />
            </div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Class</th><th className={st.wide}>Year</th><th className={st.wide}>Teacher</th><th className="num">Students</th><th>Today</th><th><span className="sr-only">Register</span></th></tr></thead>
                <tbody>
                  {visible.map((c) => (
                    <tr key={c.id}>
                      <td><Link href={`/dashboard/school/class/${c.id}`}><strong>{className(c)}</strong></Link>{!c.is_active && <span className="badge"> Archived</span>}</td>
                      <td className={st.wide}>{c.year_label || '—'}</td>
                      <td className={st.wide}>{c.teacher || '—'}</td>
                      <td className="num">{c.students}</td>
                      <td>{Number(c.marked_today) ? `${c.present_today} in of ${c.marked_today}` : <span className="badge pending">Not marked</span>}</td>
                      <td><Link className={st.rowLink} href={`/dashboard/school/attendance?class=${c.id}`} aria-label={`Take register for ${className(c)}`}>Take register</Link></td>
                    </tr>
                  ))}
                </tbody>
              </table>
              <p className="muted small" aria-live="polite">{plural(visible.length, 'class', 'classes')} shown</p>
            </div>
          )}

          <div className="form-grid">
            <div className="card stack">
              <div className="page-head"><h2>Terms</h2>{data.can_admin && <button onClick={() => open('term')}>Add term</button>}</div>
              {data.terms.length === 0 ? <p className="muted">Add a term, such as Term 1, so marks and report cards have a period.</p> : (
                <ul className="stack">{data.terms.map((t) => <li key={t.id}><strong>{t.name}</strong> <span className="muted small">{t.starts_on ? `${formatDate(t.starts_on)} to ${formatDate(t.ends_on)}` : 'No dates'}</span></li>)}</ul>
              )}
            </div>
            <div className="card stack">
              <div className="page-head"><h2>Subjects</h2>{data.can_admin && <button onClick={() => open('subject')}>Add subject</button>}</div>
              {data.subjects.length === 0 ? <p className="muted">Add the subjects you give marks for, such as Maths or English.</p> : (
                <ul className="stack">{data.subjects.map((s) => <li key={s.id}><strong>{s.name}</strong> <span className="muted small">out of {Number(s.max_marks)}</span></li>)}</ul>
              )}
            </div>
          </div>
        </>
      )}

      {editing && (
        <Modal title={editing === 'class' ? 'New class' : editing === 'term' ? 'New term' : 'New subject'} onClose={() => setEditing(null)}>
          <form className="stack" onSubmit={save}>
            <label>Name<input required autoFocus value={form.name || ''} onChange={set('name')} placeholder={editing === 'class' ? 'Grade 5' : editing === 'term' ? 'Term 1' : 'Maths'} /></label>
            {editing === 'class' && (
              <div className="form-grid">
                <label>Section<input value={form.section || ''} onChange={set('section')} placeholder="A" /></label>
                <label>Year<input value={form.year_label || ''} onChange={set('year_label')} placeholder="2026-27" /></label>
                <label>Class teacher<input value={form.teacher || ''} onChange={set('teacher')} /></label>
              </div>
            )}
            {editing === 'term' && (
              <div className="form-grid">
                <label>Starts<input type="date" value={form.starts_on || ''} onChange={set('starts_on')} /></label>
                <label>Ends<input type="date" value={form.ends_on || ''} onChange={set('ends_on')} /></label>
              </div>
            )}
            {editing === 'subject' && <label>Full marks<input type="number" min="1" step="any" value={form.max_marks || ''} onChange={set('max_marks')} /></label>}
            <div className="actions"><button type="button" onClick={() => setEditing(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
