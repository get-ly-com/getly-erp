import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import SchoolNav from '@/components/SchoolNav';
import { LoadState } from '@/components/SectorKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Teachers on the timetable linked to their staff records in HR, so pay, leave and contracts live in one place.
export default function TeachersHr() {
  return <AppShell><TeachersApp /></AppShell>;
}

function TeachersApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(() => rpc('learning', 'school_teacher_hr').then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), []);
  useEffect(() => { load(); }, [load]);
  const act = (task: () => Promise<any>, done: (r: any) => string, fail: string) => run(async () => {
    try { const r = await task(); toast.success(done(r)); await load(); } catch (err: any) { toast.error(fail, { detail: err.message }); }
  });
  const suggestions = data ? data.teachers.filter((t: any) => t.suggested).length : 0;
  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div><h1>Teachers and HR</h1><p className="muted">Link each teacher on the timetable to their staff record in <Link href="/saas/hr">HR</Link>. Owners and admins only.</p></div>
        {suggestions > 0 && <button className="primary" disabled={busy} onClick={() => act(() => rpc('learning', 'school_teacher_link_auto'), (r) => `${r.linked} teachers linked`, 'Could not link')}>Link {suggestions} matches</button>}
      </div>
      <LoadState error={error} data={data} reload={load} what="Teachers">
        {data && (
          <section className="card">
            {data.teachers.length === 0 ? <p className="muted">No teachers yet. Add them on the Timetable page.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Teacher</th><th>Staff record</th><th /></tr></thead>
                <tbody>{data.teachers.map((t: any) => (
                  <tr key={t.id}>
                    <td>{t.name}<div className="muted small">{t.email || ''}</div></td>
                    <td>
                      <select aria-label={`Staff record for ${t.name}`} value={t.employee_id || ''} disabled={busy}
                        onChange={(e) => act(() => rpc('learning', 'school_teacher_link', { p_teacher: t.id, p_employee: e.target.value || null }), () => (e.target.value ? 'Linked' : 'Unlinked'), 'Could not link')}>
                        <option value="">Not linked</option>
                        {data.employees.filter((x: any) => !x.linked || x.id === t.employee_id).map((x: any) => <option key={x.id} value={x.id}>{x.name}{x.job_title ? `, ${x.job_title}` : ''}</option>)}
                      </select>
                      {t.suggested && <div className="muted small">Looks like {t.suggested.name}</div>}
                    </td>
                    <td>{t.employee_id && <Link href={`/saas/hr/employee/${t.employee_id}`}>Open staff record</Link>}</td>
                  </tr>
                ))}</tbody>
              </table></div>
            )}
          </section>
        )}
      </LoadState>
    </div>
  );
}
