import { useRouter } from 'next/router';
import st from '@/styles/school.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import SchoolNav, { className, Overview } from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// The daily register for one class, and an absence report across classes
export default function Attendance() {
  return <AppShell><AttendanceApp /></AppShell>;
}

type Row = { contact_id: string; name: string; roll_no: string | null; status: string | null; note: string | null };
const STATUSES = [['present', 'Present'], ['absent', 'Absent'], ['late', 'Late'], ['excused', 'Excused']] as const;
const daysAgo = (n: number) => { const d = new Date(); d.setDate(d.getDate() - n); return d.toISOString().slice(0, 10); };

function AttendanceApp() {
  const router = useRouter();
  const [overview, setOverview] = useState<Overview | null>(null);
  const [classId, setClassId] = useState('');
  const [day, setDay] = useState(today());
  const [rows, setRows] = useState<Row[] | null>(null);
  const [changes, setChanges] = useState<Record<string, { status: string; note: string }>>({});
  const [error, setError] = useState('');
  const [range, setRange] = useState({ from: daysAgo(30), to: today() });
  const [report, setReport] = useState<any[] | null>(null);
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc<Overview>('learning', 'school_overview').then((data) => {
      setOverview(data);
      const wanted = typeof router.query.class === 'string' ? router.query.class : '';
      const active = data.classes.filter((c) => c.is_active);
      setClassId(active.some((c) => c.id === wanted) ? wanted : active[0]?.id || '');
    }).catch((err) => setError(err.message));
  }, [router.query.class]);

  const loadRegister = async () => {
    if (!classId) return;
    try {
      setRows(null);
      setRows(await rpc<Row[]>('learning', 'school_register', { p_class: classId, p_day: day }));
      setChanges({});
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { loadRegister(); }, [classId, day]);

  const loadReport = async () => {
    try { setReport(await rpc<any[]>('learning', 'school_absence_report', { p_from: range.from, p_to: range.to, p_class: null })); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { if (overview) loadReport(); }, [overview, range.from, range.to]);

  const statusOf = (r: Row) => changes[r.contact_id]?.status ?? r.status ?? '';
  const noteOf = (r: Row) => changes[r.contact_id]?.note ?? r.note ?? '';
  const change = (r: Row, patch: Partial<{ status: string; note: string }>) =>
    setChanges({ ...changes, [r.contact_id]: { status: statusOf(r), note: noteOf(r), ...patch } });

  const save = (allPresent: boolean) => run(async () => {
    try {
      const marks = Object.entries(changes).filter(([, v]) => v.status).map(([contact_id, v]) => ({ contact_id, status: v.status, note: v.note }));
      const n = await rpc<number>('learning', 'school_mark_attendance', { p_class: classId, p_day: day, p_marks: marks, p_all_present: allPresent });
      toast.success('Register saved', { detail: `${n} ${n === 1 ? 'student' : 'students'} marked for ${formatDate(day)}.` });
      await loadRegister();
      await loadReport();
    } catch (err: any) {
      toast.error('Could not save the register', { detail: err.message });
    }
  });

  const unmarked = rows ? rows.filter((r) => !statusOf(r)).length : 0;
  const absent = (report || []).filter((r) => Number(r.absent) > 0);

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Attendance</h1>
          <p className="muted">Mark the register for a class. Mark everyone present in one click, then change the few who are away.</p>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => window.location.reload()} />}

      {overview && overview.classes.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="No classes yet" line="Add a class and its students first." action={{ label: 'Go to classes', href: '/dashboard/school' }} /></div>
      ) : (
        <div className="card stack">
          <div className="form-grid">
            <label>Class
              <select value={classId} onChange={(e) => setClassId(e.target.value)}>
                {(overview?.classes || []).filter((c) => c.is_active).map((c) => <option key={c.id} value={c.id}>{className(c)}</option>)}
              </select>
            </label>
            <label>Day<input type="date" max={today()} value={day} onChange={(e) => setDay(e.target.value)} /></label>
          </div>

          {!rows ? <SkeletonTable rows={6} columns={3} /> : rows.length === 0 ? <p className="muted">This class has no students yet.</p> : (
            <>
              <div className="actions">
                <button className="primary" disabled={busy} onClick={() => save(true)}>
                  {unmarked ? `Mark the other ${unmarked} present and save` : 'Save register'}
                </button>
                {unmarked > 0 && <button disabled={busy || !Object.keys(changes).length} onClick={() => save(false)}>Save only my changes</button>}
              </div>
              <p className="muted small" role="status" aria-live="polite">
                {STATUSES.map(([value, label]) => `${label} ${rows.filter((r) => statusOf(r) === value).length}`).join(' · ')}{unmarked ? ` · Not marked ${unmarked}` : ''}
              </p>
              <div className="table-wrap">
                <table>
                  <thead><tr><th className={st.wide}>Roll</th><th>Student</th><th>Status</th><th>Note</th></tr></thead>
                  <tbody>
                    {rows.map((r) => (
                      <tr key={r.contact_id}>
                        <td className={st.wide}>{r.roll_no || '—'}</td>
                        <td><strong>{r.name}</strong></td>
                        <td>
                          <div className="actions" role="radiogroup" aria-label={`Attendance for ${r.name}`}>
                            {STATUSES.map(([value, label]) => (
                              <button key={value} type="button" role="radio" aria-checked={statusOf(r) === value}
                                className={statusOf(r) === value ? (value === 'present' ? 'primary' : 'danger') : 'ghost'}
                                onClick={() => change(r, { status: value })}>{label}</button>
                            ))}
                          </div>
                        </td>
                        <td><input aria-label={`Note for ${r.name}`} value={noteOf(r)} onChange={(e) => change(r, { note: e.target.value })} placeholder="Optional" /></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </>
          )}
        </div>
      )}

      <div className="card stack">
        <div className="page-head">
          <div><h2>Absence report</h2><p className="muted">Students with absences in this period, most absent first.</p></div>
          <div className="form-grid">
            <label>From<input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
            <label>To<input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
          </div>
        </div>
        {!report ? <SkeletonTable rows={4} columns={5} /> : absent.length === 0 ? <p className="muted">No absences in this period.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Student</th><th className={st.wide}>Class</th><th className={`num ${st.wide}`}>Days marked</th><th className="num">Absent</th><th className={`num ${st.wide}`}>Late</th><th className="num">Attendance</th><th className={st.wide}>Days away</th></tr></thead>
              <tbody>
                {absent.map((r) => (
                  <tr key={`${r.class_id}-${r.contact_id}`}>
                    <td><strong>{r.name}</strong></td>
                    <td className={st.wide}>{r.class}</td>
                    <td className={`num ${st.wide}`}>{r.days}</td>
                    <td className="num">{r.absent}</td>
                    <td className={`num ${st.wide}`}>{r.late}</td>
                    <td className="num">{r.rate === null ? '—' : Number(r.rate) < 90 ? <span className="badge overdue">{Number(r.rate)}% low</span> : `${Number(r.rate)}%`}</td>
                    <td className={`small muted ${st.wide}`}>{(r.absent_days as string[]).slice(-5).map(formatDate).join(', ')}{r.absent_days.length > 5 ? '…' : ''}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </div>
  );
}
