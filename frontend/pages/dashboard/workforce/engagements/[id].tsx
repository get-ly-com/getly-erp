import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonPage } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import {
  ENGAGEMENT_STATUS, EngagementForm, MILESTONE_STATUS, Meter, MilestoneForm, Pill, ReasonModal, TIMESHEET_STATUS,
  daysUntil, nameOf, rateText, useLookups
} from '@/components/WorkforceKit';
import WorkforceNav from '@/components/WorkforceNav';
import { formatDate, getBaseCurrency, money, queryId, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import s from '@/styles/workforce.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function EngagementPage() {
  return <AppShell><EngagementApp /></AppShell>;
}

const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
type Decision = { kind: 'milestone' | 'timesheet'; row: any; accept: boolean };

function EngagementApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const account = useAccount();
  const canEdit = account?.canEdit;
  const isManager = account?.isManager;
  const canBill = ['owner', 'admin', 'accountant'].includes(account?.role || '');
  const { costCenters, departments, people } = useLookups();
  const [engagement, setEngagement] = useState<any>(null);
  const [contractor, setContractor] = useState<any>(null);
  const [milestones, setMilestones] = useState<any[]>([]);
  const [timesheets, setTimesheets] = useState<any[]>([]);
  const [sums, setSums] = useState<any>({});
  const [missing, setMissing] = useState(false);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'milestones' | 'time' | 'details' | null>(null);
  const [editing, setEditing] = useState(false);
  const [milestone, setMilestone] = useState<any>(null);
  const [deciding, setDeciding] = useState<Decision | null>(null);
  const [billing, setBilling] = useState(false);
  const { busy, run } = useSubmit();

  const load = async () => {
    if (!id) return;
    try {
      const [found, steps, weeks, totals] = await Promise.all([
        rows('workforce', 'engagements', (q) => q.eq('id', id)),
        rows('workforce', 'milestones', (q) => q.eq('engagement_id', id).order('position')),
        rows('workforce', 'timesheets', (q) => q.eq('engagement_id', id).order('week_start', { ascending: false })),
        rpc('workforce', 'engagement_totals')
      ]);
      const row = found[0];
      if (!row) {
        setMissing(true);
        return;
      }
      const person = await rows('workforce', 'contractors', (q) => q.eq('id', row.contractor_id));
      setEngagement(row);
      setContractor(person[0] || null);
      setMilestones(steps);
      setTimesheets(weeks);
      setSums(totals?.[row.id] || {});
      setTab((current) => current || (row.billing === 'milestones' || (steps.length && !weeks.length) ? 'milestones' : 'time'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [id]);

  const removeMilestone = (row: any) => run(async () => {
    if (!(await confirmDialog(`Remove the milestone ${row.title}? This cannot be undone.`))) return;
    try {
      await rpc('workforce', 'delete_milestone', { p_milestone: row.id });
      toast.success('Milestone removed', { detail: row.title });
      await load();
    } catch (err: any) {
      toast.error('Could not remove it', { detail: err.message });
    }
  });

  if (missing) {
    return (
      <div className="stack">
        <WorkforceNav />
        <div className="card"><EmptyState icon="search" title="Engagement not found" line="It may have been removed, or you may not have access to it." action={{ label: 'All engagements', href: '/dashboard/workforce/engagements' }} /></div>
      </div>
    );
  }
  if (!engagement) return <div className="stack"><WorkforceNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonPage />}</div>;

  const cur = engagement.currency;
  const left = daysUntil(engagement.end_date);
  const live = ['planned', 'active'].includes(engagement.status);
  const ready = Number(sums.ready_to_bill || 0);
  const milestoneTotal = milestones.reduce((sum, row) => sum + Number(row.amount || 0), 0);
  const weekValue = (row: any) => {
    const units = engagement.unit === 'day' ? Math.round((Number(row.total_hours) / Number(engagement.hours_per_day)) * 100) / 100 : Number(row.total_hours);
    return { units, value: Math.round(units * Number(engagement.rate) * 100) / 100 };
  };
  const waitingWeeks = timesheets.filter((row) => row.status === 'submitted').length;
  const waitingMilestones = milestones.filter((row) => row.status === 'submitted').length;
  const first = contractor?.full_name?.split(' ')[0] || 'The contractor';

  return (
    <div className="stack">
      <WorkforceNav />
      <div className={s.hero}>
        <div className={s.heroTop}>
          <div style={{ minWidth: 0 }}>
            <div className={s.crumbs}><Link href="/dashboard/workforce/engagements">Engagements</Link><span aria-hidden="true">/</span><span>{engagement.role}</span></div>
            <h1 className={s.heroTitle}>{engagement.title}</h1>
            <div className={s.facts}>
              <Pill map={ENGAGEMENT_STATUS} status={engagement.status} />
              {contractor && <span><Icon name="contact" size={14} /> <Link href={`/dashboard/workforce/contractors?open=${contractor.id}`}><strong>{contractor.full_name}</strong></Link></span>}
              <span><Icon name="scheduler" size={14} /> {formatDate(engagement.start_date)} – {formatDate(engagement.end_date)}</span>
              <span>{engagement.billing === 'milestones' ? <>Paid by milestones</> : <><strong>{rateText(engagement.rate, cur, engagement.unit)}</strong></>}</span>
              {engagement.manager_user_id && nameOf(people, engagement.manager_user_id, 'user_id') && <span>Managed by {nameOf(people, engagement.manager_user_id, 'user_id')}</span>}
              {engagement.cost_center_id && <span>{nameOf(costCenters, engagement.cost_center_id)}</span>}
              {engagement.department_id && <span>{nameOf(departments, engagement.department_id)}</span>}
              {engagement.project && <span>{engagement.project}</span>}
            </div>
          </div>
          <div className={s.heroActions}>
            {isManager && <button type="button" onClick={() => setEditing(true)}>Edit</button>}
            {canBill && <button type="button" className="primary" disabled={ready <= 0} title={ready <= 0 ? 'Approve time or accept a milestone first' : undefined} onClick={() => setBilling(true)}><Icon name="invoice" size={16} /> Create bill{ready > 0 ? ` · ${money(ready, cur)}` : ''}</button>}
          </div>
        </div>
        {live && left >= 0 && left <= 14 && (
          <div className={`${s.note} ${s.noteWarn}`}><Icon name="clock" size={16} /><span>Ends {left === 0 ? 'today' : `in ${left} days`}. Extend the end date, or plan the hand-over.</span></div>
        )}
        {live && left < 0 && (
          <div className={`${s.note} ${s.noteBad}`}><Icon name="warn" size={16} /><span>The end date has passed. Mark it as ended, or extend it if the work goes on.</span></div>
        )}
        {contractor?.status === 'onboarding' && (
          <div className={s.note}><Icon name="info" size={16} /><span>{first} is still onboarding. <Link href={`/dashboard/workforce/contractors?open=${contractor.id}`}>Finish the checklist</Link> before they start.</span></div>
        )}
      </div>

      <ErrorNotice message={error} onRetry={() => window.location.reload()} />

      <div className={s.tiles}>
        <div className={s.tile}>
          <span className={s.tileLabel}><Icon name="money" size={15} /> Spent</span>
          <span className={s.tileValue}>{money(sums.spent, cur)}</span>
          {engagement.budget
            ? <Meter value={Number(sums.spent || 0)} total={Number(engagement.budget)} label="Spend against budget" left={`of ${money(engagement.budget, cur)} budget`} right={`${Math.round((Number(sums.spent || 0) / Number(engagement.budget)) * 100)}%`} />
            : <span className={s.tileNote}>No budget set</span>}
        </div>
        {engagement.billing === 'time' ? (
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="clock" size={15} /> Hours logged</span>
            <span className={s.tileValue}>{Number(sums.hours_logged || 0)}</span>
            <span className={s.tileNote}>{waitingWeeks ? `${waitingWeeks} ${waitingWeeks === 1 ? 'week' : 'weeks'} to approve` : 'Nothing waiting'}</span>
          </div>
        ) : (
          <div className={s.tile}>
            <span className={s.tileLabel}><Icon name="check" size={15} /> Milestones</span>
            <span className={s.tileValue}>{milestones.filter((row) => ['accepted', 'billed'].includes(row.status)).length} of {milestones.length}</span>
            <span className={s.tileNote}>{waitingMilestones ? `${waitingMilestones} delivered, to review` : `${money(milestoneTotal, cur)} in total`}</span>
          </div>
        )}
        <div className={`${s.tile} ${ready > 0 ? s.tileGood : ''}`}>
          <span className={s.tileLabel}><Icon name="invoice" size={15} /> Ready to bill</span>
          <span className={s.tileValue}>{money(ready, cur)}</span>
          <span className={s.tileNote}>{money(sums.billed, cur)} billed already</span>
        </div>
      </div>

      <div className="tabs" role="tablist">
        <button type="button" role="tab" aria-selected={tab === 'milestones'} className={tab === 'milestones' ? 'active' : ''} onClick={() => setTab('milestones')}>Milestones{milestones.length ? ` (${milestones.length})` : ''}</button>
        <button type="button" role="tab" aria-selected={tab === 'time'} className={tab === 'time' ? 'active' : ''} onClick={() => setTab('time')}>Timesheets{timesheets.length ? ` (${timesheets.length})` : ''}</button>
        <button type="button" role="tab" aria-selected={tab === 'details'} className={tab === 'details' ? 'active' : ''} onClick={() => setTab('details')}>Details</button>
      </div>

      {tab === 'milestones' && (
        <section className={s.section} aria-label="Milestones">
          <div className={s.sectionHead}>
            <span className="muted">{milestones.length ? `${money(milestoneTotal, cur)} across ${milestones.length} milestones${engagement.budget ? ` · budget ${money(engagement.budget, cur)}` : ''}` : 'Fixed amounts paid when a piece of work is accepted.'}</span>
            {isManager && <button type="button" onClick={() => setMilestone({})}><Icon name="plus" size={16} /> Add milestone</button>}
          </div>
          {engagement.budget && milestoneTotal > Number(engagement.budget) && (
            <div className={`${s.note} ${s.noteWarn}`}><Icon name="warn" size={16} /><span>The milestones add up to more than the budget.</span></div>
          )}
          {milestones.length === 0 ? (
            <div className="card"><EmptyState icon="check" title="No milestones" line="Split the work into pieces with a price each. You accept each piece, then bill it."
              action={isManager ? { label: 'Add milestone', onClick: () => setMilestone({}) } : undefined} /></div>
          ) : (
            <div className={`card ${s.milestones}`} style={{ padding: 0 }}>
              {milestones.map((row, index) => {
                const done = ['accepted', 'billed'].includes(row.status);
                const late = !done && row.due_date && row.due_date < today();
                return (
                  <div key={row.id} className={s.milestone}>
                    <span className={`${s.milestoneNo} ${done ? s.isDone : ''}`} aria-hidden="true">{done ? <Icon name="check" size={14} /> : index + 1}</span>
                    <div className={s.milestoneBody}>
                      <strong style={{ overflowWrap: 'anywhere' }}>{row.title}</strong>
                      {row.acceptance_criteria && <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>{row.acceptance_criteria}</span>}
                      <span style={{ fontSize: 'var(--text-xs)' }} className={late ? s.late : 'muted'}>{row.due_date ? `Due ${formatDate(row.due_date)}${late ? ' · late' : ''}` : 'No due date'}</span>
                      {row.delivery_note && <div className={s.note}><Icon name="inbox" size={14} /><span><strong>{first} says:</strong> {row.delivery_note}</span></div>}
                      {row.decision_note && <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>Your note: {row.decision_note}</span>}
                    </div>
                    <div className={s.milestoneSide}>
                      <strong className="num">{money(row.amount, cur)}</strong>
                      <Pill map={MILESTONE_STATUS} status={row.status} />
                      <div className="row-actions" style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                        {canEdit && ['open', 'submitted', 'rejected'].includes(row.status) && (
                          <button type="button" className={row.status === 'submitted' ? 'primary' : ''} disabled={busy} onClick={() => setDeciding({ kind: 'milestone', row, accept: true })}>Accept</button>
                        )}
                        {canEdit && row.status === 'submitted' && <button type="button" disabled={busy} onClick={() => setDeciding({ kind: 'milestone', row, accept: false })}>Send back</button>}
                        {isManager && !done && <button type="button" disabled={busy} onClick={() => setMilestone(row)}>Edit</button>}
                        {isManager && ['open', 'rejected'].includes(row.status) && <button type="button" className="danger" disabled={busy} onClick={() => removeMilestone(row)}>Remove</button>}
                      </div>
                    </div>
                  </div>
                );
              })}
            </div>
          )}
        </section>
      )}

      {tab === 'time' && (
        <section className={s.section} aria-label="Timesheets">
          {engagement.billing === 'milestones' && timesheets.length === 0 ? (
            <div className="card"><EmptyState compact icon="clock" title="Paid by milestones" line="This engagement is paid per milestone, so there are no hours to log." action={{ label: 'See milestones', onClick: () => setTab('milestones') }} /></div>
          ) : timesheets.length === 0 ? (
            <div className="card"><EmptyState icon="clock" title="No hours yet" line={`${first} logs hours each week in their contractor portal. Each week lands here for you to approve.`}
              action={contractor && isManager ? { label: 'Get their portal link', href: `/dashboard/workforce/contractors?open=${contractor.id}` } : undefined} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Week of</th><th>Days</th><th>Total</th><th>Value</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {timesheets.map((row) => {
                    const { units, value } = weekValue(row);
                    return (
                      <tr key={row.id}>
                        <td>
                          {formatDate(row.week_start)}
                          {row.note && <div className="muted" style={{ maxWidth: 220, whiteSpace: 'normal' }}>{row.note}</div>}
                          {row.decision_note && <div className="muted" style={{ maxWidth: 220, whiteSpace: 'normal' }}>Your note: {row.decision_note}</div>}
                        </td>
                        <td style={{ minWidth: 230 }}>
                          <div className={s.week}>
                            {DAYS.map((day, index) => {
                              const hours = Number(row.hours?.[index] || 0);
                              return <span key={day} className={`${s.day} ${hours ? '' : s.isZero}`}><small>{day}</small>{hours}</span>;
                            })}
                          </div>
                        </td>
                        <td className="num">{Number(row.total_hours)} h{engagement.unit === 'day' && <div className="muted">{units} days</div>}</td>
                        <td className="num">{money(value, cur)}</td>
                        <td><Pill map={TIMESHEET_STATUS} status={row.status} /></td>
                        <td>
                          <div className="row-actions" style={{ flexWrap: 'wrap' }}>
                            {canEdit && row.status === 'submitted' && <button type="button" className="primary" disabled={busy} onClick={() => setDeciding({ kind: 'timesheet', row, accept: true })}>Approve</button>}
                            {canEdit && ['submitted', 'approved'].includes(row.status) && <button type="button" disabled={busy} onClick={() => setDeciding({ kind: 'timesheet', row, accept: false })}>Send back</button>}
                          </div>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </section>
      )}

      {tab === 'details' && (
        <section className="card stack" aria-label="Details">
          <dl className={s.facts2}>
            <div><dt>Role</dt><dd>{engagement.role}</dd></div>
            <div><dt>Pay</dt><dd>{engagement.billing === 'milestones' ? 'By milestone' : rateText(engagement.rate, cur, engagement.unit)}</dd></div>
            {engagement.unit === 'day' && <div><dt>Hours in a day</dt><dd>{Number(engagement.hours_per_day)}</dd></div>}
            <div><dt>Budget</dt><dd>{engagement.budget ? money(engagement.budget, cur) : '—'}</dd></div>
            <div><dt>Currency</dt><dd>{cur}</dd></div>
            <div><dt>Created</dt><dd>{formatDate(engagement.created_at)}</dd></div>
            {engagement.job_request_id && <div><dt>From request</dt><dd><Link href={`/dashboard/workforce/requests/${engagement.job_request_id}`}>Open the job request</Link></dd></div>}
            <div><dt>Signed agreement</dt><dd>{engagement.document_url && /^https?:\/\//i.test(engagement.document_url)
              ? <a href={engagement.document_url} target="_blank" rel="noopener noreferrer">Open document <Icon name="external" size={12} /></a>
              : <span className="muted">Not linked{isManager ? ' · add it with Edit' : ''}</span>}</dd></div>
          </dl>
          <div>
            <h3 style={{ margin: '0 0 6px', fontSize: 'var(--text-md)' }}>Scope of work</h3>
            {engagement.scope ? <p className={s.prose}>{engagement.scope}</p> : <p className="muted" style={{ margin: 0 }}>No scope written yet.</p>}
          </div>
        </section>
      )}

      {editing && <EngagementForm engagement={engagement} onClose={() => setEditing(false)} onSaved={load} />}
      {milestone && <MilestoneForm engagementId={engagement.id} milestone={milestone.id ? milestone : undefined} currency={cur} onClose={() => setMilestone(null)} onSaved={load} />}
      {deciding && (
        <ReasonModal
          title={deciding.kind === 'milestone'
            ? (deciding.accept ? `Accept “${deciding.row.title}”` : `Send back “${deciding.row.title}”`)
            : (deciding.accept ? `Approve week of ${formatDate(deciding.row.week_start)}` : `Send back week of ${formatDate(deciding.row.week_start)}`)}
          line={deciding.accept
            ? `${deciding.kind === 'milestone' ? money(deciding.row.amount, cur) : `${Number(deciding.row.total_hours)} hours (${money(weekValue(deciding.row).value, cur)})`} becomes ready to bill.`
            : `${first} sees your note and can send it again.`}
          label={deciding.accept ? 'Note' : 'What to fix'}
          required={!deciding.accept}
          confirmLabel={deciding.accept ? (deciding.kind === 'milestone' ? 'Accept' : 'Approve') : 'Send back'}
          onClose={() => setDeciding(null)}
          onConfirm={async (note) => {
            if (deciding.kind === 'milestone') {
              await rpc('workforce', 'decide_milestone', { p_milestone: deciding.row.id, p_accept: deciding.accept, p_note: note || null });
              toast.success(deciding.accept ? 'Milestone accepted' : 'Milestone sent back', { detail: deciding.accept ? `${money(deciding.row.amount, cur)} is ready to bill` : deciding.row.title });
            } else {
              await rpc('workforce', 'decide_timesheet', { p_timesheet: deciding.row.id, p_approve: deciding.accept, p_note: note || null });
              toast.success(deciding.accept ? 'Week approved' : 'Week sent back', { detail: `${Number(deciding.row.total_hours)} hours, week of ${formatDate(deciding.row.week_start)}` });
            }
            await load();
          }}
        />
      )}
      {billing && <BillModal engagement={engagement} ready={ready} onClose={() => setBilling(false)} onDone={load} />}
    </div>
  );
}

function BillModal({ engagement, ready, onClose, onDone }: { engagement: any; ready: number; onClose: () => void; onDone: () => void }) {
  const base = getBaseCurrency();
  const foreign = engagement.currency !== base;
  const [date, setDate] = useState(today());
  const [rate, setRate] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('workforce', 'bill_engagement', { p_engagement: engagement.id, p_date: date, p_rate: foreign ? Number(rate) : null });
        const parts = [result.weeks ? `${result.weeks} ${result.weeks === 1 ? 'week' : 'weeks'}` : '', result.milestones ? `${result.milestones} ${result.milestones === 1 ? 'milestone' : 'milestones'}` : ''].filter(Boolean).join(' and ');
        toast.success(`Bill ${result.bill_number || ''} created`, {
          detail: `${money(result.amount, result.currency)} for ${parts}. It is waiting in Accounting.`,
          action: { label: 'Open bills', onClick: () => { window.location.href = '/dashboard/accounting/bills'; } }
        });
        await onDone();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Create a bill" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted" style={{ marginTop: 0 }}>
          Puts {money(ready, engagement.currency)} of approved time and accepted milestones on one bill in Accounting, so you can pay it like any supplier.
        </p>
        <div className="form-grid">
          <label>Bill date<input type="date" required value={date} onChange={(e) => setDate(e.target.value)} /></label>
          {foreign && (
            <label>1 {engagement.currency} in {base}<input type="number" required min="0.000001" step="any" value={rate} onChange={(e) => setRate(e.target.value)} /></label>
          )}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} className="primary">Create bill</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
