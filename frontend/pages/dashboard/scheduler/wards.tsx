import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import SchedulerNav from '@/components/SchedulerNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { ClinicGate, clinic, dateText, useClinicOverview } from '@/components/ClinicKit';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import Stat from '@/components/ui/Stat';
import { ShareBar } from '@/components/ui/DataViz';
import s from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Hospital wards: the bed board (free, occupied, cleaning), admitting a patient into a bed, and ward setup.
// Every call goes through scheduler.hosp_* functions, which use the same clinical access rules and log each read.
export default function Wards() {
  return <AppShell><WardsApp /></AppShell>;
}

type Bed = { id: string; label: string; daily_rate: number | null; is_active: boolean; state: 'free' | 'occupied' | 'cleaning' | 'out_of_service';
  stay_id: string | null; stay_number: string | null; patient_name: string | null; admitted_at: string | null };
type Ward = { id: string; name: string; kind: string | null; daily_rate: number; is_active: boolean; beds: Bed[] };
type Board = { level: string; can_write: boolean; can_manage: boolean; currency: string; wards: Ward[];
  counts: { beds: number; occupied: number; cleaning: number; free: number };
  discharged_recent: { id: string; number: string; patient_name: string; admitted_at: string; discharged_at: string; invoice_number: string | null; invoice_id: string | null }[] };

const STATE_TEXT: Record<Bed['state'], string> = { free: 'Free', occupied: 'Occupied', cleaning: 'Cleaning', out_of_service: 'Out of service' };
const STATE_STYLE: Record<Bed['state'], { background: string; border: string }> = {
  free: { background: 'var(--good-soft)', border: 'var(--good)' },
  occupied: { background: 'var(--accent-soft)', border: 'var(--accent)' },
  cleaning: { background: 'var(--warn-soft)', border: 'var(--warn)' },
  out_of_service: { background: 'var(--sunken)', border: 'var(--border-strong)' }
};

