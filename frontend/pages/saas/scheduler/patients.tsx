import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import SchedulerNav from '@/components/SchedulerNav';
import PatientForm from '@/components/ClinicPatientForm';
import { ClinicGate, ageText, clinic, dateText, useClinicOverview } from '@/components/ClinicKit';

export default function Patients() {
  return <AppShell><PatientList /></AppShell>;
}

function PatientList() {
  const router = useRouter();
  const { overview, error } = useClinicOverview();
  const [rows, setRows] = useState<any[] | null>(null);
  const [search, setSearch] = useState('');
  const [kind, setKind] = useState('');
  const [adding, setAdding] = useState(false);
  const [listError, setListError] = useState('');

  const load = (term = search) =>
    clinic<any[]>('patients_list', { p_search: term || null, p_kind: kind || null, p_archived: false })
      .then((list) => { setRows(list); setListError(''); })
      .catch((err) => setListError(err.message));

  useEffect(() => {
    if (overview?.level) load();
  }, [overview?.level, kind]);

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div><h1>Patients</h1><p className="muted">Medical records for people and animals. Only people with clinical access can see this page, and every record opened is logged.</p></div>
        {overview?.can_write && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} />Add a patient</button>}
      </div>
      <ClinicGate overview={overview} error={error}>
        <div className="stats">
          <div className="card"><div className="stat-label">Patients</div><div className="stat-value">{overview?.patients ?? 0}</div></div>
          <div className="card"><div className="stat-label">Animals</div><div className="stat-value">{overview?.animals ?? 0}</div></div>
          <div className="card"><div className="stat-label">Vaccines due in 30 days</div><div className="stat-value">{overview?.vaccines_due ?? 0}</div></div>
          <div className="card"><div className="stat-label">Samples in progress</div><div className="stat-value">{overview?.samples_open ?? 0}</div></div>
        </div>
        <form className="row-actions" onSubmit={(e) => { e.preventDefault(); load(); }}>
          <input type="search" placeholder="Search by name, owner or microchip" value={search} onChange={(e) => setSearch(e.target.value)} style={{ minWidth: 260 }} />
          <select value={kind} onChange={(e) => setKind(e.target.value)} aria-label="Show">
            <option value="">People and animals</option>
            <option value="person">People</option>
            <option value="animal">Animals</option>
          </select>
          <button>Search</button>
        </form>
        {listError && <p className="error">{listError}</p>}
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Patient</th><th>Age</th><th>Contact or owner</th><th>Last visit</th><th /></tr></thead>
            <tbody>
              {rows && rows.length === 0 && (
                <tr><td colSpan={5}><EmptyState compact icon="scheduler" title={search ? 'No patients match' : 'No patients yet'}
                  line="Add a patient, or a pet with its owner, to start their record."
                  action={overview?.can_write ? { label: 'Add a patient', onClick: () => setAdding(true) } : undefined} /></td></tr>
              )}
              {rows?.map((row) => (
                <tr key={row.id}>
                  <td className="wrap">
                    <Link href={`/saas/scheduler/patient?id=${row.id}`}><strong>{row.name}</strong></Link>
                    {row.kind === 'animal' && <div className="muted">{[row.species, row.breed].filter(Boolean).join(', ') || 'Animal'}</div>}
                    {row.has_allergies && <span className="badge overdue">Allergies</span>}
                  </td>
                  <td>{ageText(row.date_of_birth) || '—'}</td>
                  <td>{row.contact_name || '—'}{row.contact_phone && <div className="muted">{row.contact_phone}</div>}</td>
                  <td>{dateText(row.last_visit)}</td>
                  <td><Link href={`/saas/scheduler/patient?id=${row.id}`}>Open</Link></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </ClinicGate>
      {adding && <PatientForm onClose={() => setAdding(false)} onSaved={(id) => router.push(`/saas/scheduler/patient?id=${id}`)} />}
    </div>
  );
}

