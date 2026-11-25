import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import SchedulerNav from '@/components/SchedulerNav';
import PatientForm from '@/components/ClinicPatientForm';
import { SkeletonTable } from '@/components/Skeleton';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import s from '@/styles/scheduler.module.css';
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

  const [searching, setSearching] = useState(false);
  const [searched, setSearched] = useState('');
  const load = (term = search) => {
    setSearching(true);
    return clinic<any[]>('patients_list', { p_search: term || null, p_kind: kind || null, p_archived: false })
      .then((list) => { setRows(list); setListError(''); setSearched(term); })
      .catch((err) => setListError(err.message))
      .finally(() => setSearching(false));
  };
  const clearFilters = () => { setSearch(''); setKind(''); if (!kind) load(''); };
  const vaccinesDue = Number(overview?.vaccines_due || 0);
  const samplesOpen = Number(overview?.samples_open || 0);
  const allergies = rows?.filter((row) => row.has_allergies).length || 0;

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
        {(vaccinesDue > 0 || samplesOpen > 0) && (
          <section className={s.attention} aria-labelledby="pat-attention">
            <h2 id="pat-attention"><Icon name="warn" size={16} />Needs attention</h2>
            <ul>
              {vaccinesDue > 0 && <li><span className={s.num}>{vaccinesDue}</span> {vaccinesDue === 1 ? 'vaccine is' : 'vaccines are'} due in the next 30 days. <Link href="/dashboard/scheduler/follow-up">See follow-up</Link></li>}
              {samplesOpen > 0 && <li><span className={s.num}>{samplesOpen}</span> lab {samplesOpen === 1 ? 'sample is' : 'samples are'} still in progress. <Link href="/dashboard/scheduler/lab">Open the lab</Link></li>}
            </ul>
          </section>
        )}
        <div className="stats">
          <Stat label="Patients" value={<span className={s.num}>{overview?.patients ?? 0}</span>} />
          <Stat label="Animals" value={<span className={s.num}>{overview?.animals ?? 0}</span>} />
          <Stat label="Vaccines due in 30 days" value={<span className={s.num}>{vaccinesDue}</span>} tone={vaccinesDue ? 'warn' : undefined} />
          <Stat label="Samples in progress" value={<span className={s.num}>{samplesOpen}</span>} href="/dashboard/scheduler/lab" />
        </div>
        <form className={`${s.searchRow} ${s.phoneTargets}`} role="search" onSubmit={(e) => { e.preventDefault(); load(); }}>
          <input type="search" aria-label="Search patients by name, owner or microchip" placeholder="Search by name, owner or microchip" value={search} onChange={(e) => setSearch(e.target.value)} />
          <Segmented label="Show" value={kind} onChange={setKind} options={[{ value: '', label: 'All' }, { value: 'person', label: 'People' }, { value: 'animal', label: 'Animals' }]} />
          <button disabled={searching} aria-busy={searching}>{searching ? 'Searching…' : 'Search'}</button>
          {(searched || kind) && <button type="button" className="link" onClick={clearFilters}>Clear filters</button>}
        </form>
        <ErrorNotice message={listError} onRetry={() => load()} />
        <p className="sr-only" role="status" aria-live="polite">{rows ? `${rows.length} ${rows.length === 1 ? 'patient' : 'patients'} shown${allergies ? `, ${allergies} with allergies` : ''}` : ''}</p>
        {!rows && !listError && <div role="status" aria-label="Loading patients"><SkeletonTable rows={5} columns={4} /></div>}
        {rows && <div className="card table-wrap">
          <table>
            <thead><tr><th>Patient</th><th className={s.hidePhone}>Age</th><th>Contact or owner</th><th className={s.hidePhone}>Last visit</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {rows.length === 0 && (
                <tr><td colSpan={5}>{searched || kind ? (
                  <EmptyState compact icon="search" title="No patients match" line="Try another name, owner or microchip number."
                    action={{ label: 'Clear filters', onClick: clearFilters }} />
                ) : (
                  <EmptyState compact icon="scheduler" title="No patients yet"
                    line="Add a patient, or a pet with its owner, to start their record."
                    action={overview?.can_write ? { label: 'Add a patient', onClick: () => setAdding(true) } : undefined} />
                )}</td></tr>
              )}
              {rows.map((row) => (
                <tr key={row.id}>
                  <td className="wrap">
                    <Link href={`/dashboard/scheduler/patient?id=${row.id}`}><strong>{row.name}</strong></Link>
                    {row.kind === 'animal' && <div className="muted">{[row.species, row.breed].filter(Boolean).join(', ') || 'Animal'}</div>}
                    {row.has_allergies && <span className="badge overdue">Allergies</span>}
                  </td>
                  <td className={s.hidePhone}>{ageText(row.date_of_birth) || '—'}</td>
                  <td>{row.contact_name || '—'}{row.contact_phone && <div className="muted">{row.contact_phone}</div>}</td>
                  <td className={s.hidePhone}>{dateText(row.last_visit)}</td>
                  <td><Link href={`/dashboard/scheduler/patient?id=${row.id}`} aria-label={`Open ${row.name}`}>Open</Link></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>}
      </ClinicGate>
      {adding && <PatientForm onClose={() => setAdding(false)} onSaved={(id) => router.push(`/dashboard/scheduler/patient?id=${id}`)} />}
    </div>
  );
}

