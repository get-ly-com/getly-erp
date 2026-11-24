import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, Loading, Person, PersonSelect, Pill, Stat, Tabs, confirmDelete, day, daysFrom, dueText, hasText, openRow, todayIso, useRpc, ListFilter } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Processing() {
  return <AppShell><ProcessingApp /></AppShell>;
}

type Tone = 'good' | 'warn' | 'bad' | 'info' | 'muted';
type Transfer = { country: string; recipient: string; safeguard: string };
type RetentionLink = { record_type: string; period_value: number; period_unit: 'months' | 'years'; trigger_event: string; end_action: string; legal_hold: boolean };
type Activity = {
  id: string; name: string; purpose: string; owner_id: string | null; owner: string | null; role: string; controller_name: string;
  lawful_basis: string; basis_note: string; special_category: boolean; special_condition: string | null; criminal_data: boolean;
  data_subjects: string[]; data_categories: string[]; recipients: string; processors: string; transfers: Transfer[];
  system_name: string; security_measures: string; retention_id: string | null; retention_note: string; retention: RetentionLink | null;
  dpia_screening: string[]; dpia_required: boolean; status: string; starter_key: string | null;
  last_reviewed_on: string | null; review_on: string | null; notes: string; updated_at: string;
  dpia_count: number; dpia_signed: boolean; dpia_status: string | null;
};
type Risk = { id?: string; risk: string; likelihood: string; severity: string; mitigation: string; residual: string };
type Dpia = {
  id: string; activity_id: string; activity: string; title: string; description: string; necessity: string; proportionality: string;
  status: string; dpo_advice: string; dpo_advice_on: string | null; signoff_by_id: string | null; signoff_by: string | null;
  signoff_on: string | null; outcome: string | null; outcome_note: string; next_review_on: string | null; updated_at: string; risks: Risk[];
};
type RetentionOption = { id: string; record_type: string; period_value: number; period_unit: 'months' | 'years'; trigger_event: string };
type Data = {
  activities: Activity[]; dpias: Dpia[]; retention: RetentionOption[]; people: Person[]; can_manage: boolean;
  stats: { activities: number; special: number; transfers: number; dpia_outstanding: number; review_due: number; no_retention: number };
};

const ROLE: Record<string, string> = { controller: 'Controller', joint_controller: 'Joint controller', processor: 'Processor' };
const BASIS: Record<string, { label: string; ref: string }> = {
  consent: { label: 'Consent', ref: '6(1)(a)' },
  contract: { label: 'Contract', ref: '6(1)(b)' },
  legal_obligation: { label: 'Legal obligation', ref: '6(1)(c)' },
  vital_interests: { label: 'Vital interests', ref: '6(1)(d)' },
  public_task: { label: 'Public task', ref: '6(1)(e)' },
  legitimate_interests: { label: 'Legitimate interests', ref: '6(1)(f)' }
};
const CONDITION: Record<string, string> = {
  explicit_consent: '9(2)(a) Explicit consent',
  employment: '9(2)(b) Employment, social security and social protection law',
  vital_interests: '9(2)(c) Vital interests',
  not_for_profit: '9(2)(d) Not-for-profit body, members only',
  made_public: '9(2)(e) Made public by the person',
  legal_claims: '9(2)(f) Legal claims or courts',
  substantial_public_interest: '9(2)(g) Substantial public interest',
  health_care: '9(2)(h) Health or social care, occupational medicine',
  public_health: '9(2)(i) Public health',
  archiving_research: '9(2)(j) Archiving, research or statistics'
};
const SUBJECTS: Record<string, string> = {
  staff: 'Staff', customers: 'Customers', candidates: 'Candidates', suppliers: 'Suppliers', children: 'Children',
  prospects: 'Prospects and leads', website_visitors: 'Website visitors', public: 'Members of the public', other: 'Other'
};
const CATEGORIES: Record<string, string> = {
  identity: 'Identity', contact: 'Contact details', financial: 'Financial', employment: 'Employment', health: 'Health',
  biometric: 'Biometric', location: 'Location', online_identifiers: 'Online identifiers and cookies', images: 'Images and video',
  communications: 'Messages and calls', criminal: 'Criminal records', other: 'Other'
};
const SAFEGUARD: Record<string, string> = {
  adequacy: 'Adequacy decision', sccs: 'Standard contractual clauses', bcrs: 'Binding corporate rules', derogation: 'Article 49 derogation', other: 'Other'
};
const SCREENING: Record<string, string> = {
  evaluation_scoring: 'Evaluates or scores people, including profiling',
  automated_decisions: 'Automated decisions with legal or similar significant effect',
  systematic_monitoring: 'Systematic monitoring, such as CCTV or tracking',
  sensitive_data: 'Special category, criminal or highly personal data',
  large_scale: 'Processing on a large scale',
  matching_datasets: 'Matches or combines datasets',
  vulnerable_subjects: 'Vulnerable people, such as children, staff or patients',
  innovative_tech: 'New technology, such as AI or biometrics',
  prevents_rights: 'Stops people using a service or exercising a right'
};
const STATUS: Record<string, { label: string; tone: Tone }> = {
  draft: { label: 'Draft', tone: 'muted' }, active: { label: 'Active', tone: 'good' },
  under_review: { label: 'Under review', tone: 'warn' }, retired: { label: 'Retired', tone: 'muted' }
};
const DPIA_STATUS: Record<string, { label: string; tone: Tone }> = {
  draft: { label: 'Draft', tone: 'muted' }, in_review: { label: 'With the DPO', tone: 'warn' }, signed_off: { label: 'Signed off', tone: 'good' }
};
const OUTCOME: Record<string, { label: string; tone: Tone }> = {
  proceed: { label: 'Proceed', tone: 'good' }, proceed_with_changes: { label: 'Proceed with changes', tone: 'info' },
  consult_regulator: { label: 'Consult the regulator', tone: 'bad' }
};
const LIKELIHOOD: Record<string, string> = { remote: 'Remote', possible: 'Possible', probable: 'Probable' };
const SEVERITY: Record<string, string> = { minimal: 'Minimal', significant: 'Significant', severe: 'Severe' };
const LEVEL: Record<string, { label: string; tone: Tone }> = { low: { label: 'Low', tone: 'good' }, medium: { label: 'Medium', tone: 'warn' }, high: { label: 'High', tone: 'bad' } };
const TRIGGER_SHORT: Record<string, string> = {
  created: 'from creation', year_end: 'after year end', contract_end: 'after contract end', employee_leaves: 'after leaving',
  last_contact: 'after last contact', case_closed: 'after closure'
};
const ADVICE = 'Starter entries are a starting point to check with your adviser or DPO. They are not legal advice.';

