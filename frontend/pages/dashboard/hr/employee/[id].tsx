import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Avatar, Balances, EMPLOYMENT_TYPES, EmployeeForm, LEAVE_WORDS, LeaveForm, PersonCell, employeeForm, fullName, leaveBadge, leaveDates } from '@/components/HrForms';
import HrNav from '@/components/HrNav';
import NextActions from '@/components/NextActions';
import RecordTimeline from '@/components/RecordTimeline';
import { EmployeeChecklists } from '@/components/HrWork';
import EmployeeOffboarding from '@/components/HrOffboarding';
import { EmployeePersonal } from '@/components/HrPersonal';
import Icon from '@/components/Icon';
import Skeleton, { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, queryId, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import Modal from '@/components/Modal';
import peopleStyles from '@/styles/people.module.css';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/hr.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function EmployeePage() {
  return <AppShell><EmployeeApp /></AppShell>;
}

type Tab = 'overview' | 'activity' | 'leave' | 'pay' | 'goals' | 'checklists' | 'offboarding' | 'documents' | 'personal';

function EmployeeApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [person, setPerson] = useState<any>(null);
  const [people, setPeople] = useState<any[]>([]);
  const [manager, setManager] = useState(false);
  const [payroll, setPayroll] = useState(false);
  const [isMe, setIsMe] = useState(false);
  const [myId, setMyId] = useState('');
  const [editing, setEditing] = useState(false);
  const [asking, setAsking] = useState(false);
  const [tab, setTab] = useState<Tab>('overview');
  const [error, setError] = useState('');

  const load = async () => {
    if (!id) return;
    try {
      const [row, rows, summary, mine] = await Promise.all([
        api.get(`/api/hr/employees/${id}`), api.get('/api/hr/employees'), api.get('/api/hr/overview'), api.get('/api/hr/me')
      ]);
      setPerson(row);
      setPeople(rows);
      setManager(summary.is_manager);
      setPayroll(summary.is_payroll);
      setIsMe(mine.employee?.id === row.id);
      setMyId(mine.employee?.id || '');
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [id]);

  useEffect(() => {
    if (router.query.tab === 'goals') setTab('goals');
  }, [router.query.tab]);

  const { busy, run: once } = useSubmit();
  const remove = () => once(async () => {
    if (!(await confirmDialog(`Delete ${fullName(person)} and their leave history? This can't be undone.`))) return;
    try {
      await api.delete(`/api/hr/employees/${person.id}`);
      toast.success('Employee deleted', { detail: `${fullName(person)} is off the people list.` });
      router.push('/dashboard/hr');
    } catch (err: any) {
      toast.error('Could not delete', { detail: err.message });
    }
  });

  if (!person) {
    return (
      <div className="stack">
        <HrNav />
        {error ? <ErrorNotice message={error} onRetry={() => load()} /> : (
          <div className="stack" role="status" aria-label="Loading">
            <div className={styles.profile}>
              <Skeleton width={64} height={64} radius={999} />
              <div style={{ display: 'grid', gap: 8, flex: 1 }}>
                <Skeleton width={220} height={26} />
                <Skeleton width={320} height={14} />
              </div>
            </div>
            <SkeletonTable rows={4} columns={3} />
          </div>
        )}
      </div>
    );
  }

  const setProbation = () => once(async () => {
    const value = window.prompt('Probation ends on (YYYY-MM-DD). Leave empty for no probation.', person.terms?.probation_end_date || '');
    if (value === null) return;
    try {
      await api.put(`/api/hr/employees/${person.id}/probation`, { probation_end_date: value.trim() || null });
      await load();
      toast.success(value.trim() ? 'Probation set' : 'Probation removed', { detail: value.trim() ? `Ends ${formatDate(value.trim())}.` : undefined });
    } catch (err: any) {
      toast.error('Could not change probation', { detail: err.message });
    }
  });

  const setPin = () => once(async () => {
    const value = window.prompt(`New kiosk PIN for ${fullName(person)} (4 to 8 numbers). Tell them in person.`, '');
    if (!value) return;
    try {
      await api.post('/api/hr/attendance/pin', { employee_id: person.id, pin: value.trim() });
      toast.success('Kiosk PIN saved', { detail: `${fullName(person)} can clock in with it now.` });
    } catch (err: any) {
      toast.error('Could not save the PIN', { detail: err.message });
    }
  });

  const pay = person.pay;
  const reports = people.filter((row) => row.manager_id === person.id);
  const now = today();
  const state = person.start_date > now ? { label: 'Starting', style: 'new' }
    : person.end_date && person.end_date < now ? { label: 'Left', style: 'inactive' } : { label: 'Active', style: 'active' };
  const slips = (person.payslips || []).filter((slip: any) => slip.run);
  const waiting = (person.leave || []).filter((row: any) => row.status === 'pending').length;

  const tabs: { id: Tab; label: string; count?: number }[] = [
    { id: 'overview', label: 'Overview' },
    ...(manager || isMe ? [{ id: 'activity' as Tab, label: 'Across all apps' }] : []),
    ...(person.balances ? [{ id: 'leave' as Tab, label: 'Leave', count: waiting || undefined }] : []),
    ...(payroll ? [{ id: 'pay' as Tab, label: 'Pay' }] : []),
    ...(manager || isMe ? [{ id: 'goals' as Tab, label: 'Goals' }] : []),
    { id: 'checklists', label: 'Checklists' },
    ...(manager ? [{ id: 'offboarding' as Tab, label: 'Offboarding' }] : []),
    ...(manager || isMe ? [{ id: 'documents' as Tab, label: 'Documents' }] : []),
    ...(manager || isMe ? [{ id: 'personal' as Tab, label: 'Personal' }] : [])
  ];
  const shown = tabs.some((row) => row.id === tab) ? tab : 'overview';

  return (
    <div className="stack">
      <HrNav />

      <header className={styles.profile}>
        <Avatar person={person} size="large" gone={state.label === 'Left'} />
        <div className={styles.profileText}>
          <h1>{fullName(person)}</h1>
          <div className="muted">{person.job_title || 'No job title'}{person.manager ? ` · reports to ${fullName(person.manager)}` : ''}</div>
          <div className={styles.chips}>
            <span className={`badge ${state.style}`}>{state.label}</span>
            {person.department && <span className="chip">{person.department.name}</span>}
            <span className="chip">{EMPLOYMENT_TYPES[person.employment_type]}</span>
            <span className="chip">#{person.employee_number}</span>
          </div>
        </div>
        <div className={styles.profileActions}>
          {(manager || isMe) && <button className="always" onClick={() => setAsking(true)}>Request leave</button>}
          {manager && <button onClick={() => setEditing(true)}>Edit</button>}
          {manager && <button disabled={busy} className="danger" onClick={remove}>Delete</button>}
        </div>
      </header>

      {error && <ErrorNotice message={error} onRetry={() => window.location.reload()} />}

      <div className="tabs" role="tablist" aria-label="Sections">
        {tabs.map((row) => (
          <button key={row.id} type="button" role="tab" aria-selected={shown === row.id} className={`always ${shown === row.id ? 'active' : ''}`} onClick={() => setTab(row.id)}>
            {row.label}{row.count ? <> <span className="count-pill">{row.count}</span></> : null}
          </button>
        ))}
      </div>

      {manager && shown === 'overview' && (() => {
        const now = today();
        const soon = new Date(Date.now() + 30 * 86400000).toISOString().slice(0, 10);
        const probation = person.terms?.probation_end_date;
        const notes = [
          probation && probation >= now && probation <= soon && `Probation ends ${formatDate(probation)}. Decide whether to confirm them before then.`,
          person.end_date && person.end_date >= now && person.end_date <= soon && `Last day is ${formatDate(person.end_date)}. Check the leaving checklist and final pay.`,
          !person.manager && 'No manager is set, so leave requests have no one to decide them.'
        ].filter(Boolean) as string[];
        return notes.length > 0 && <div className="notice" role="status"><strong>Needs attention:</strong> {notes.join(' ')}</div>;
      })()}
      {(manager || isMe) && shown === 'overview' && <NextActions kind="employee" id={person.id} />}
      {shown === 'activity' && <RecordTimeline kind="employee" id={person.id} name={fullName(person)} />}
      {shown === 'overview' && (
        <>
          <div className="card">
            <dl className={styles.facts}>
              <div><dt>Email</dt><dd>{person.email ? <a href={`mailto:${person.email}`}>{person.email}</a> : <span className="muted">None</span>}</dd></div>
              <div><dt>Phone</dt><dd>{person.phone ? <a href={`tel:${person.phone}`}>{person.phone}</a> : <span className="muted">None</span>}</dd></div>
              <div><dt>Started</dt><dd>{formatDate(person.start_date)}</dd></div>
              <div><dt>Last day</dt><dd>{person.end_date ? formatDate(person.end_date) : <span className="muted">Not set</span>}</dd></div>
              <div><dt>Probation ends</dt><dd>{person.terms?.probation_end_date ? formatDate(person.terms.probation_end_date) : <span className="muted">No probation</span>}</dd></div>
              <div><dt>Reports to</dt><dd>{person.manager ? <Link href={`/dashboard/hr/employee/${person.manager.id}`}>{fullName(person.manager)}</Link> : 'No one'}</dd></div>
            </dl>
            {manager && (
              <div className="row-actions" style={{ justifyContent: 'flex-start', marginTop: 16 }}>
                <button className="small" disabled={busy} onClick={setProbation}>{person.terms?.probation_end_date ? 'Change probation' : 'Set probation'}</button>
                <button className="small" disabled={busy} onClick={setPin}>Set kiosk PIN</button>
              </div>
            )}
          </div>

          {reports.length > 0 && (
            <div className="card">
              <h2>{plural(reports.length)} to them</h2>
              <div className={styles.balanceGrid} style={{ marginTop: 12 }}>
                {reports.map((row) => (
                  <Link key={row.id} href={`/dashboard/hr/employee/${row.id}`} className="org-card">
                    <PersonCell person={row} sub={row.job_title || 'No job title'} size="small" />
                  </Link>
                ))}
              </div>
            </div>
          )}

          {person.balances && (
            <div className="card">
              <h2>Leave this year</h2>
              <div style={{ marginTop: 12 }}><Balances rows={person.balances} /></div>
            </div>
          )}
        </>
      )}

      {shown === 'leave' && person.balances && (
        <>
          <div className="card"><Balances rows={person.balances} /></div>
          {person.leave.length === 0 ? (
            <div className="card">
              <EmptyState compact icon="leave" title="No leave yet" line="Time off they ask for shows up here."
                action={manager || isMe ? { label: 'Request leave', onClick: () => setAsking(true) } : undefined} />
            </div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Dates</th><th>Type</th><th className="num">Days</th><th>Status</th><th>Reason</th></tr></thead>
                <tbody>
                  {person.leave.map((row: any) => (
                    <tr key={row.id}>
                      <td>{leaveDates(row)}</td>
                      <td>{row.leave_type?.name}</td>
                      <td className="num">{Number(row.days)}</td>
                      <td><span className={`badge ${leaveBadge(row.status)}`}>{LEAVE_WORDS[row.status] || row.status}</span></td>
                      <td className="wrap">{row.reason || '—'}{row.decision_note ? <div className="muted">{row.decision_note}</div> : null}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {shown === 'pay' && payroll && (
        <>
          <div className="stats">
            <div className="card">
              <div className="stat-label">{pay?.pay_type === 'hourly' ? 'Hourly rate' : 'Salary'}</div>
              <div className="stat-value">{pay && Number(pay.amount) ? money(pay.amount) : '—'}</div>
              <div className="muted">{pay ? (pay.pay_type === 'salary' ? 'a year' : `an hour, ${pay.hours_per_week} hours a week`) : 'Not set'}</div>
            </div>
            {slips[0] && (
              <Link href={`/dashboard/hr/payslip/${slips[0].id}`} className="card stat-link">
                <div className="stat-label">Last take-home</div>
                <div className="stat-value">{money(slips[0].net)}</div>
                <div className="muted">{slips[0].run.period_start.slice(0, 7)}</div>
              </Link>
            )}
          </div>
          {pay?.notes && <p className="muted" style={{ whiteSpace: 'pre-wrap' }}>{pay.notes}</p>}
          {slips.length === 0 ? (
            <div className="card">
              <EmptyState compact icon="money" title="No payslips yet" line="Their payslips appear here after their first pay run."
                action={{ label: 'Go to payroll', href: '/dashboard/hr/payroll' }} />
            </div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Month</th><th>Paid on</th><th>Status</th><th className="num">Gross</th><th className="num">Take-home</th></tr></thead>
                <tbody>
                  {slips.map((slip: any) => (
                    <tr key={slip.id}>
                      <td><Link href={`/dashboard/hr/payslip/${slip.id}`}>{slip.run.period_start.slice(0, 7)}</Link></td>
                      <td>{formatDate(slip.run.pay_date)}</td>
                      <td><span className={`badge ${slip.run.status === 'approved' ? 'approved_run' : slip.run.status}`}>{slip.run.status}</span></td>
                      <td className="num">{money(slip.gross)}</td>
                      <td className="num"><strong>{money(slip.net)}</strong></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="muted small"><Icon name="info" size={13} /> Only people who run payroll see this tab.</p>
        </>
      )}

      {shown === 'checklists' && (
        <EmployeeChecklists employee={person} manager={manager} isMe={isMe} isTheirManager={Boolean(myId) && person.manager_id === myId} />
      )}

      {shown === 'offboarding' && manager && <EmployeeOffboarding employee={person} onChanged={load} />}

      {shown === 'goals' && (manager || isMe) && <EmployeeGoals employee={person} />}

      {shown === 'documents' && (manager || isMe) && <EmployeeDocuments employee={person} manager={manager} />}

      {shown === 'personal' && (manager || isMe) && <EmployeePersonal employeeId={person.id} />}

      {editing && (
        <EmployeeForm initial={employeeForm(person)} people={people} onClose={() => setEditing(false)}
          onSaved={async () => { await load(); toast.success('Saved', { detail: `${fullName(person)}'s record is up to date.` }); }} />
      )}
      {asking && (
        <LeaveForm people={[person]} employeeId={person.id} onClose={() => setAsking(false)}
          onSaved={async () => { await load(); toast.success('Leave requested', { detail: 'It is waiting for a decision.' }); }} />
      )}
    </div>
  );
}

const plural = (n: number) => (n === 1 ? '1 person reports' : `${n} people report`);

// Contracts, IDs and certificates. Files go straight to private storage; the HR service records them.
const DOCUMENT_BUCKET = 'hr-documents';
const DOCUMENT_MAX_BYTES = 5 * 1024 * 1024;
const DOCUMENT_KINDS: Record<string, string> = { contract: 'Contract', id: 'ID', certificate: 'Certificate', other: 'Other' };
const DOCUMENT_TYPES: Record<string, string> = {
  pdf: 'application/pdf',
  jpg: 'image/jpeg',
  jpeg: 'image/jpeg',
  png: 'image/png',
  doc: 'application/msword',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
};

const extensionOf = (fileName: string) => (fileName.includes('.') ? fileName.split('.').pop()!.toLowerCase() : '');

const safeFileName = (fileName: string) =>
  fileName.normalize('NFKD').replace(/[^A-Za-z0-9._-]+/g, '-').replace(/-+/g, '-').replace(/^[-.]+/, '').slice(-100) || 'file';

const fileSize = (bytes: number) =>
  bytes >= 1024 * 1024 ? `${(bytes / 1024 / 1024).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`;

function EmployeeDocuments({ employee, manager }: { employee: any; manager: boolean }) {
  const [documents, setDocuments] = useState<any[] | null>(null);
  const [file, setFile] = useState<File | null>(null);
  const [name, setName] = useState('');
  const [kind, setKind] = useState('contract');
  const [inputKey, setInputKey] = useState(0);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      setDocuments(await api.get(`/api/hr/employees/${employee.id}/documents`));
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [employee.id]);

  const choose = (chosen: File | null) => {
    setError('');
    setFile(null);
    if (!chosen) return;
    if (!DOCUMENT_TYPES[extensionOf(chosen.name)]) {
      setError('That type of file can’t be added. Choose a PDF, JPEG, PNG or Word file.');
      return;
    }
    if (chosen.size > DOCUMENT_MAX_BYTES) {
      setError(`That file is ${fileSize(chosen.size)}. Files can be up to 5 MB.`);
      return;
    }
    if (chosen.size === 0) {
      setError('That file is empty.');
      return;
    }
    setFile(chosen);
    setName(chosen.name.replace(/\.[^.]+$/, '').slice(0, 200));
  };

  const upload = async (event: React.FormEvent) => {
    event.preventDefault();
    if (!file) {
      setError('Choose a file first.');
      return;
    }
    const contentType = DOCUMENT_TYPES[extensionOf(file.name)];
    const path = `${employee.tenant_id}/${employee.id}/${crypto.randomUUID()}-${safeFileName(file.name)}`;
    const storage = getSupabase().storage.from(DOCUMENT_BUCKET);
    setBusy(true);
    setError('');
    try {
      const { error: uploadError } = await storage.upload(path, file, { upsert: false, contentType });
      if (uploadError) throw new Error('The file couldn’t be uploaded. Check it’s a PDF, JPEG, PNG or Word file up to 5 MB and try again.');
      try {
        await api.post(`/api/hr/employees/${employee.id}/documents`, {
          name: name.trim() || file.name, kind, storage_path: path, size_bytes: file.size, mime_type: contentType
        });
      } catch (err) {
        // Don't leave a file behind that no record points to
        await storage.remove([path]).catch(() => null);
        throw err;
      }
      setFile(null);
      setName('');
      setInputKey((key) => key + 1);
      await load();
      toast.success('Document added', { detail: name.trim() || file.name });
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };

  const download = async (doc: any) => {
    setError('');
    const extension = extensionOf(doc.storage_path);
    const downloadName = extensionOf(doc.name) === extension ? doc.name : `${doc.name}.${extension}`;
    const { data, error: urlError } = await getSupabase().storage.from(DOCUMENT_BUCKET)
      .createSignedUrl(doc.storage_path, 60, { download: downloadName });
    if (urlError || !data?.signedUrl) {
      setError('That file couldn’t be opened. Please try again.');
      return;
    }
    window.location.assign(data.signedUrl);
  };

  const remove = async (doc: any) => {
    if (!(await confirmDialog(`Delete ${doc.name}? This can't be undone.`))) return;
    setError('');
    try {
      const { error: removeError } = await getSupabase().storage.from(DOCUMENT_BUCKET).remove([doc.storage_path]);
      if (removeError) throw new Error('The file couldn’t be deleted. Please try again.');
      await api.delete(`/api/hr/documents/${doc.id}`);
      await load();
      toast.success('Document deleted', { detail: doc.name });
    } catch (err: any) {
      setError(err.message);
    }
  };

  return (
    <div className="card table-wrap">
      <h2>Documents</h2>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}
      {documents === null && !error && <div style={{ display: 'grid', gap: 10, marginTop: 12 }}><Skeleton height={14} /><Skeleton height={14} width="70%" /></div>}
      {documents?.length === 0 && (
        <EmptyState compact icon="invoice" title="No documents yet"
          line={manager ? 'Keep contracts, IDs and certificates here, private to this person and admins.' : 'Contracts and certificates an admin adds show up here.'} />
      )}
      {documents && documents.length > 0 && <table>
        <thead><tr><th>Name</th><th>Type</th><th className="num">Size</th><th>Added</th><th><span className="sr-only">Actions</span></th></tr></thead>
        <tbody>
          {documents.map((doc) => (
            <tr key={doc.id}>
              <td className="wrap"><span className={styles.person}><Icon name="invoice" size={16} /> {doc.name}</span></td>
              <td><span className="chip">{DOCUMENT_KINDS[doc.kind] || doc.kind}</span></td>
              <td className="num">{fileSize(Number(doc.size_bytes))}</td>
              <td>{formatDate(doc.created_at)}</td>
              <td>
                <div className="row-actions">
                  <button type="button" onClick={() => download(doc)}>Download</button>
                  {manager && <button type="button" className="danger" onClick={() => remove(doc)}>Delete</button>}
                </div>
              </td>
            </tr>
          ))}
        </tbody>
      </table>}
      {manager && (
        <form onSubmit={upload} style={{ marginTop: 12 }}>
          <div className="form-grid">
            <label>File
              <input key={inputKey} type="file" accept=".pdf,.jpg,.jpeg,.png,.doc,.docx"
                onChange={(e) => choose(e.target.files?.[0] || null)} />
            </label>
            <label>Type
              <select value={kind} onChange={(e) => setKind(e.target.value)}>
                {Object.entries(DOCUMENT_KINDS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
              </select>
            </label>
            <label>Name<input maxLength={200} value={name} onChange={(e) => setName(e.target.value)} /></label>
          </div>
          <p className="muted">PDF, JPEG, PNG or Word, up to 5 MB. Only owners, admins and this person can see documents.</p>
          <div className="form-actions">
            <button className="primary" disabled={busy || !file}>{busy ? 'Uploading…' : 'Upload'}</button>
          </div>
        </form>
      )}
    </div>
  );
}

// Goals and check-ins. Owners and admins, or the person themself, can see and update them.
const GOAL_STATES: Record<string, { label: string; badge: string }> = {
  on_track: { label: 'On track', badge: 'active' },
  at_risk: { label: 'At risk', badge: 'pending' },
  off_track: { label: 'Off track', badge: 'overdue' },
  done: { label: 'Done', badge: 'done' }
};
const CONFIDENCE: Record<number, string> = { 1: 'Very unlikely', 2: 'Unlikely', 3: 'Not sure', 4: 'Likely', 5: 'Very likely' };
const amount = (value: any, unit?: string) => `${Number(value).toLocaleString()}${unit ? ` ${unit}` : ''}`;
const blankGoal = { title: '', measure: '', start_value: '0', target_value: '100', unit: '', due_date: '', weight: '1', status: 'on_track' };

function EmployeeGoals({ employee }: { employee: any }) {
  const [goals, setGoals] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [checking, setChecking] = useState<any>(null);
  const [open, setOpen] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setGoals(await rpc('hr', 'goals_list', { p_employee: employee.id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => {
    load();
  }, [employee.id]);

  const remove = (goal: any) => run(async () => {
    if (!(await confirmDialog(`Delete the goal "${goal.title}" and its check-ins? This can't be undone.`))) return;
    try {
      await rpc('hr', 'goal_delete', { p_goal: goal.id });
      await load();
      toast.success('Goal deleted');
    } catch (err: any) {
      toast.error('Could not delete the goal', { detail: err.message });
    }
  });

  if (error && !goals) return <ErrorNotice message={error} onRetry={() => load()} />;
  if (!goals) return <SkeletonTable rows={3} columns={3} />;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h2>Goals</h2>
          <p className="muted">What {employee.first_name || 'this person'} is working toward, and how it is going.</p>
        </div>
        <button className="primary always" onClick={() => setEditing({ ...blankGoal })}>New goal</button>
      </div>

      {goals.length === 0 ? (
        <div className="card"><EmptyState icon="check" title="No goals yet" line="Add a goal with a target, then check in as progress is made." /></div>
      ) : goals.map((goal) => {
        const state = GOAL_STATES[goal.status] || GOAL_STATES.on_track;
        return (
          <div key={goal.id} className="card stack">
            <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'flex-start' }}>
              <div>
                <strong>{goal.title}</strong> <span className={`badge ${state.badge}`}>{state.label}</span>
                {goal.measure && <div className="muted small">{goal.measure}</div>}
                <div className="muted small">
                  {goal.due_date ? `Due ${formatDate(goal.due_date)}` : 'No due date'}{goal.weight > 1 ? ` · weight ${goal.weight}` : ''}
                </div>
              </div>
              <div className="row-actions">
                {goal.status !== 'done' && <button className="small primary always" onClick={() => setChecking(goal)}>Check in</button>}
                <button className="small always" onClick={() => setEditing({
                  ...goal, start_value: String(goal.start_value), target_value: String(goal.target_value), weight: String(goal.weight),
                  measure: goal.measure || '', unit: goal.unit || '', due_date: goal.due_date || ''
                })}>Edit</button>
                <button className="small danger always" disabled={busy} onClick={() => remove(goal)}>Delete</button>
              </div>
            </div>
            <div>
              <div className={peopleStyles.progress} aria-label={`${Math.round(goal.progress)}% of the way there`}><span style={{ width: `${goal.progress}%` }} /></div>
              <div className="muted small">
                {amount(goal.current_value, goal.unit)} of {amount(goal.target_value, goal.unit)} · {Math.round(goal.progress)}%
                {Number(goal.start_value) !== 0 && ` (started at ${amount(goal.start_value, goal.unit)})`}
              </div>
            </div>
            {goal.checkins.length > 0 && (
              <div>
                <button type="button" className="small always" onClick={() => setOpen(open === goal.id ? '' : goal.id)}>
                  {open === goal.id ? 'Hide' : 'Show'} check-ins ({goal.checkins.length})
                </button>
                {open === goal.id && (
                  <div className="table-wrap" style={{ marginTop: 8 }}>
                    <table>
                      <thead><tr><th>When</th><th>Value</th><th>Confidence</th><th>Note</th></tr></thead>
                      <tbody>
                        {goal.checkins.map((row: any) => (
                          <tr key={row.id}>
                            <td>{formatDate(row.created_at)}</td>
                            <td>{amount(row.value, goal.unit)}</td>
                            <td>{row.confidence ? `${row.confidence}/5 · ${CONFIDENCE[row.confidence]}` : 'Not given'}</td>
                            <td className="wrap">{row.note || ''}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </div>
            )}
          </div>
        );
      })}

      {editing && (
        <GoalForm employeeId={employee.id} initial={editing} onClose={() => setEditing(null)}
          onSaved={async () => { setEditing(null); await load(); toast.success('Goal saved'); }} />
      )}
      {checking && (
        <CheckInForm goal={checking} onClose={() => setChecking(null)}
          onSaved={async (result: any) => {
            setChecking(null);
            await load();
            toast.success('Check-in saved', { detail: `${GOAL_STATES[result.status]?.label || 'Updated'} · ${Math.round(result.progress)}% of the way there.` });
          }} />
      )}
    </div>
  );
}

function GoalForm({ employeeId, initial, onClose, onSaved }: { employeeId: string; initial: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string) => (event: React.ChangeEvent<HTMLInputElement | HTMLSelectElement>) => setForm({ ...form, [key]: event.target.value });
  const submit = (event: React.FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const { checkins, progress, ...data } = form;
        await rpc('hr', 'goal_save', { p_data: { ...data, employee_id: employeeId } });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={initial.id ? 'Edit goal' : 'New goal'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Goal<input required maxLength={200} value={form.title} onChange={set('title')} placeholder="For example, close 10 new deals" /></label>
        <label style={{ marginTop: 12 }}>How it is measured<input maxLength={300} value={form.measure} onChange={set('measure')} placeholder="For example, signed contracts in the CRM" /></label>
        <div className="form-grid" style={{ marginTop: 12 }}>
          <label>Starts at<input type="number" step="any" required value={form.start_value} onChange={set('start_value')} /></label>
          <label>Target<input type="number" step="any" required value={form.target_value} onChange={set('target_value')} /></label>
          <label>Unit<input maxLength={30} value={form.unit} onChange={set('unit')} placeholder="deals, %, hours" /></label>
          <label>Due<input type="date" value={form.due_date} onChange={set('due_date')} /></label>
          <label>Weight<input type="number" min="1" max="100" value={form.weight} onChange={set('weight')} /></label>
          {initial.id && (
            <label>Status<select value={form.status} onChange={set('status')}>
              {Object.entries(GOAL_STATES).map(([key, row]) => <option key={key} value={key}>{row.label}</option>)}
            </select></label>
          )}
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>{initial.id ? 'Save' : 'Add goal'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function CheckInForm({ goal, onClose, onSaved }: { goal: any; onClose: () => void; onSaved: (result: any) => void }) {
  const [value, setValue] = useState(String(goal.current_value));
  const [note, setNote] = useState('');
  const [confidence, setConfidence] = useState('4');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: React.FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        onSaved(await rpc('hr', 'goal_checkin', { p_goal: goal.id, p_data: { value, note, confidence } }));
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Check in: ${goal.title}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Where it is now{goal.unit ? ` (${goal.unit})` : ''}<input type="number" step="any" required value={value} onChange={(e) => setValue(e.target.value)} /></label>
          <label>How likely is the target?<select value={confidence} onChange={(e) => setConfidence(e.target.value)}>
            {[5, 4, 3, 2, 1].map((n) => <option key={n} value={n}>{n} · {CONFIDENCE[n]}</option>)}
          </select></label>
        </div>
        <label style={{ marginTop: 12 }}>Note<textarea rows={3} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="What moved, and what is in the way" /></label>
        <p className="muted small">The target is {amount(goal.target_value, goal.unit)}. Reaching it marks the goal done.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save check-in</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
