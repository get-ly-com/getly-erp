import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { KeyboardEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { Avatar, Balances, EMPLOYMENT_TYPES, EmployeeForm, LeaveForm, PersonCell, blankEmployee, fullName } from '@/components/HrForms';
import CertExpiry from '@/components/CertExpiry';
import HrNav from '@/components/HrNav';
import HireOrNot from '@/components/HireOrNot';
import LeaveLiabilityCard from '@/components/LeaveLiabilityCard';
import HolidayImpact from '@/components/HolidayImpact';
import ProbationEndReminder from '@/components/ProbationEndReminder';
import LeaveNotTaken from '@/components/LeaveNotTaken';
import MyYearEnd from '@/components/MyYearEnd';
import StaffLoad from '@/components/StaffLoad';
import TurnoverRadar from '@/components/TurnoverRadar';
import OvertimeWatch from '@/components/OvertimeWatch';
import OvertimeSpike from '@/components/OvertimeSpike';
import { ListFieldCells, ListFieldHeads, useListFields } from '@/components/RecordCustomFields';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { plural } from '@/lib/format';
import { rpc } from '@/lib/db';
import SavedViews, { Filters } from '@/components/SavedViews';
import BulkBar, { BulkAction, BulkResult, useSelection } from '@/components/BulkBar';
import styles from '@/styles/hr.module.css';
import { OriginBadge, useOrigins } from '@/components/OriginBadge';

export default function People() {
  return <AppShell><PeopleApp /></AppShell>;
}

const status = (person: any) => {
  const now = today();
  if (person.start_date > now) return { label: 'Starting', key: 'starting', style: 'new' };
  if (person.end_date && person.end_date < now) return { label: 'Left', key: 'left', style: 'inactive' };
  return { label: 'Active', key: 'active', style: 'active' };
};

const UPCOMING: Record<string, string> = {
  starts: 'Starts', last_day: 'Last day', probation_ends: 'Probation ends', step_due: 'Checklist step due'
};

const payText = (pay: any) => {
  if (!pay || !Number(pay.amount)) return '—';
  return pay.pay_type === 'salary' ? `${money(pay.amount)} a year` : `${money(pay.amount)} an hour`;
};

function PeopleApp() {
  const account = useAccount();
  const [overview, setOverview] = useState<any>(null);
  const [me, setMe] = useState<any>(null);
  const [people, setPeople] = useState<any[]>([]);
  const listFields = useListFields('employee', people.map((person) => person.id));
  const origins = useOrigins('employee', people.map((person) => person.id));
  const [upcoming, setUpcoming] = useState<any[]>([]);
  const [search, setSearch] = useState('');
  const [department, setDepartment] = useState('');
  const [show, setShow] = useState<'current' | 'starting' | 'left' | 'all'>('current');
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [asking, setAsking] = useState(false);
  const [open, setOpen] = useState<any>(null);
  const [departmentRows, setDepartmentRows] = useState<any[]>([]);

  const load = async () => {
    try {
      const [summary, mine, rows] = await Promise.all([api.get('/api/hr/overview'), api.get('/api/hr/me'), api.get('/api/hr/employees')]);
      setOverview(summary);
      setMe(mine);
      setPeople(rows);
      setError('');
      api.get('/api/hr/upcoming?days=45').then(setUpcoming).catch(() => setUpcoming([]));
      api.get('/api/hr/departments').then(setDepartmentRows).catch(() => setDepartmentRows([]));
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const manager = overview?.is_manager;
  const payroll = overview?.is_payroll;
  const query = search.trim().toLowerCase();
  const departments = Array.from(new Set(people.map((person) => person.department?.name).filter(Boolean))).sort() as string[];
  const current = people.filter((person) => status(person).key !== 'left');
  const visible = people
    .filter((person) => show === 'all' || (show === 'current' ? status(person).key !== 'left' : status(person).key === show))
    .filter((person) => !department || person.department?.name === department)
    .filter((person) => `${fullName(person)} ${person.job_title || ''} ${person.department?.name || ''} ${person.email || ''}`.toLowerCase().includes(query));

  const counts = { starting: people.filter((p) => status(p).key === 'starting').length, left: people.filter((p) => status(p).key === 'left').length };
  const overdue = upcoming.filter((row: any) => row.on_date < today());
  const attention = [
    overview?.to_decide > 0 && { key: 'leave', tone: 'warn', text: `${plural(overview.to_decide, 'leave request')} waiting for a decision`, href: '/dashboard/hr/leave', cta: 'Decide' },
    overdue.length > 0 && { key: 'late', tone: 'danger', text: `${plural(overdue.length, 'checklist step or date')} past due`, href: overdue[0] ? `/dashboard/hr/employee/${overdue[0].employee_id}` : '/dashboard/hr', cta: 'Open first' },
    overview?.starting_soon > 0 && { key: 'new', tone: 'accent', text: `${plural(overview.starting_soon, 'person', 'people')} starting soon`, onClick: () => setShow('starting'), cta: 'Show them' }
  ].filter(Boolean) as { key: string; tone: string; text: string; href?: string; onClick?: () => void; cta: string }[];
  const clearFilters = () => { setSearch(''); setDepartment(''); setShow('current'); };
  const selection = useSelection(manager ? visible.map(({ id }) => id) : []);
  // A saved view keeps the search, department and who is shown
  const viewFilters: Filters = { search, department, show };
  const applyView = (view: Filters) => {
    setSearch(view.search || '');
    setDepartment(view.department || '');
    setShow(['current', 'starting', 'left', 'all'].includes(view.show || '') ? view.show as typeof show : 'current');
  };
  const bulkActions: BulkAction[] = [
    { value: 'department', label: 'Move to a department', blank: 'No department', options: departmentRows.map((row) => ({ value: row.id, label: row.name })) },
    { value: 'manager', label: 'Change manager', blank: 'No manager', options: current.map((person) => ({ value: person.id, label: fullName(person) })) },
    { value: 'location', label: 'Set work location', input: 'text', placeholder: 'Office or site' },
    { value: 'employment_type', label: 'Set employment type', options: Object.entries(EMPLOYMENT_TYPES).map(([value, label]) => ({ value, label: String(label) })) }
  ];
  const runBulk = (action: string, value: string) => rpc<BulkResult>('hr', 'bulk_employees', { p_ids: selection.selected, p_action: action, p_value: value });

  const openRow = (event: KeyboardEvent<HTMLTableRowElement>, person: any) => {
    if (event.key === 'Enter' || event.key === ' ') {
      event.preventDefault();
      setOpen(person);
    }
  };

  const saved = async () => {
    await load();
    toast.success(editing?.id ? 'Saved' : 'Employee added', { detail: editing?.id ? 'Their record is up to date.' : 'They are on the people list now.' });
  };

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>People</h1>
          <p className="muted">
            {loading ? ' ' : `${plural(current.length, 'person', 'people')}${departments.length ? ` in ${plural(departments.length, 'department')}` : ''}`}
          </p>
        </div>
        <div className="row-actions">
          {me?.employee && <button className="always" onClick={() => setAsking(true)}>Request leave</button>}
          {manager && <button className="primary" onClick={() => setEditing(blankEmployee)}>New employee</button>}
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      {!loading && (manager || payroll) && (
        <section className={`card ${styles.attention}`} aria-labelledby="hr-attention">
          <h2 id="hr-attention">Needs attention</h2>
          {attention.length === 0 ? (
            <p className={styles.allClear}><Icon name="check" size={16} /> Nothing waiting on you. Leave is decided and no dates are overdue.</p>
          ) : (
            <ul>
              {attention.map((item) => (
                <li key={item.key} data-tone={item.tone}>
                  <span className={styles.dot} aria-hidden="true" />
                  <span>{item.text}</span>
                  {item.href ? <Link className="button small" href={item.href}>{item.cta}</Link>
                    : <button type="button" className="small" onClick={item.onClick}>{item.cta}</button>}
                </li>
              ))}
            </ul>
          )}
        </section>
      )}

      {!loading && (manager || payroll) && account?.tenantId && <LeaveLiabilityCard tenant={account.tenantId} />}
      {!loading && manager && <CertExpiry />}
      {!loading && manager && account?.tenantId && <LeaveNotTaken tenant={account.tenantId} />}

      {!overview && loading ? <SkeletonStats count={4} /> : overview && (
        <div className="stats">
          <div className="card">
            <div className="stat-label">People</div><div className="stat-value">{overview.headcount}</div>
            {overview.starting_soon > 0 && <div className="muted">{overview.starting_soon} starting soon</div>}
          </div>
          <Link href="/dashboard/hr/leave" className="card stat-link">
            <div className="stat-label">Out today</div><div className="stat-value">{overview.out_today}</div>
            <div className="muted">{overview.out_today ? 'See who is away' : 'Everyone is in'}</div>
          </Link>
          <Link href="/dashboard/hr/leave" className="card stat-link">
            <div className="stat-label">Leave to decide</div><div className="stat-value">{overview.to_decide}</div>
            <div className="muted">{overview.to_decide > 0 ? 'Review requests' : 'All decided'}</div>
          </Link>
          {payroll && <div className="card"><div className="stat-label">Monthly pay before tax</div><div className="stat-value">{money(overview.monthly_pay)}</div></div>}
        </div>
      )}

      {me?.employee && (
        <div className="card">
          <div className="page-head">
            <h2>My leave</h2>
            {me.payslips.length > 0 && (
              <div className={styles.chips}>
                <span className="muted small">Payslips</span>
                {me.payslips.slice(0, 6).map((slip: any) => (
                  <Link key={slip.id} className="chip" href={`/dashboard/hr/payslip/${slip.id}`}>{slip.period_start.slice(0, 7)}</Link>
                ))}
              </div>
            )}
            <MyYearEnd className={styles.chips} />
          </div>
          <Balances rows={me.balances} />
        </div>
      )}

      {manager && <ProbationEndReminder />}

      {upcoming.length > 0 && (
        <div className="card table-wrap">
          <h2>Coming up</h2>
          <table>
            <tbody>
              {upcoming.slice(0, 12).map((row: any, index: number) => (
                <tr key={`${row.employee_id}-${row.kind}-${index}`}>
                  <td className={row.on_date < today() ? 'late' : ''} style={{ width: 130 }}>{formatDate(row.on_date)}{row.on_date < today() && <span className="sr-only"> (overdue)</span>}</td>
                  <td className="wrap"><Link href={`/dashboard/hr/employee/${row.employee_id}`}><PersonCell name={row.name} size="small" /></Link></td>
                  <td><span className="chip">{UPCOMING[row.kind] || row.kind}</span></td>
                </tr>
              ))}
            </tbody>
          </table>
          {upcoming.length > 12 && <p className="muted">And {upcoming.length - 12} more.</p>}
        </div>
      )}
      {me && !me.employee && !manager && (
        <p className="muted">Your sign-in isn&apos;t linked to an employee yet. Ask an owner or admin to link it so you can ask for leave.</p>
      )}

      {manager && <StaffLoad />}
      {manager && <HireOrNot />}
      {manager && <HolidayImpact />}
      {manager && <TurnoverRadar />}
      {manager && <OvertimeWatch />}
      {(manager || payroll) && <OvertimeSpike />}

      {!loading && people.length > 0 && <SavedViews entity="employee" filters={viewFilters} onApply={applyView} />}
      <div className="report-filters">
        <label>Search
          <input type="search" aria-label="Search people" placeholder="Name, job or department" value={search} onChange={(e) => setSearch(e.target.value)} />
        </label>
        {departments.length > 1 && (
          <label>Department
            <select value={department} onChange={(e) => setDepartment(e.target.value)}>
              <option value="">All departments</option>
              {departments.map((name) => <option key={name} value={name}>{name}</option>)}
            </select>
          </label>
        )}
        <div className={styles.filterField}>
          <span className="stat-label" id="hr-show">Show</span>
          <Segmented label="Show people" value={show} onChange={setShow} options={[
            { value: 'current', label: `Current ${current.length}` },
            { value: 'starting', label: `Starting ${counts.starting}`, disabled: !counts.starting },
            { value: 'left', label: `Left ${counts.left}`, disabled: !counts.left },
            { value: 'all', label: `All ${people.length}` }
          ]} />
        </div>
      </div>

      {manager && (
        <BulkBar entity="employee" nouns={['person', 'people']} selected={selection.selected} onClear={selection.clear} actions={bulkActions}
          run={runBulk} onDone={async (message) => { toast.success('Done', { detail: message }); await load(); }} />
      )}

      {loading ? <SkeletonTable rows={6} columns={6} /> : people.length === 0 ? (
        <div className="card">
          <EmptyState icon="team" title="No one here yet"
            line={manager ? 'Add your first employee and their leave, pay and checklists all live in one place.' : 'When an owner or admin adds people, they show up here.'}
            action={manager ? { label: 'New employee', onClick: () => setEditing(blankEmployee) } : undefined} />
        </div>
      ) : visible.length === 0 ? (
        <div className="card">
          <EmptyState compact icon="search" title="No one matches" line="Try a different name, or clear the filters."
            action={{ label: 'Clear filters', onClick: clearFilters }} />
        </div>
      ) : (
        <div className={`card table-wrap ${styles.directory}`}>
          <table>
            <thead>
              <tr>{manager && <th className="pick"><input type="checkbox" aria-label="Select all shown" checked={selection.all} onChange={selection.toggleAll} /></th>}<th>Name</th><th>Role</th><th>Department</th><th className={styles.wide}>Manager</th><th className={styles.wide}>Started</th><th>Status</th><ListFieldHeads list={listFields} />{payroll && <th className="num">Pay</th>}</tr>
            </thead>
            <tbody>
              {visible.map((person) => {
                const state = status(person);
                return (
                  <tr key={person.id} tabIndex={0} onClick={() => setOpen(person)} onKeyDown={(e) => openRow(e, person)} aria-label={`Open ${fullName(person)}`}>
                    {manager && (
                      <td className="pick" onClick={(e) => e.stopPropagation()} onKeyDown={(e) => e.stopPropagation()}>
                        <input type="checkbox" aria-label={`Select ${fullName(person)}`} checked={selection.has(person.id)} onChange={() => selection.toggle(person.id)} />
                      </td>
                    )}
                    <td className="wrap"><PersonCell person={person} sub={person.email || `#${person.employee_number}`} /><OriginBadge origin={origins[person.id]} /></td>
                    <td className="wrap">
                      <div>{person.job_title || <span className="muted">No job title</span>}</div>
                      <span className="muted small">{EMPLOYMENT_TYPES[person.employment_type]}</span>
                    </td>
                    <td>{person.department ? <span className="chip">{person.department.name}</span> : <span className="muted">—</span>}</td>
                    <td className={styles.wide}>{person.manager ? fullName(person.manager) : <span className="muted">—</span>}</td>
                    <td className={styles.wide}>{formatDate(person.start_date)}</td>
                    <td><span className={`badge ${state.style}`}>{state.label}</span></td>
                    <ListFieldCells list={listFields} id={person.id} />
                    {payroll && <td className="num">{person.employment_type === 'contractor' ? '—' : payText(person.pay)}</td>}
                  </tr>
                );
              })}
            </tbody>
          </table>
          <p className="muted small" aria-live="polite">{plural(visible.length, 'person', 'people')} shown{visible.length !== people.length ? ` of ${people.length}` : ''}</p>
        </div>
      )}

      <Drawer open={!!open} title={open ? fullName(open) : ''} subtitle={open?.job_title || 'No job title'} onClose={() => setOpen(null)}
        footer={open && <Link className="button primary always" href={`/dashboard/hr/employee/${open.id}`}>Open full page <Icon name="arrow-right" size={14} /></Link>}>
        {open && <PersonDetails person={open} payroll={payroll} />}
      </Drawer>

      {editing && <EmployeeForm initial={editing} people={people} onClose={() => setEditing(null)} onSaved={saved} />}
      {asking && me?.employee && (
        <LeaveForm people={[me.employee]} employeeId={me.employee.id} onClose={() => setAsking(false)}
          onSaved={async () => { await load(); toast.success('Leave requested', { detail: 'Your manager will get a note to decide.' }); }} />
      )}
    </div>
  );
}

function PersonDetails({ person, payroll }: { person: any; payroll: boolean }) {
  const state = status(person);
  return (
    <>
      <div className={styles.drawerHead}>
        <Avatar person={person} size="large" gone={state.key === 'left'} />
        <div className={styles.chips}>
          <span className={`badge ${state.style}`}>{state.label}</span>
          {person.department && <span className="chip">{person.department.name}</span>}
          <span className="chip">{EMPLOYMENT_TYPES[person.employment_type]}</span>
          <span className="chip">#{person.employee_number}</span>
        </div>
      </div>
      <dl className={styles.facts}>
        <div><dt>Email</dt><dd>{person.email ? <a href={`mailto:${person.email}`}>{person.email}</a> : <span className="muted">None</span>}</dd></div>
        <div><dt>Phone</dt><dd>{person.phone ? <a href={`tel:${person.phone}`}>{person.phone}</a> : <span className="muted">None</span>}</dd></div>
        <div><dt>Reports to</dt><dd>{person.manager ? fullName(person.manager) : 'No one'}</dd></div>
        <div><dt>Started</dt><dd>{formatDate(person.start_date)}</dd></div>
        {person.end_date && <div><dt>Last day</dt><dd>{formatDate(person.end_date)}</dd></div>}
        {payroll && person.employment_type !== 'contractor' && <div><dt>Pay</dt><dd>{payText(person.pay)}</dd></div>}
      </dl>
    </>
  );
}