function WardsApp() {
  const router = useRouter();
  const { overview, error } = useClinicOverview();
  const [board, setBoard] = useState<Board | null>(null);
  const [loadError, setLoadError] = useState('');
  const [admitBed, setAdmitBed] = useState<Bed | null>(null);
  const [bedMenu, setBedMenu] = useState<Bed | null>(null);
  const [wardForm, setWardForm] = useState<Partial<Ward> & { add_beds?: string } | null>(null);
  const { busy, run } = useSubmit();

  const reload = () => {
    rpc<Board>('scheduler', 'hosp_board')
      .then((data) => { setBoard(data); setLoadError(''); })
      .catch((err) => setLoadError(err.message));
  };
  useEffect(() => { if (overview?.level) reload(); }, [overview?.level]);

  const hosp = <T,>(name: string, params: Record<string, unknown>) => rpc<T>('scheduler', `hosp_${name}`, params);

  const postCharges = () => run(async () => {
    try {
      const r = await hosp<{ stays: number; days_posted: number }>('post_bed_charges', {});
      toast.success('Bed charges posted', { detail: `${r.days_posted} ${r.days_posted === 1 ? 'day' : 'days'} added across ${r.stays} ${r.stays === 1 ? 'patient' : 'patients'}, up to yesterday. Days already charged are never charged again.` });
      reload();
    } catch (err: any) { toast.error('Could not post the bed charges', { detail: err.message }); }
  });

  const setStatus = (bed: Bed, status: string) => run(async () => {
    try {
      await hosp('bed_status', { p_bed: bed.id, p_status: status });
      setBedMenu(null);
      toast.success(`Bed ${bed.label} is now ${STATE_TEXT[status as Bed['state']]?.toLowerCase() || status}`);
      reload();
    } catch (err: any) { toast.error('Could not change the bed', { detail: err.message }); }
  });

  const saveWard = () => run(async () => {
    if (!wardForm) return;
    try {
      await hosp('ward_save', { p_data: { ...wardForm, beds: undefined } });
      toast.success(wardForm.id ? 'Ward saved' : 'Ward added');
      setWardForm(null);
      reload();
    } catch (err: any) { toast.error('Could not save the ward', { detail: err.message }); }
  });

  const c = board?.counts;
  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div>
          <h1>Wards and beds</h1>
          <p className="muted">See every bed at a glance, admit patients, and move them between beds. Bed days are charged to the stay and billed on one invoice at discharge.</p>
        </div>
        <div className="row-actions">
          {board?.can_write && <button disabled={busy} aria-busy={busy} onClick={async () => (await confirmDialog('Post bed charges for every patient up to yesterday? Days already charged are skipped.')) && postCharges()}>Post bed charges up to yesterday</button>}
          {board?.can_manage && <button className="primary" onClick={() => setWardForm({ name: '', daily_rate: 0, add_beds: '10' })}><Icon name="plus" size={16} />Add a ward</button>}
        </div>
      </div>
      <ClinicGate overview={overview} error={error}>
        <ErrorNotice message={loadError} onRetry={reload} />
        {!board ? (loadError ? null : <div className="card" role="status" aria-label="Loading bed board"><SkeletonTable rows={4} columns={4} /></div>) : (
          <>
            {c && c.beds > 0 && (c.free === 0 || c.cleaning > 0) && (
              <section className={`${s.attention} ${c.free === 0 ? s.danger : ''}`} aria-labelledby="ward-attention">
                <h2 id="ward-attention"><Icon name="warn" size={16} />Needs attention</h2>
                <ul>
                  {c.free === 0 && <li>No free beds. Discharge or clean a bed before the next admission.</li>}
                  {c.cleaning > 0 && <li><span className={s.num}>{c.cleaning}</span> {c.cleaning === 1 ? 'bed is' : 'beds are'} waiting to be cleaned. Open the bed to mark it free.</li>}
                </ul>
              </section>
            )}
            {c && c.beds > 0 && <p className={s.headline}><span className={s.num}>{Math.round((100 * c.occupied) / c.beds)}%</span> of beds occupied, <span className={s.num}>{c.free}</span> free now.</p>}
            <div className="stats">
              <Stat label="Beds" value={<span className={s.num}>{c?.beds ?? 0}</span>} />
              <Stat label="Occupied" value={<span className={s.num}>{c?.occupied ?? 0}</span>} />
              <Stat label="Free" value={<span className={s.num}>{c?.free ?? 0}</span>} tone={c && c.free === 0 && c.beds > 0 ? 'bad' : 'good'} />
              <Stat label="Being cleaned" value={<span className={s.num}>{c?.cleaning ?? 0}</span>} tone={c?.cleaning ? 'warn' : undefined} />
            </div>
            {c && c.beds > 0 && (
              <div className="card">
                <ShareBar title="Bed board" total={c.beds} fmt={(n) => String(n)} parts={[
                  { label: 'Occupied', amount: c.occupied, tone: 'accent' },
                  { label: 'Free', amount: c.free, tone: 'good' },
                  { label: 'Cleaning', amount: c.cleaning, tone: 'warn' },
                  { label: 'Out of service', amount: Math.max(0, c.beds - c.occupied - c.free - c.cleaning), tone: 'neutral' }
                ]} />
              </div>
            )}
            {board.wards.length === 0 ? (
              <div className="card"><EmptyState icon="scheduler" title="No wards yet" line="Add a ward with its daily bed charge and how many beds it has."
                action={board.can_manage ? { label: 'Add a ward', onClick: () => setWardForm({ name: '', daily_rate: 0, add_beds: '10' }) } : undefined} /></div>
            ) : board.wards.map((w) => (
              <section key={w.id} className="card stack">
                <div className="page-head">
                  <div>
                    <h2>{w.name} {!w.is_active && <span className="badge inactive">Closed</span>}</h2>
                    <p className="muted small">{[w.kind, `${money(w.daily_rate, board.currency)} a day`, `${w.beds.filter((b) => b.state === 'occupied').length} of ${w.beds.length} beds occupied`].filter(Boolean).join(' · ')}</p>
                  </div>
                  {board.can_manage && <button className="ghost" aria-label={`Edit ward ${w.name}`} onClick={() => setWardForm({ ...w, add_beds: '' })}>Edit ward</button>}
                </div>
                <div role="list" aria-label={`Beds in ${w.name}`} style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(140px, 1fr))', gap: 'var(--s-2)' }}>
                  {w.beds.map((b) => (
                    <button key={b.id} type="button" role="listitem" className="always"
                      style={{ textAlign: 'left', padding: '0.7rem', borderRadius: 10, border: `2px solid ${STATE_STYLE[b.state].border}`, background: STATE_STYLE[b.state].background, color: 'inherit', minHeight: 86 }}
                      onClick={() => b.state === 'occupied' ? router.push(`/dashboard/scheduler/stay?id=${b.stay_id}`) : board.can_write && (b.state === 'free' ? setAdmitBed(b) : setBedMenu(b))}
                      aria-label={`Bed ${b.label}, ${STATE_TEXT[b.state]}${b.patient_name ? `, ${b.patient_name}` : ''}`}>
                      <strong>Bed {b.label}</strong>
                      <div className="small">{STATE_TEXT[b.state]}</div>
                      {b.patient_name && <div className="small"><strong>{b.patient_name}</strong><div className="muted">since {dateText(b.admitted_at)}</div></div>}
                      {b.state === 'free' && board.can_write && <div className="small muted">Select to admit</div>}
                      {b.state === 'cleaning' && board.can_write && <div className="small muted">Select when clean</div>}
                    </button>
                  ))}
                </div>
              </section>
            ))}
            {board.discharged_recent.length > 0 && (
              <div className="card stack">
                <h2>Recently discharged</h2>
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Stay</th><th>Patient</th><th className={s.hidePhone}>Admitted</th><th>Discharged</th><th className={s.hidePhone}>Invoice</th></tr></thead>
                    <tbody>
                      {board.discharged_recent.map((d) => (
                        <tr key={d.id}>
                          <td><Link href={`/dashboard/scheduler/stay?id=${d.id}`}>{d.number}</Link></td>
                          <td>{d.patient_name}</td><td className={s.hidePhone}>{dateText(d.admitted_at)}</td><td>{dateText(d.discharged_at)}</td>
                          <td className={s.hidePhone}>{d.invoice_id ? <Link href={`/dashboard/accounting/invoice/${d.invoice_id}`}>{d.invoice_number}</Link> : '—'}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </div>
            )}
          </>
        )}
      </ClinicGate>

      {admitBed && <AdmitForm bed={admitBed} onClose={() => setAdmitBed(null)} onDone={(id) => router.push(`/dashboard/scheduler/stay?id=${id}`)} />}

      {bedMenu && (
        <Modal title={`Bed ${bedMenu.label}`} onClose={() => setBedMenu(null)}>
          <p>This bed is <strong>{STATE_TEXT[bedMenu.state].toLowerCase()}</strong>.</p>
          <div className="actions">
            {bedMenu.state !== 'free' && <button className="primary" disabled={busy} onClick={() => setStatus(bedMenu, 'free')}>Mark as clean and free</button>}
            {bedMenu.state !== 'out_of_service' && <button disabled={busy} onClick={async () => (await confirmDialog(`Take bed ${bedMenu.label} out of service? Nobody can be admitted into it until it is marked free.`)) && setStatus(bedMenu, 'out_of_service')}>Take out of service</button>}
            <button className="ghost" onClick={() => setBedMenu(null)}>Close</button>
          </div>
        </Modal>
      )}

      {wardForm && (
        <Modal title={wardForm.id ? 'Edit ward' : 'Add a ward'} onClose={() => setWardForm(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); saveWard(); }}>
            <div className="form-grid">
              <label>Name<input required value={wardForm.name || ''} onChange={(e) => setWardForm({ ...wardForm, name: e.target.value })} placeholder="General ward" /></label>
              <label>Type<input value={wardForm.kind || ''} onChange={(e) => setWardForm({ ...wardForm, kind: e.target.value })} placeholder="Medical, surgical, ICU…" /></label>
              <label>Daily bed charge<input type="number" min="0" step="0.01" value={wardForm.daily_rate ?? 0} onChange={(e) => setWardForm({ ...wardForm, daily_rate: e.target.value as any })} /></label>
              <label>{wardForm.id ? 'Add more beds' : 'Number of beds'}<input type="number" min="0" max="200" value={wardForm.add_beds || ''} onChange={(e) => setWardForm({ ...wardForm, add_beds: e.target.value })} /></label>
              {wardForm.id && <label className="checkbox"><input type="checkbox" checked={wardForm.is_active !== false} onChange={(e) => setWardForm({ ...wardForm, is_active: e.target.checked })} />Ward is open</label>}
            </div>
            <p className="muted small">Beds are numbered after the last bed number. A changed charge applies to new admissions and transfers; patients already in a bed keep the rate they came in on.</p>
            <div className="actions"><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button><button type="button" className="ghost" onClick={() => setWardForm(null)}>Cancel</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function AdmitForm({ bed, onClose, onDone }: { bed: Bed; onClose: () => void; onDone: (stayId: string) => void }) {
  const [search, setSearch] = useState('');
  const [patients, setPatients] = useState<{ id: string; name: string; contact_name: string | null; date_of_birth: string | null }[]>([]);
  const [patient, setPatient] = useState('');
  const [reason, setReason] = useState('');
  const [doctor, setDoctor] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    const t = setTimeout(() => {
      clinic<any[]>('patients_list', { p_search: search || null, p_kind: null, p_archived: false }).then(setPatients).catch(() => setPatients([]));
    }, 250);
    return () => clearTimeout(t);
  }, [search]);

  const admit = () => run(async () => {
    try {
      const r = await rpc<{ stay_id: string; number: string }>('scheduler', 'hosp_admit', { p_patient: patient, p_bed: bed.id, p_data: { reason, doctor } });
      toast.success(`Admitted, stay ${r.number}`);
      onDone(r.stay_id);
    } catch (err: any) { toast.error('Could not admit the patient', { detail: err.message }); }
  });

  return (
    <Modal title={`Admit into bed ${bed.label}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); if (patient) admit(); }}>
        <p className="sr-only" role="status" aria-live="polite">{patients.length} patients found</p>
        <label>Find the patient<input type="search" autoFocus value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Name of patient or contact" /></label>
        <div className="table-wrap" style={{ maxHeight: 220, overflow: 'auto' }}>
          <table>
            <tbody>
              {patients.length === 0 && <tr><td className="muted">No patients match. <Link href="/dashboard/scheduler/patients">Add the patient first</Link>.</td></tr>}
              {patients.map((p) => (
                <tr key={p.id}>
                  <td><label className="checkbox"><input type="radio" name="patient" checked={patient === p.id} onChange={() => setPatient(p.id)} />{p.name}</label></td>
                  <td className="muted">{p.contact_name || 'No contact linked'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="form-grid">
          <label>Reason for admission<input value={reason} onChange={(e) => setReason(e.target.value)} /></label>
          <label>Doctor in charge<input value={doctor} onChange={(e) => setDoctor(e.target.value)} /></label>
        </div>
        <p className="muted small">The patient needs a linked contact before discharge, so the bill knows who to go to.</p>
        {!patient && <p className="muted small">Pick a patient above to admit.</p>}
        <div className="actions"><button className="primary" disabled={busy || !patient} aria-busy={busy}>{busy ? 'Admitting…' : 'Admit'}</button><button type="button" className="ghost" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