const inherent = (r: Risk) => {
  const score = ({ remote: 1, possible: 2, probable: 3 } as Record<string, number>)[r.likelihood] * ({ minimal: 1, significant: 2, severe: 3 } as Record<string, number>)[r.severity];
  return score >= 6 ? 'high' : score >= 3 ? 'medium' : 'low';
};
const period = (r: { period_value: number; period_unit: 'months' | 'years' }) => `${r.period_value} ${r.period_value === 1 ? r.period_unit.slice(0, -1) : r.period_unit}`;
const reviewDue = (a: Activity) => a.status !== 'retired' && (!a.review_on || a.review_on <= todayIso());
const dpiaOutstanding = (a: Activity) => a.status !== 'retired' && a.dpia_required && !a.dpia_signed;
const list = (keys: string[], labels: Record<string, string>) => keys.map((k) => labels[k] || k).join(', ');
const transferText = (t: Transfer[]) => t.map((x) => `${x.country}${x.recipient ? ` (${x.recipient})` : ''}: ${SAFEGUARD[x.safeguard] || x.safeguard}`).join('; ');

type Tab = 'register' | 'dpias';
type View = 'all' | 'special' | 'transfers' | 'dpia' | 'review';
const TITLE = 'Processing register';
const LINE = 'Your record of processing activities under article 30: what personal data you use, why, on what basis, who gets it and how long you keep it. Run a DPIA where the risk is high.';

function ProcessingApp() {
  const router = useRouter();
  const { data, error, reload } = useRpc<Data>('processing');
  const [tab, setTab] = useState<Tab>('register');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Activity | 'new' | null>(null);
  const [dpiaOpen, setDpiaOpen] = useState<string | null>(null);
  const [dpiaEditing, setDpiaEditing] = useState<Dpia | { activity_id: string } | 'new' | null>(null);
  const [signing, setSigning] = useState<Dpia | null>(null);
  const [starter, setStarter] = useState(false);
  const [printing, setPrinting] = useState(false);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('all');
  const [dq, setDq] = useState('');

  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);
  useEffect(() => {
    if (!printing) return;
    const done = () => setPrinting(false);
    window.addEventListener('afterprint', done);
    const t = setTimeout(() => window.print(), 100);
    return () => { clearTimeout(t); window.removeEventListener('afterprint', done); };
  }, [printing]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const can = data.can_manage;
  const s = data.stats;
  const matching = data.activities.filter((a) => hasText(q, a.name, a.purpose, a.system_name, a.owner, a.processors, a.recipients, BASIS[a.lawful_basis]?.label, list(a.data_subjects, SUBJECTS)));
  const inView = (a: Activity, v: View) => v === 'all' || (v === 'special' ? a.special_category || a.criminal_data
    : v === 'transfers' ? a.transfers.length > 0 : v === 'dpia' ? dpiaOutstanding(a) : reviewDue(a));
  const shown = matching.filter((a) => inView(a, view));
  const viewCount = (v: View) => matching.filter((a) => inView(a, v)).length;
  const current = data.activities.find((a) => a.id === openId) || null;
  const currentDpia = data.dpias.find((d) => d.id === dpiaOpen) || null;
  const dpiaShown = data.dpias.filter((d) => hasText(dq, d.title, d.activity, d.signoff_by, DPIA_STATUS[d.status]?.label));

  const exportCsv = () => {
    downloadCsv(`processing-register-${todayIso()}.csv`, [
      ['Activity', 'Purpose', 'Owner', 'Role', 'Controller', 'Lawful basis', 'Basis note', 'Special category data', 'Article 9 condition', 'Criminal offence data',
        'Data subjects', 'Data categories', 'Recipients', 'Processors and vendors', 'International transfers', 'System', 'Security measures',
        'Retention', 'Retention note', 'DPIA screening', 'DPIA required', 'DPIA status', 'Status', 'Last reviewed', 'Next review'],
      ...data.activities.map((a) => [
        a.name, a.purpose, a.owner || '', ROLE[a.role], a.controller_name, `${BASIS[a.lawful_basis].label} (art. ${BASIS[a.lawful_basis].ref})`, a.basis_note,
        a.special_category ? 'Yes' : 'No', a.special_condition ? CONDITION[a.special_condition] : '', a.criminal_data ? 'Yes' : 'No',
        list(a.data_subjects, SUBJECTS), list(a.data_categories, CATEGORIES), a.recipients, a.processors, transferText(a.transfers), a.system_name,
        a.security_measures, a.retention ? `${a.retention.record_type}: ${period(a.retention)} ${TRIGGER_SHORT[a.retention.trigger_event] || ''}` : '',
        a.retention_note, list(a.dpia_screening, SCREENING), a.dpia_required ? 'Yes' : 'No',
        a.dpia_status ? DPIA_STATUS[a.dpia_status].label : a.dpia_required ? 'Not started' : '', STATUS[a.status].label,
        a.last_reviewed_on || '', a.review_on || ''
      ])
    ]);
  };

  if (printing) return <PrintRegister activities={data.activities} onBack={() => setPrinting(false)} />;

  return (
    <GovPage title={TITLE} line={LINE} actions={<>
      {data.activities.length > 0 && <button className="always" onClick={exportCsv}>Export CSV</button>}
      {data.activities.length > 0 && <button className="always" onClick={() => setPrinting(true)}>Print</button>}
      {can && <button onClick={() => setStarter(true)}>Load common activities</button>}
      {can && (tab === 'dpias'
        ? <button className="primary" onClick={() => setDpiaEditing('new')} disabled={!data.activities.length}>Start a DPIA</button>
        : <button className="primary" onClick={() => setEditing('new')}>Add an activity</button>)}
    </>}>
      <div className="stats">
        <Stat label="Activities" value={s.activities} note={`${data.activities.length - s.activities} retired`} />
        <Stat label="Special category or criminal data" value={s.special} tone={s.special ? 'warn' : undefined} note="Each needs an article 9 or 10 condition" />
        <Stat label="International transfers" value={s.transfers} note="Activities sending data abroad" />
        <Stat label="DPIAs outstanding" value={s.dpia_outstanding} tone={s.dpia_outstanding ? 'bad' : 'good'} note={s.dpia_outstanding ? 'Needed but not signed off' : 'None outstanding'} />
        <Stat label="Due for review" value={s.review_due} tone={s.review_due ? 'warn' : 'good'} note={s.no_retention ? `${s.no_retention} without a retention rule` : 'Every activity has a retention rule'} />
      </div>

      {can && <Tabs<Tab> value={tab} onChange={setTab} options={[{ id: 'register', label: `Register (${data.activities.length})` }, { id: 'dpias', label: `DPIAs (${data.dpias.length})` }]} />}

      {tab === 'register' || !can ? (
        <div className="card table-wrap">
          {data.activities.length === 0 ? (
            <EmptyState icon="docs" title="No processing activities yet" line="List each way you use personal data, such as payroll, recruitment or marketing email. Load common activities to start faster."
              action={can ? { label: 'Load common activities', onClick: () => setStarter(true) } : undefined} />
          ) : (
            <>
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search activities, systems or vendors" value={view} onChange={setView} shown={shown.length} noun="activities"
              options={[{ value: 'all', label: `All (${viewCount('all')})` }, { value: 'special', label: `Special data (${viewCount('special')})` },
                { value: 'transfers', label: `Transfers (${viewCount('transfers')})` }, { value: 'dpia', label: `DPIA needed (${viewCount('dpia')})` },
                { value: 'review', label: `Review due (${viewCount('review')})` }]} />
            {shown.length === 0 ? <EmptyState compact icon="docs" title="No activities match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /> : (
            <table>
              <thead><tr><th>Activity</th><th>Lawful basis</th><th>Whose data</th><th>Where it lives</th><th>Kept for</th><th>DPIA</th><th>Review</th></tr></thead>
              <tbody>
                {shown.map((a) => (
                  <tr key={a.id} {...openRow(() => setOpenId(a.id))}>
                    <td className="wrap"><strong>{a.name}</strong>
                      <div className="muted small">{ROLE[a.role]}{a.owner ? ` · ${a.owner}` : ''}</div>
                      <div className={g.items}>
                        {a.status !== 'active' && <Pill tone={STATUS[a.status].tone}>{STATUS[a.status].label}</Pill>}
                        {(a.special_category || a.criminal_data) && <Pill tone="warn">{a.special_category ? 'Special category' : 'Criminal data'}</Pill>}
                        {a.transfers.length > 0 && <Pill tone="info">Transfer abroad</Pill>}
                      </div>
                    </td>
                    <td>{BASIS[a.lawful_basis].label}<div className="muted small">Art. {BASIS[a.lawful_basis].ref}</div></td>
                    <td className="wrap">{list(a.data_subjects, SUBJECTS) || <span className="muted">Not set</span>}</td>
                    <td>{a.system_name || <span className="muted">Not set</span>}</td>
                    <td>{a.retention ? <>{period(a.retention)}<div className="muted small">{TRIGGER_SHORT[a.retention.trigger_event]}</div></> : <span className="muted">No rule linked</span>}</td>
                    <td><DpiaPill a={a} /></td>
                    <td>{a.review_on ? <><span className={reviewDue(a) ? g.bad : ''}>{day(a.review_on)}</span>{reviewDue(a) && <div className="muted small">{dueText(a.review_on)}</div>}</> : <span className={g.bad}>Not set</span>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            )}
            </>
          )}
        </div>
      ) : (
        <div className="card table-wrap">
          {data.dpias.length === 0 ? (
            <EmptyState icon="docs" title="No DPIAs yet" line="Run a data protection impact assessment before you start processing that is likely to be high risk, such as CCTV, monitoring or profiling."
              action={data.activities.length ? { label: 'Start a DPIA', onClick: () => setDpiaEditing('new') } : undefined} />
          ) : (
            <>
            <ListFilter<View> q={dq} onQ={setDq} placeholder="Search DPIAs" shown={dpiaShown.length} noun="DPIAs" />
            {dpiaShown.length === 0 ? <EmptyState compact icon="docs" title="No DPIAs match" line="Try another search." action={{ label: 'Clear search', onClick: () => setDq('') }} /> : (
            <table>
              <thead><tr><th>DPIA</th><th>Activity</th><th>Risks</th><th>Status</th><th>Outcome</th><th>Next review</th></tr></thead>
              <tbody>
                {dpiaShown.map((d) => {
                  const high = d.risks.filter((r) => r.residual === 'high').length;
                  return (
                    <tr key={d.id} {...openRow(() => setDpiaOpen(d.id))}>
                      <td className="wrap"><strong>{d.title}</strong></td>
                      <td className="wrap">{d.activity}</td>
                      <td>{d.risks.length}{high > 0 && <div><Pill tone="bad">{high} high residual</Pill></div>}</td>
                      <td><Pill tone={DPIA_STATUS[d.status].tone}>{DPIA_STATUS[d.status].label}</Pill></td>
                      <td>{d.outcome ? <Pill tone={OUTCOME[d.outcome].tone}>{OUTCOME[d.outcome].label}</Pill> : <span className="muted">Not signed off</span>}</td>
                      <td>{d.next_review_on ? <span className={(daysFrom(d.next_review_on) ?? 0) < 0 ? g.bad : ''}>{day(d.next_review_on)}</span> : <span className="muted">-</span>}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
            )}
            </>
          )}
        </div>
      )}

      <Drawer open={!!current} title={current?.name || ''} subtitle={current ? `${ROLE[current.role]} · ${BASIS[current.lawful_basis].label}` : ''} width={680}
        onClose={() => { setOpenId(null); if (router.query.id) router.replace('/dashboard/governance/processing', undefined, { shallow: true }); }}
        footer={current && can ? <button onClick={() => setEditing(current)}>Edit</button> : undefined}>
        {current && <ActivityDetail a={current} can={can} dpias={data.dpias.filter((d) => d.activity_id === current.id)} onChanged={reload}
          onOpenDpia={(id) => { setOpenId(null); setTab('dpias'); setDpiaOpen(id); }}
          onStartDpia={() => setDpiaEditing({ activity_id: current.id })} />}
      </Drawer>

      <Drawer open={!!currentDpia} title={currentDpia?.title || ''} subtitle={currentDpia ? `${currentDpia.activity} · ${DPIA_STATUS[currentDpia.status].label}` : ''} width={720}
        onClose={() => setDpiaOpen(null)}
        footer={currentDpia && can ? <>
          <button onClick={() => setDpiaEditing(currentDpia)}>Edit</button>
          <button className="primary" onClick={() => setSigning(currentDpia)}>{currentDpia.status === 'signed_off' ? 'Sign off again' : 'Sign off'}</button>
        </> : undefined}>
        {currentDpia && <DpiaDetail d={currentDpia} />}
      </Drawer>

      {editing && <ActivityForm activity={editing === 'new' ? null : editing} people={data.people} retention={data.retention} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} onDeleted={() => { setEditing(null); setOpenId(null); reload(); }} />}
      {dpiaEditing && <DpiaForm initial={dpiaEditing} activities={data.activities} onClose={() => setDpiaEditing(null)}
        onSaved={(id) => { setDpiaEditing(null); setOpenId(null); setTab('dpias'); reload(); setDpiaOpen(id); }}
        onDeleted={() => { setDpiaEditing(null); setDpiaOpen(null); reload(); }} />}
      {signing && <SignOffForm dpia={signing} people={data.people} onClose={() => setSigning(null)} onDone={() => { setSigning(null); reload(); }} />}
      {starter && <StarterForm onClose={() => setStarter(false)} onDone={() => { setStarter(false); setTab('register'); reload(); }} />}
    </GovPage>
  );
}

function DpiaPill({ a }: { a: Activity }) {
  if (a.dpia_status) return <Pill tone={DPIA_STATUS[a.dpia_status].tone}>{DPIA_STATUS[a.dpia_status].label}</Pill>;
  if (a.dpia_required) return <Pill tone={a.status === 'retired' ? 'muted' : 'bad'}>Needed</Pill>;
  return <span className="muted small">Not needed</span>;
}

function ActivityDetail({ a, can, dpias, onChanged, onOpenDpia, onStartDpia }: {
  a: Activity; can: boolean; dpias: Dpia[]; onChanged: () => void; onOpenDpia: (id: string) => void; onStartDpia: () => void;
}) {
  const { busy, run } = useSubmit();
  const review = () => run(async () => {
    try {
      const next = await rpc<string>('grc', 'review_processing_activity', { p_id: a.id });
      toast.success('Marked as reviewed', { detail: `Next review ${day(next)}` });
      onChanged();
    } catch (err: any) { toast.error('Couldn’t mark it reviewed', { detail: err.message }); }
  });
  const d = daysFrom(a.review_on);

  return (
    <div>
      {dpiaOutstanding(a) && (
        <div className={g.section}>
          <p className="notice" style={{ margin: 0 }}><strong>A DPIA is needed.</strong> The screening shows this processing is likely to be high risk. Complete and sign off a DPIA before you start or change it.</p>
        </div>
      )}
      <div className={g.section}>
        <h4>Purpose</h4>
        <span style={{ whiteSpace: 'pre-wrap' }}>{a.purpose || <span className="muted">Not written yet</span>}</span>
      </div>
      <div className={g.section}>
        <h4>Basis</h4>
        <dl className={g.kv}>
          <div><dt>Our role</dt><dd>{ROLE[a.role]}{a.controller_name ? ` for ${a.controller_name}` : ''}</dd></div>
          <div><dt>Lawful basis</dt><dd>{BASIS[a.lawful_basis].label}, art. {BASIS[a.lawful_basis].ref}</dd></div>
          <div><dt>Special category data</dt><dd>{a.special_category ? (a.special_condition ? CONDITION[a.special_condition] : 'Yes') : 'No'}</dd></div>
          <div><dt>Criminal offence data</dt><dd>{a.criminal_data ? 'Yes' : 'No'}</dd></div>
          <div><dt>Owner</dt><dd>{a.owner || 'No owner'}</dd></div>
          <div><dt>Status</dt><dd><Pill tone={STATUS[a.status].tone}>{STATUS[a.status].label}</Pill></dd></div>
        </dl>
        {a.basis_note && <span className="small" style={{ whiteSpace: 'pre-wrap' }}>{a.basis_note}</span>}
      </div>
      <div className={g.section}>
        <h4>Data</h4>
        <dl className={g.kv}>
          <div><dt>Whose data</dt><dd>{list(a.data_subjects, SUBJECTS) || 'Not set'}</dd></div>
          <div><dt>Kinds of data</dt><dd>{list(a.data_categories, CATEGORIES) || 'Not set'}</dd></div>
          <div><dt>Recipients</dt><dd>{a.recipients || 'None listed'}</dd></div>
          <div><dt>Processors and vendors</dt><dd>{a.processors || 'None listed'}</dd></div>
          <div><dt>Where it lives</dt><dd>{a.system_name || 'Not set'}</dd></div>
        </dl>
      </div>
      <div className={g.section}>
        <h4>International transfers{a.transfers.length > 0 && <Pill tone="info">{a.transfers.length}</Pill>}</h4>
        {a.transfers.length === 0 ? <span className="muted small">No transfers outside your country recorded.</span> : (
          <ul className={g.list}>
            {a.transfers.map((t, i) => <li key={i}><div className={g.grow}><span>{t.country}{t.recipient ? `, ${t.recipient}` : ''}</span><span className="muted small">{SAFEGUARD[t.safeguard]}</span></div></li>)}
          </ul>
        )}
      </div>
      <div className={g.section}>
        <h4>Security measures</h4>
        <span className="small" style={{ whiteSpace: 'pre-wrap' }}>{a.security_measures || <span className="muted">Not written yet</span>}</span>
      </div>
      <div className={g.section}>
        <h4>Retention</h4>
        {a.retention
          ? <span>{a.retention.record_type}: keep {period(a.retention)} {TRIGGER_SHORT[a.retention.trigger_event]}.{a.retention.legal_hold ? ' On legal hold.' : ''} <Link href={`/dashboard/governance/retention?id=${a.retention_id}`} className="small">Open the rule</Link></span>
          : <span className="muted small">No retention rule linked. <Link href="/dashboard/governance/retention">Set one in the retention schedule</Link>.</span>}
        {a.retention_note && <span className="small">{a.retention_note}</span>}
      </div>
      <div className={g.section}>
        <h4>DPIA screening<span className="muted small">{a.dpia_screening.length} of 9 criteria</span></h4>
        {a.dpia_screening.length === 0 ? <span className="muted small">None of the high-risk criteria apply.</span>
          : <ul className={g.list}>{a.dpia_screening.map((k) => <li key={k}>{SCREENING[k]}</li>)}</ul>}
        <span>{a.dpia_required ? 'A DPIA is required.' : 'A DPIA is not required.'}</span>
        {can && (
          <div className={g.section} style={{ borderTop: 0, padding: 0 }}>
            {dpias.length > 0 && (
              <ul className={g.list}>
                {dpias.map((x) => (
                  <li key={x.id}><div className={g.grow}><button className="link" onClick={() => onOpenDpia(x.id)}>{x.title}</button>
                    <span className="muted small">{DPIA_STATUS[x.status].label}{x.outcome ? ` · ${OUTCOME[x.outcome].label}` : ''}</span></div></li>
                ))}
              </ul>
            )}
            <div><button className="small" onClick={onStartDpia}>Start a DPIA</button></div>
          </div>
        )}
        {!can && a.dpia_status && <span className="muted small">Latest DPIA: {DPIA_STATUS[a.dpia_status].label}.</span>}
      </div>
      {a.notes && (
        <div className={g.section}>
          <h4>Notes</h4>
          <span className="small" style={{ whiteSpace: 'pre-wrap' }}>{a.notes}</span>
          {a.starter_key && <span className="muted small">{ADVICE}</span>}
        </div>
      )}
      <div className={g.section}>
        <h4>Review{reviewDue(a) ? <Pill tone="warn">{d !== null && d < 0 ? dueText(a.review_on) : 'Due'}</Pill> : <Pill tone="good">Up to date</Pill>}</h4>
        <span>Last reviewed {a.last_reviewed_on ? day(a.last_reviewed_on) : 'never'}. Next review {a.review_on ? day(a.review_on) : 'not set'}.</span>
        {can && <div><button className="small" disabled={busy} onClick={review}>Mark reviewed today</button></div>}
      </div>
    </div>
  );
}

function DpiaDetail({ d }: { d: Dpia }) {
  const high = d.risks.some((r) => r.residual === 'high');
  return (
    <div>
      {high && d.outcome !== 'consult_regulator' && (
        <div className={g.section}>
          <p className="notice" style={{ margin: 0 }}><strong>High residual risk.</strong> If you can’t reduce it, you must consult the regulator before you start (article 36).</p>
        </div>
      )}
      <div className={g.section}>
        <h4>Description of the processing</h4>
        <span className="small" style={{ whiteSpace: 'pre-wrap' }}>{d.description || <span className="muted">Not written yet</span>}</span>
      </div>
      <div className={g.section}>
        <h4>Necessity</h4>
        <span className="small" style={{ whiteSpace: 'pre-wrap' }}>{d.necessity || <span className="muted">Not written yet</span>}</span>
      </div>
      <div className={g.section}>
        <h4>Proportionality</h4>
        <span className="small" style={{ whiteSpace: 'pre-wrap' }}>{d.proportionality || <span className="muted">Not written yet</span>}</span>
      </div>
      <div className={g.section}>
        <h4>Risks<span className="muted small">{d.risks.length}</span></h4>
        {d.risks.length === 0 ? <span className="muted small">No risks added yet.</span> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Risk</th><th>Likelihood</th><th>Severity</th><th>Before</th><th>Mitigation</th><th>Residual</th></tr></thead>
              <tbody>
                {d.risks.map((r, i) => (
                  <tr key={r.id || i}>
                    <td className="wrap">{r.risk}</td>
                    <td>{LIKELIHOOD[r.likelihood]}</td>
                    <td>{SEVERITY[r.severity]}</td>
                    <td><Pill tone={LEVEL[inherent(r)].tone}>{LEVEL[inherent(r)].label}</Pill></td>
                    <td className="wrap">{r.mitigation || <span className="muted">None</span>}</td>
                    <td><Pill tone={LEVEL[r.residual].tone}>{LEVEL[r.residual].label}</Pill></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
      <div className={g.section}>
        <h4>DPO advice{d.dpo_advice_on && <span className="muted small">{day(d.dpo_advice_on)}</span>}</h4>
        <span className="small" style={{ whiteSpace: 'pre-wrap' }}>{d.dpo_advice || <span className="muted">Not recorded yet</span>}</span>
      </div>
      <div className={g.section}>
        <h4>Sign-off{d.outcome ? <Pill tone={OUTCOME[d.outcome].tone}>{OUTCOME[d.outcome].label}</Pill> : <Pill tone="muted">Not signed off</Pill>}</h4>
        {d.status === 'signed_off'
          ? <span>Signed off by {d.signoff_by || 'someone'} on {day(d.signoff_on)}. Next review {day(d.next_review_on)}.</span>
          : <span className="muted small">Write up necessity and proportionality, add the risks and get the DPO’s advice, then sign off.</span>}
        {d.outcome_note && <span className="small" style={{ whiteSpace: 'pre-wrap' }}>{d.outcome_note}</span>}
      </div>
    </div>
  );
}

function Checks({ options, value, onChange, label }: { options: Record<string, string>; value: string[]; onChange: (v: string[]) => void; label: string }) {
  return (
    <fieldset style={{ border: 0, padding: 0, margin: 0, display: 'grid', gap: 6 }}>
      <legend className="small" style={{ padding: 0, marginBottom: 6 }}>{label}</legend>
      <div className={g.checks}>
        {Object.entries(options).map(([k, v]) => (
          <label key={k}><input type="checkbox" checked={value.includes(k)} onChange={(e) => onChange(e.target.checked ? [...value, k] : value.filter((x) => x !== k))} /> {v}</label>
        ))}
      </div>
    </fieldset>
  );
}

function ActivityForm({ activity, people, retention, onClose, onSaved, onDeleted }: {
  activity: Activity | null; people: Person[]; retention: RetentionOption[]; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void;
}) {
  const a = activity;
  const [form, setForm] = useState({
    name: a?.name || '', purpose: a?.purpose || '', owner_id: a?.owner_id || people.find((p) => p.is_me)?.id || '', role: a?.role || 'controller',
    controller_name: a?.controller_name || '', lawful_basis: a?.lawful_basis || '', basis_note: a?.basis_note || '',
    special_category: a?.special_category ?? false, special_condition: a?.special_condition || '', criminal_data: a?.criminal_data ?? false,
    data_subjects: a?.data_subjects || [] as string[], data_categories: a?.data_categories || [] as string[], recipients: a?.recipients || '',
    processors: a?.processors || '', system_name: a?.system_name || '', security_measures: a?.security_measures || '',
    retention_id: a?.retention_id || '', retention_note: a?.retention_note || '', dpia_screening: a?.dpia_screening || [] as string[],
    status: a?.status || 'active', last_reviewed_on: a?.last_reviewed_on || '', review_on: a?.review_on || '', notes: a?.notes || ''
  });
  const [transfers, setTransfers] = useState<Transfer[]>(a?.transfers || []);
  const [dpia, setDpia] = useState<'auto' | 'yes' | 'no'>(a ? (a.dpia_required === (a.dpia_screening.length >= 2) ? 'auto' : a.dpia_required ? 'yes' : 'no') : 'auto');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: any) => setForm((now) => ({ ...now, [k]: v }));
  const suggested = form.dpia_screening.length >= 2;
  const required = dpia === 'auto' ? suggested : dpia === 'yes';

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_processing_activity', {
          p_id: a?.id || null, p_data: { ...form, transfers, dpia_required: dpia === 'auto' ? null : dpia === 'yes' }
        });
        toast.success(a ? 'Saved' : 'Activity added', { detail: required ? 'This activity needs a DPIA.' : undefined });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!a || !confirmDelete(`${a.name} from the register`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_processing', { p_kind: 'activity', p_id: a.id }); toast.success('Removed from the register'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };
  const setTransfer = (i: number, k: keyof Transfer, v: string) => setTransfers((now) => now.map((t, j) => (j === i ? { ...t, [k]: v } : t)));

  return (
    <Modal title={a ? 'Edit activity' : 'Add a processing activity'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Activity<input required maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="For example payroll or CCTV" /></label>
        <label>Purpose<textarea maxLength={4000} value={form.purpose} onChange={(e) => set('purpose', e.target.value)} placeholder="Why you use the data, in plain words" /></label>
        <div className="form-grid">
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Our role<select value={form.role} onChange={(e) => set('role', e.target.value)}>{Object.entries(ROLE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          {form.role !== 'controller' && <label>Controller<input required maxLength={200} value={form.controller_name} onChange={(e) => set('controller_name', e.target.value)} placeholder="Who you act for or with" /></label>}
          <label>Lawful basis (article 6)<select required value={form.lawful_basis} onChange={(e) => set('lawful_basis', e.target.value)}>
            <option value="">Choose</option>
            {Object.entries(BASIS).map(([k, v]) => <option key={k} value={k}>{v.label}, {v.ref}</option>)}
          </select></label>
          <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}>{Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
        </div>
        {form.lawful_basis === 'legitimate_interests' && <span className="muted small">Record your legitimate interests assessment in the basis note.</span>}
        {form.lawful_basis === 'consent' && <span className="muted small">Keep proof of each consent and make it as easy to withdraw as to give.</span>}
        <label>Basis note<textarea maxLength={2000} value={form.basis_note} onChange={(e) => set('basis_note', e.target.value)} placeholder="For example the law you rely on, or a summary of your balancing test" /></label>
        <label className={g.check}><input type="checkbox" checked={form.special_category} onChange={(e) => set('special_category', e.target.checked)} /> Includes special category data (health, ethnicity, religion, biometrics, sex life, trade union, politics, genetics)</label>
        {form.special_category && <label>Article 9 condition<select required value={form.special_condition} onChange={(e) => set('special_condition', e.target.value)}>
          <option value="">Choose</option>
          {Object.entries(CONDITION).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select></label>}
        <label className={g.check}><input type="checkbox" checked={form.criminal_data} onChange={(e) => set('criminal_data', e.target.checked)} /> Includes criminal offence data (article 10)</label>
        <div className="form-grid">
          <Checks label="Whose data" options={SUBJECTS} value={form.data_subjects} onChange={(v) => set('data_subjects', v)} />
          <Checks label="Kinds of data" options={CATEGORIES} value={form.data_categories} onChange={(v) => set('data_categories', v)} />
        </div>
        {form.data_subjects.includes('children') && <span className="muted small">Children’s data needs extra care. Check the screening questions below.</span>}
        <div className="form-grid">
          <label>Recipients<textarea maxLength={2000} value={form.recipients} onChange={(e) => set('recipients', e.target.value)} placeholder="Who you share it with, such as the tax authority" /></label>
          <label>Processors and vendors<textarea maxLength={2000} value={form.processors} onChange={(e) => set('processors', e.target.value)} placeholder="Suppliers who handle it for you" /></label>
        </div>

        <fieldset style={{ border: 0, padding: 0, margin: 0, display: 'grid', gap: 8 }}>
          <legend className="small" style={{ padding: 0, marginBottom: 6 }}>International transfers</legend>
          {transfers.length === 0 && <span className="muted small">None. Add one for each country outside yours that receives the data.</span>}
          {transfers.map((t, i) => (
            <div key={i} className={g.row} style={{ flexWrap: 'wrap' }}>
              <label>Country<input required maxLength={100} value={t.country} onChange={(e) => setTransfer(i, 'country', e.target.value)} /></label>
              <label>Recipient<input maxLength={200} value={t.recipient} onChange={(e) => setTransfer(i, 'recipient', e.target.value)} /></label>
              <label>Safeguard<select required value={t.safeguard} onChange={(e) => setTransfer(i, 'safeguard', e.target.value)}>
                <option value="">Choose</option>
                {Object.entries(SAFEGUARD).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select></label>
              <button type="button" className="small" onClick={() => setTransfers((now) => now.filter((_, j) => j !== i))} aria-label={`Remove transfer ${i + 1}`}>Remove</button>
            </div>
          ))}
          {transfers.length < 20 && <div><button type="button" className="small" onClick={() => setTransfers((now) => [...now, { country: '', recipient: '', safeguard: '' }])}>Add a transfer</button></div>}
        </fieldset>

        <div className="form-grid">
          <label>Where it lives<input maxLength={200} value={form.system_name} onChange={(e) => set('system_name', e.target.value)} placeholder="System, module or filing cabinet" /></label>
          <label>Retention rule<select value={form.retention_id} onChange={(e) => set('retention_id', e.target.value)}>
            <option value="">Not linked</option>
            {retention.map((r) => <option key={r.id} value={r.id}>{r.record_type} ({period(r)})</option>)}
          </select></label>
        </div>
        {retention.length === 0 && <span className="muted small">Your retention schedule is empty. <Link href="/dashboard/governance/retention">Set it up</Link> to link how long this data is kept.</span>}
        <label>Retention note<input maxLength={1000} value={form.retention_note} onChange={(e) => set('retention_note', e.target.value)} placeholder="Anything specific to this activity" /></label>
        <label>Security measures<textarea maxLength={4000} value={form.security_measures} onChange={(e) => set('security_measures', e.target.value)} placeholder="For example access limits, multi-factor sign-in, encryption, backups" /></label>

        <Checks label="DPIA screening: tick each that applies" options={SCREENING} value={form.dpia_screening} onChange={(v) => set('dpia_screening', v)} />
        <label>DPIA required<select value={dpia} onChange={(e) => setDpia(e.target.value as 'auto' | 'yes' | 'no')}>
          <option value="auto">Follow the screening ({suggested ? 'yes' : 'no'})</option>
          <option value="yes">Yes</option>
          <option value="no">No, and I have noted why</option>
        </select></label>
        <span className="muted small">Two or more ticks usually means a DPIA is needed. {required ? 'This activity will be marked as needing a DPIA.' : 'This activity will be marked as not needing a DPIA.'}</span>

        <div className="form-grid">
          <label>Last reviewed<input type="date" max={todayIso()} value={form.last_reviewed_on} onChange={(e) => set('last_reviewed_on', e.target.value)} /></label>
          <label>Next review<input type="date" value={form.review_on} onChange={(e) => set('review_on', e.target.value)} /></label>
        </div>
        <label>Notes<textarea maxLength={4000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        {!form.review_on && <p className="muted small" style={{ margin: 0 }}>Leave next review empty and we set it 12 months from the last review.</p>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {a && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

const blankRisk = (): Risk => ({ risk: '', likelihood: 'possible', severity: 'significant', mitigation: '', residual: 'medium' });

function DpiaForm({ initial, activities, onClose, onSaved, onDeleted }: {
  initial: Dpia | { activity_id: string } | 'new'; activities: Activity[]; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void;
}) {
  const existing = initial !== 'new' && 'id' in initial ? initial : null;
  const [form, setForm] = useState({
    activity_id: initial !== 'new' ? initial.activity_id : activities.find((x) => dpiaOutstanding(x))?.id || activities[0]?.id || '',
    title: existing?.title || '', description: existing?.description || '', necessity: existing?.necessity || '',
    proportionality: existing?.proportionality || '', status: existing && existing.status !== 'signed_off' ? existing.status : 'draft',
    dpo_advice: existing?.dpo_advice || '', dpo_advice_on: existing?.dpo_advice_on || ''
  });
  const [risks, setRisks] = useState<Risk[]>(existing?.risks.length ? existing.risks.map((r) => ({ ...r })) : [blankRisk()]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const setRisk = (i: number, k: keyof Risk, v: string) => setRisks((now) => now.map((r, j) => (j === i ? { ...r, [k]: v } : r)));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_dpia', { p_id: existing?.id || null, p_data: { ...form, risks } });
        toast.success(existing ? 'Saved' : 'DPIA started', { detail: existing?.status === 'signed_off' ? 'Editing reopened it. Sign it off again.' : undefined });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!existing || !confirmDelete(`${existing.title} and its risks`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_processing', { p_kind: 'dpia', p_id: existing.id }); toast.success('DPIA deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={existing ? 'Edit DPIA' : 'Start a DPIA'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        {existing?.status === 'signed_off' && <p className="notice" style={{ margin: 0 }}>This DPIA is signed off. Saving changes reopens it so it can be signed off again.</p>}
        <div className="form-grid">
          <label>Processing activity<select required value={form.activity_id} onChange={(e) => set('activity_id', e.target.value)}>
            {activities.map((x) => <option key={x.id} value={x.id}>{x.name}{dpiaOutstanding(x) ? ' (DPIA needed)' : ''}</option>)}
          </select></label>
          <label>Title<input maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="Leave empty to use the activity name" /></label>
          <label>Stage<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="draft">Draft</option><option value="in_review">With the DPO</option></select></label>
        </div>
        <label>Description of the processing<textarea maxLength={8000} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="What you will do with the data, how it is collected, stored, used and deleted" /></label>
        <label>Necessity<textarea maxLength={8000} value={form.necessity} onChange={(e) => set('necessity', e.target.value)} placeholder="Why this processing is needed for the purpose, and why a less intrusive way would not work" /></label>
        <label>Proportionality<textarea maxLength={8000} value={form.proportionality} onChange={(e) => set('proportionality', e.target.value)} placeholder="Data minimisation, retention, how people are told, and how they can use their rights" /></label>

        <fieldset style={{ border: 0, padding: 0, margin: 0, display: 'grid', gap: 12 }}>
          <legend className="small" style={{ padding: 0, marginBottom: 6 }}>Risks to people</legend>
          {risks.map((r, i) => (
            <div key={i} className="card" style={{ display: 'grid', gap: 8 }}>
              <label>Risk {i + 1}<textarea maxLength={2000} value={r.risk} onChange={(e) => setRisk(i, 'risk', e.target.value)} placeholder="For example footage seen by people who should not see it" /></label>
              <div className="form-grid">
                <label>Likelihood<select value={r.likelihood} onChange={(e) => setRisk(i, 'likelihood', e.target.value)}>{Object.entries(LIKELIHOOD).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
                <label>Severity<select value={r.severity} onChange={(e) => setRisk(i, 'severity', e.target.value)}>{Object.entries(SEVERITY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
                <label>Residual risk<select value={r.residual} onChange={(e) => setRisk(i, 'residual', e.target.value)}>{Object.entries(LEVEL).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
              </div>
              <span className="muted small">Before mitigation: <Pill tone={LEVEL[inherent(r)].tone}>{LEVEL[inherent(r)].label}</Pill></span>
              <label>Mitigation<textarea maxLength={4000} value={r.mitigation} onChange={(e) => setRisk(i, 'mitigation', e.target.value)} placeholder="What you will do to reduce it" /></label>
              {risks.length > 1 && <div><button type="button" className="small" onClick={() => setRisks((now) => now.filter((_, j) => j !== i))}>Remove risk</button></div>}
            </div>
          ))}
          {risks.length < 50 && <div><button type="button" className="small" onClick={() => setRisks((now) => [...now, blankRisk()])}>Add a risk</button></div>}
        </fieldset>

        <div className="form-grid">
          <label>DPO advice given on<input type="date" max={todayIso()} value={form.dpo_advice_on} onChange={(e) => set('dpo_advice_on', e.target.value)} /></label>
        </div>
        <label>DPO advice<textarea maxLength={8000} value={form.dpo_advice} onChange={(e) => set('dpo_advice', e.target.value)} placeholder="What your data protection officer advised, and whether you followed it" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {existing && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || !form.activity_id}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function SignOffForm({ dpia, people, onClose, onDone }: { dpia: Dpia; people: Person[]; onClose: () => void; onDone: () => void }) {
  const high = dpia.risks.some((r) => r.residual === 'high');
  const [form, setForm] = useState({
    outcome: dpia.outcome || (high ? 'consult_regulator' : 'proceed'), signoff_by: dpia.signoff_by_id || people.find((p) => p.is_me)?.id || '',
    signoff_on: todayIso(), next_review_on: '', outcome_note: dpia.outcome_note || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const next = await rpc<string>('grc', 'sign_off_dpia', { p_id: dpia.id, p_data: form });
        toast.success('DPIA signed off', { detail: `Next review ${day(next)}` });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Sign off the DPIA" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Outcome<select value={form.outcome} onChange={(e) => set('outcome', e.target.value)}>{Object.entries(OUTCOME).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
        {high && <p className="notice" style={{ margin: 0 }}>A high residual risk is left. You must consult the regulator before you start (article 36), unless you reduce the risk first.</p>}
        <div className="form-grid">
          <PersonSelect people={people} value={form.signoff_by} onChange={(v) => set('signoff_by', v)} label="Signed off by" allowNone={false} />
          <label>Date<input type="date" required max={todayIso()} value={form.signoff_on} onChange={(e) => set('signoff_on', e.target.value)} /></label>
          <label>Next review<input type="date" value={form.next_review_on} onChange={(e) => set('next_review_on', e.target.value)} /></label>
        </div>
        <label>Note<textarea maxLength={4000} value={form.outcome_note} onChange={(e) => set('outcome_note', e.target.value)} placeholder="For example the changes you agreed to make" /></label>
        {!form.next_review_on && <span className="muted small">Leave next review empty and we set it 12 months after sign-off.</span>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Sign off</button></div>
      </form>
    </Modal>
  );
}

function StarterForm({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const n = await rpc<number>('grc', 'load_processing_starter', {});
        if (n > 0) toast.success(`${n} activities added`, { detail: 'They are drafts marked due for review so you check each one.' });
        else toast.success('Nothing new to add', { detail: 'The common activities are already in your register.' });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Load common activities" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <span className="muted small">Adds six common activities as drafts: payroll, recruitment, customer CRM, marketing email, CCTV and website analytics, each with a typical purpose, lawful basis, data and security measures. Where your retention schedule has the matching starter row, it is linked. Activities you already loaded are skipped.</span>
        <p className="notice" style={{ margin: 0 }}>{ADVICE} Your purposes, vendors and transfers will differ, so edit each one before you rely on it.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Load activities</button></div>
      </form>
    </Modal>
  );
}

function PrintRegister({ activities, onBack }: { activities: Activity[]; onBack: () => void }) {
  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Record of processing activities</h1>
          <p className="muted">Article 30 GDPR. Printed {day(todayIso())}. {activities.length} activities.</p>
        </div>
        <div className="no-print"><button onClick={onBack}>Back</button> <button className="primary" onClick={() => window.print()}>Print</button></div>
      </div>
      {activities.map((a) => (
        <div key={a.id} className="card" style={{ breakInside: 'avoid' }}>
          <h3 style={{ margin: '0 0 8px' }}>{a.name} <span className="muted small">{STATUS[a.status].label}</span></h3>
          <dl className={g.kv}>
            <div><dt>Purpose</dt><dd>{a.purpose || '-'}</dd></div>
            <div><dt>Owner and role</dt><dd>{a.owner || 'No owner'}, {ROLE[a.role]}{a.controller_name ? ` for ${a.controller_name}` : ''}</dd></div>
            <div><dt>Lawful basis</dt><dd>{BASIS[a.lawful_basis].label}, art. {BASIS[a.lawful_basis].ref}{a.basis_note ? `. ${a.basis_note}` : ''}</dd></div>
            <div><dt>Special category</dt><dd>{a.special_category ? CONDITION[a.special_condition || ''] || 'Yes' : 'No'}{a.criminal_data ? '; criminal offence data' : ''}</dd></div>
            <div><dt>Data subjects</dt><dd>{list(a.data_subjects, SUBJECTS) || '-'}</dd></div>
            <div><dt>Data categories</dt><dd>{list(a.data_categories, CATEGORIES) || '-'}</dd></div>
            <div><dt>Recipients</dt><dd>{a.recipients || '-'}</dd></div>
            <div><dt>Processors</dt><dd>{a.processors || '-'}</dd></div>
            <div><dt>Transfers</dt><dd>{transferText(a.transfers) || 'None'}</dd></div>
            <div><dt>System</dt><dd>{a.system_name || '-'}</dd></div>
            <div><dt>Security</dt><dd>{a.security_measures || '-'}</dd></div>
            <div><dt>Retention</dt><dd>{a.retention ? `${a.retention.record_type}: ${period(a.retention)} ${TRIGGER_SHORT[a.retention.trigger_event] || ''}` : 'Not linked'}{a.retention_note ? `. ${a.retention_note}` : ''}</dd></div>
            <div><dt>DPIA</dt><dd>{a.dpia_required ? `Required${a.dpia_status ? `, ${DPIA_STATUS[a.dpia_status].label.toLowerCase()}` : ', not started'}` : 'Not required'}</dd></div>
            <div><dt>Reviewed</dt><dd>{a.last_reviewed_on ? day(a.last_reviewed_on) : 'Never'}; next {a.review_on ? day(a.review_on) : 'not set'}</dd></div>
          </dl>
        </div>
      ))}
    </div>
  );
}
