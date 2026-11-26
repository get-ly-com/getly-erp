import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, ListFilter, Loading, Person, PersonSelect, Pill, Stat, Tabs, confirmDelete, day, dueText, hasText, openRow, todayIso, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Supplier security reviews: a security profile on each supplier that matters, questionnaires from templates
// (answered in the app or by the supplier through a private link), evidence with expiry dates, findings and
// remediation actions, and links to the processing register and the risk register.
export default function VendorRisk() {
  return <AppShell><VendorRiskApp /></AppShell>;
}

type Level = 'low' | 'medium' | 'high' | 'critical';
type Access = 'none' | 'internal' | 'personal' | 'special';
type Profile = {
  id: string; vendor_id: string; vendor_name: string; vendor_email: string | null; vendor_active: boolean;
  criticality: Level; data_access: Access; services: string; owner_id: string | null; owner: string | null; contact_email: string;
  risk_id: string | null; risk: { id: string; ref: number; title: string; status: string; residual_score: number } | null;
  review_months: number | null; effective_months: number; tier: 'low' | 'medium' | 'high'; rating: Level | null;
  last_reviewed_on: string | null; last_review_note: string; next_review_on: string; status: 'active' | 'offboarded'; notes: string;
  evidence: { count: number; expired: number; expiring: number; has_cert: boolean; has_dpa: boolean; next_expiry: string | null };
  open_findings: number; late_findings: number;
  latest: { id: string; title: string; status: AStatus; score: number | null; rating: Level | null; completed_on: string | null; method: string } | null;
};
type Question = { id?: string; position?: number; section: string; question: string; guidance: string; weight: number };
type Template = { id: string; name: string; description: string; status: 'active' | 'archived'; is_starter: boolean; questions: Question[]; used: number };
type Data = {
  profiles: Profile[]; suppliers: { id: string; name: string; email: string | null }[]; templates: Template[];
  risks: { id: string; ref: number; title: string; category: string }[];
  activities: { id: string; name: string; processors: string; status: string }[];
  people: Person[]; can_manage: boolean;
  stats: { active: number; high_tier: number; rated_high: number; unrated: number; reviews_overdue: number; reviews_soon: number;
    evidence_expired: number; evidence_expiring: number; open_findings: number; late_findings: number; open_actions: number; late_actions: number; waiting: number };
};
type AStatus = 'draft' | 'sent' | 'submitted' | 'completed' | 'cancelled';
type Answer = { id: string; position: number; section: string; question: string; guidance: string; weight: number; answer: 'yes' | 'partial' | 'no' | 'na' | null; comment: string };
type Assessment = {
  id: string; title: string; method: 'manual' | 'portal'; status: AStatus; token: string | null; contact_email: string; message: string;
  due_on: string | null; sent_at: string | null; respondent: string; submitted_at: string | null; score: number | null; live_score: number | null;
  suggested_rating: Level | null; rating: Level | null; rating_note: string; completed_on: string | null; completed_by: string | null; created_at: string; answers: Answer[];
};
type Evidence = { id: string; kind: string; title: string; issued_on: string | null; expires_on: string | null; file_path: string | null; file_name: string; note: string };
type Action = { id: string; title: string; note: string; owner_id: string | null; owner: string | null; due_on: string | null; status: 'open' | 'in_progress' | 'done'; done_at: string | null };
type Finding = {
  id: string; assessment_id: string | null; title: string; detail: string; severity: Level; status: 'open' | 'in_progress' | 'resolved' | 'accepted';
  owner_id: string | null; owner: string | null; due_on: string | null; closed_on: string | null; actions: Action[];
};
type Detail = {
  id: string; assessments: Assessment[]; evidence: Evidence[]; findings: Finding[];
  processing: { link_id: string; activity_id: string; name: string; status: string; special_category: boolean }[];
  suggested: { id: string; name: string }[];
};

const LEVEL: Record<Level, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' }> = {
  low: { label: 'Low', tone: 'good' }, medium: { label: 'Medium', tone: 'warn' }, high: { label: 'High', tone: 'bad' }, critical: { label: 'Critical', tone: 'bad' }
};
const CRITICALITY: Record<Level, string> = {
  low: 'Low: easy to replace, no impact if it stops', medium: 'Medium: some disruption if it stops',
  high: 'High: hard to replace, a key service', critical: 'Critical: we stop working without it'
};
const ACCESS: Record<Access, string> = {
  none: 'No access to our data', internal: 'Internal business data', personal: 'Personal data', special: 'Special category data (health, biometrics, beliefs)'
};
const ACCESS_SHORT: Record<Access, string> = { none: 'No data', internal: 'Internal data', personal: 'Personal data', special: 'Special category data' };
const TIER: Record<Profile['tier'], string> = { low: 'Low tier', medium: 'Medium tier', high: 'High tier' };
const MONTHS: Record<number, string> = { 3: 'Every 3 months', 6: 'Every 6 months', 12: 'Every year', 24: 'Every 2 years' };
const SECTION: Record<string, string> = {
  access_control: 'Access control', encryption: 'Encryption', incident_response: 'Incident response', backups: 'Backups and continuity',
  subprocessors: 'Subprocessors', certifications: 'Certifications and testing', other: 'Other'
};
const ANSWER: Record<string, string> = { yes: 'Yes', partial: 'Partly', no: 'No', na: 'Not applicable' };
const A_STATUS: Record<AStatus, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  draft: { label: 'Being filled in', tone: 'info' }, sent: { label: 'Sent to supplier', tone: 'warn' }, submitted: { label: 'Answered, to review', tone: 'warn' },
  completed: { label: 'Completed', tone: 'good' }, cancelled: { label: 'Cancelled', tone: 'muted' }
};
const EVIDENCE: Record<string, string> = {
  soc2_type2: 'SOC 2 Type II report', soc2_type1: 'SOC 2 Type I report', iso27001: 'ISO 27001 certificate', dpa: 'Data processing agreement (DPA)',
  pen_test: 'Penetration test', insurance: 'Cyber insurance certificate', other: 'Other'
};
const F_STATUS: Record<Finding['status'], { label: string; tone: 'good' | 'warn' | 'info' | 'muted' }> = {
  open: { label: 'Open', tone: 'warn' }, in_progress: { label: 'Being fixed', tone: 'info' }, resolved: { label: 'Resolved', tone: 'good' }, accepted: { label: 'Risk accepted', tone: 'muted' }
};
const ACT_STATUS: Record<Action['status'], { label: string; tone: 'good' | 'warn' | 'info' }> = {
  open: { label: 'Open', tone: 'warn' }, in_progress: { label: 'In progress', tone: 'info' }, done: { label: 'Done', tone: 'good' }
};
const ratingOf = (score: number | null): Level | null => (score === null ? null : score >= 85 ? 'low' : score >= 70 ? 'medium' : score >= 50 ? 'high' : 'critical');
const portalUrl = (token: string) => (typeof window === 'undefined' ? '' : `${window.location.origin}/vendor-review/${token}`);
const BUCKET = 'vendor-evidence';

type View = 'active' | 'due' | 'high' | 'evidence' | 'findings' | 'offboarded';
const TITLE = 'Supplier security reviews';
const LINE = 'Check the suppliers who hold your data or run key services: a security questionnaire, their SOC 2 or ISO 27001 report and DPA, the gaps found and who is fixing them, and a review on a schedule set by the risk.';

function VendorRiskApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Data>('vendor_risk');
  const [tab, setTab] = useState<'suppliers' | 'templates'>('suppliers');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('active');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Profile | 'new' | null>(null);

  useEffect(() => {
    if (typeof router.query.id === 'string') { setOpenId(router.query.id); setTab('suppliers'); }
  }, [router.query.id]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const today = todayIso();
  const due = (p: Profile) => p.status === 'active' && p.next_review_on <= today;
  const matching = data.profiles.filter((p) => hasText(q, p.vendor_name, p.services, p.owner, ACCESS_SHORT[p.data_access]));
  const inView = (p: Profile, v: View) => v === 'offboarded' ? p.status === 'offboarded' : p.status === 'active' && (
    v === 'active' || (v === 'due' ? due(p) : v === 'high' ? p.tier === 'high' || p.rating === 'high' || p.rating === 'critical'
      : v === 'evidence' ? p.evidence.expired > 0 || p.evidence.expiring > 0 : p.open_findings > 0));
  const shown = matching.filter((p) => inView(p, view));
  const count = (v: View) => matching.filter((p) => inView(p, v)).length;
  const open = data.profiles.find((p) => p.id === openId) || null;
  const s = data.stats;

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit && tab === 'suppliers' ? <button className="primary" onClick={() => setEditing('new')}>Add a supplier</button> : undefined}>
      <div className="stats">
        <Stat label="Suppliers reviewed" value={s.active} tone={s.unrated ? 'warn' : undefined}
          note={s.unrated ? `${s.unrated} not assessed yet` : s.high_tier ? `${s.high_tier} in the high tier` : 'Every supplier has a rating'} />
        <Stat label="Reviews due" value={s.reviews_overdue} tone={s.reviews_overdue ? 'bad' : 'good'}
          note={s.reviews_soon ? `${s.reviews_soon} more in the next 30 days` : 'Set by criticality and data access'} />
        <Stat label="Evidence expiring" value={s.evidence_expired + s.evidence_expiring} tone={s.evidence_expired ? 'bad' : s.evidence_expiring ? 'warn' : 'good'}
          note={s.evidence_expired ? `${s.evidence_expired} already expired` : 'Reports and DPAs in the next 60 days'} />
        <Stat label="Open findings" value={s.open_findings} tone={s.late_findings || s.late_actions ? 'bad' : s.open_findings ? 'warn' : 'good'}
          note={s.late_actions ? `${s.late_actions} of ${s.open_actions} actions are late` : `${s.open_actions} open ${s.open_actions === 1 ? 'action' : 'actions'}`} />
      </div>

      <Tabs<'suppliers' | 'templates'> value={tab} onChange={setTab} options={[{ id: 'suppliers', label: 'Suppliers' }, { id: 'templates', label: `Questionnaires (${data.templates.length})` }]} />

      {tab === 'templates' ? <Templates data={data} canEdit={canEdit} onChanged={reload} /> : (
        <div className="card table-wrap">
          {data.profiles.length === 0 ? (
            <EmptyState icon="check" title="No suppliers reviewed yet" line="Start with the suppliers that hold personal data or that you can’t work without, such as your cloud host, payroll provider and payment processor."
              action={canEdit ? { label: 'Add a supplier', onClick: () => setEditing('new') } : undefined} />
          ) : (
            <>
              <ListFilter<View> q={q} onQ={setQ} placeholder="Search suppliers" value={view} onChange={setView} shown={shown.length} noun="suppliers"
                options={[{ value: 'active', label: `Active (${count('active')})` }, { value: 'due', label: `Review due (${count('due')})` },
                  { value: 'high', label: `High risk (${count('high')})` }, { value: 'evidence', label: `Evidence expiring (${count('evidence')})` },
                  { value: 'findings', label: `Open findings (${count('findings')})` }, { value: 'offboarded', label: `Offboarded (${count('offboarded')})` }]} />
              {shown.length === 0 ? <EmptyState compact icon="search" title="No suppliers match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('active'); } }} /> : (
                <table>
                  <thead><tr><th>Supplier</th><th>Criticality</th><th>Data</th><th>Rating</th><th>Evidence</th><th>Findings</th><th>Next review</th></tr></thead>
                  <tbody>
                    {shown.map((p) => (
                      <tr key={p.id} {...openRow(() => setOpenId(p.id))}>
                        <td className="wrap"><strong>{p.vendor_name}</strong><div className="muted small">{p.services || 'Services not described'}{p.owner ? ` · ${p.owner}` : ''}</div></td>
                        <td><Pill tone={LEVEL[p.criticality].tone}>{LEVEL[p.criticality].label}</Pill></td>
                        <td className="small">{ACCESS_SHORT[p.data_access]}</td>
                        <td>{p.rating ? <><Pill tone={LEVEL[p.rating].tone}>{LEVEL[p.rating].label}</Pill>{p.latest?.score !== null && p.latest?.score !== undefined && p.latest.status === 'completed' && <div className="muted small">{p.latest.score}%</div>}</>
                          : p.latest && p.latest.status !== 'completed' ? <span className="muted small">{A_STATUS[p.latest.status].label}</span> : <span className={g.warn}>Not assessed</span>}</td>
                        <td className="small">{p.evidence.expired ? <span className={g.bad}>{p.evidence.expired} expired</span>
                          : p.evidence.expiring ? <span className={g.warn}>{p.evidence.expiring} expiring</span>
                          : p.evidence.count ? `${p.evidence.has_cert ? 'Report' : ''}${p.evidence.has_cert && p.evidence.has_dpa ? ', ' : ''}${p.evidence.has_dpa ? 'DPA' : ''}` || `${p.evidence.count} on file`
                          : <span className="muted">None</span>}</td>
                        <td>{p.open_findings ? <Pill tone={p.late_findings ? 'bad' : 'warn'}>{p.open_findings} open</Pill> : <span className="muted small">None</span>}</td>
                        <td>{p.status === 'active' ? <span className={due(p) ? g.bad : ''}>{day(p.next_review_on)}</span> : <span className="muted small">Offboarded</span>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              )}
            </>
          )}
        </div>
      )}

      <Drawer open={!!open} title={open?.vendor_name || ''} subtitle={open ? `${TIER[open.tier]} · ${MONTHS[open.effective_months] || `every ${open.effective_months} months`}${open.status === 'offboarded' ? ' · offboarded' : ''}` : ''} width={720}
        onClose={() => { setOpenId(null); if (router.query.id) router.replace('/dashboard/governance/vendor-risk', undefined, { shallow: true }); }}
        footer={open && canEdit ? <button onClick={() => setEditing(open)}>Edit profile</button> : undefined}>
        {open && <VendorDetail profile={open} data={data} canEdit={canEdit} onChanged={reload} />}
      </Drawer>

      {editing && <ProfileForm profile={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} onDeleted={() => { setEditing(null); setOpenId(null); reload(); }} />}
    </GovPage>
  );
}

// ============================================================ detail
function VendorDetail({ profile, data, canEdit, onChanged }: { profile: Profile; data: Data; canEdit: boolean; onChanged: () => void }) {
  const [tick, setTick] = useState(0);
  const { data: detail, error, reload } = useRpc<Detail>('vendor_risk_detail', { p_id: profile.id }, [profile.id, tick]);
  const changed = () => { setTick((n) => n + 1); onChanged(); };
  const { busy, run } = useSubmit();
  const [note, setNote] = useState('');
  const [starting, setStarting] = useState(false);
  const [answering, setAnswering] = useState<string | null>(null);
  useEffect(() => { setNote(''); setAnswering(null); }, [profile.id]);

  const isDue = profile.status === 'active' && profile.next_review_on <= todayIso();
  const reviewed = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const next = await rpc<string>('grc', 'review_vendor', { p_id: profile.id, p_note: note || null });
        toast.success('Marked as reviewed', { detail: `Next review ${day(next)}.` });
        setNote('');
        changed();
      } catch (err: any) { toast.error('Couldn’t mark it reviewed', { detail: err.message }); }
    });
  };

  if (!detail) return error ? <ErrorNotice message={error} onRetry={reload} /> : <p className="muted">Loading…</p>;
  const openAssessment = detail.assessments.find((a) => ['draft', 'sent', 'submitted'].includes(a.status));
  const current = detail.assessments.find((a) => a.id === answering) || null;

  return (
    <div>
      {isDue && <div className={g.section}><p className="notice" style={{ margin: 0 }}>This supplier’s review was due on {day(profile.next_review_on)}. Send a new questionnaire, or check the evidence and findings and mark it reviewed.</p></div>}
      {profile.evidence.expired > 0 && <div className={g.section}><p className="notice" style={{ margin: 0 }}>{profile.evidence.expired === 1 ? 'One report or agreement has' : `${profile.evidence.expired} reports or agreements have`} expired. Ask the supplier for the current one.</p></div>}
      {(profile.data_access === 'personal' || profile.data_access === 'special') && !profile.evidence.has_dpa && (
        <div className={g.section}><p className="notice" style={{ margin: 0 }}>This supplier handles personal data but there is no current data processing agreement on file. Most data protection laws require one.</p></div>
      )}

      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Criticality</dt><dd>{LEVEL[profile.criticality].label}</dd></div>
          <div><dt>Data it can reach</dt><dd>{ACCESS[profile.data_access]}</dd></div>
          <div><dt>Risk tier</dt><dd>{TIER[profile.tier]}</dd></div>
          <div><dt>Rating</dt><dd>{profile.rating ? LEVEL[profile.rating].label : 'Not assessed yet'}</dd></div>
          <div><dt>Owner</dt><dd>{profile.owner || <span className={g.warn}>No owner</span>}</dd></div>
          <div><dt>Security contact</dt><dd>{profile.contact_email || profile.vendor_email || '-'}</dd></div>
        </dl>
        {profile.services && <><h4>Services</h4><p className={g.text}>{profile.services}</p></>}
        {profile.notes && <><h4>Notes</h4><p className={g.text}>{profile.notes}</p></>}
      </div>

      <div className={g.section}>
        <h4>Review<span className="muted small">{MONTHS[profile.effective_months] || `Every ${profile.effective_months} months`}{profile.review_months ? ', chosen' : ', from the risk tier'}</span></h4>
        <dl className={g.kv}>
          <div><dt>Last reviewed</dt><dd>{profile.last_reviewed_on ? day(profile.last_reviewed_on) : 'Not yet'}</dd></div>
          {profile.status === 'active' && <div><dt>Next review</dt><dd className={isDue ? g.bad : ''}>{day(profile.next_review_on)} ({dueText(profile.next_review_on).toLowerCase()})</dd></div>}
        </dl>
        {profile.last_review_note && <span className="muted small">Last review: {profile.last_review_note}</span>}
        {(profile.rating === 'high' || profile.rating === 'critical') && <span className="muted small">Rated {profile.rating}, so it is reviewed at least every 6 months.</span>}
        {canEdit && profile.status === 'active' && (
          <form onSubmit={reviewed} className={g.row}>
            <label style={{ display: 'grid', gap: 6, fontSize: 'var(--text-sm)', flex: 1 }}>Note (optional)
              <input maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="For example: new SOC 2 report checked, no changes" />
            </label>
            <button className="small" disabled={busy}>Mark reviewed</button>
          </form>
        )}
      </div>

      <div className={g.section}>
        <h4>Assessments<span className="muted small">{detail.assessments.length}</span></h4>
        {detail.assessments.length === 0 ? <span className="muted small">No questionnaire yet. Send one to the supplier or fill it in from what they told you.</span> : (
          <ul className={g.list}>
            {detail.assessments.map((a) => (
              <li key={a.id}>
                <div className={g.grow}>
                  <button type="button" className="link" onClick={() => setAnswering(a.id)}>{a.title}</button>
                  <span className="muted small">
                    {a.method === 'portal' ? 'Sent by link' : 'Filled in here'}
                    {a.status === 'completed' ? ` · completed ${day(a.completed_on)}${a.completed_by ? ` by ${a.completed_by}` : ''}` : a.due_on ? ` · due ${day(a.due_on)}` : ''}
                    {a.status === 'completed' && a.score !== null ? ` · ${a.score}%` : a.live_score !== null ? ` · ${a.live_score}% so far` : ''}
                  </span>
                </div>
                {a.rating ? <Pill tone={LEVEL[a.rating].tone}>{LEVEL[a.rating].label}</Pill> : <Pill tone={A_STATUS[a.status].tone}>{A_STATUS[a.status].label}</Pill>}
              </li>
            ))}
          </ul>
        )}
        {canEdit && profile.status === 'active' && !openAssessment && <div className="form-actions"><button className="primary small" onClick={() => setStarting(true)}>New assessment</button></div>}
      </div>

      <EvidenceSection profile={profile} evidence={detail.evidence} canEdit={canEdit} onChanged={changed} />
      <FindingsSection profile={profile} findings={detail.findings} assessments={detail.assessments} people={data.people} canEdit={canEdit} onChanged={changed} />
      <LinksSection profile={profile} detail={detail} data={data} canEdit={canEdit} onChanged={changed} />

      {starting && <StartAssessment profile={profile} templates={data.templates} onClose={() => setStarting(false)}
        onStarted={(id) => { setStarting(false); changed(); setAnswering(id); }} />}
      {current && <AnswerForm assessment={current} profile={profile} canEdit={canEdit} canManage={data.can_manage} onClose={() => setAnswering(null)} onChanged={changed} />}
    </div>
  );
}

function StartAssessment({ profile, templates, onClose, onStarted }: { profile: Profile; templates: Template[]; onClose: () => void; onStarted: (id: string) => void }) {
  const active = templates.filter((t) => t.status === 'active');
  const [form, setForm] = useState({ template_id: active[0]?.id || '', method: 'portal', contact_email: profile.contact_email || profile.vendor_email || '', due_on: '', message: '' });
  const [error, setError] = useState('');
  const [link, setLink] = useState<{ id: string; token: string } | null>(null);
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((f) => ({ ...f, [k]: v }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const res = await rpc<{ id: string; token: string | null }>('grc', 'start_vendor_assessment', { p_profile: profile.id, p_data: form });
        if (res.token) { setLink({ id: res.id, token: res.token }); toast.success('Questionnaire ready', { detail: 'Copy the link and send it to the supplier.' }); }
        else { toast.success('Assessment started'); onStarted(res.id); }
      } catch (err: any) { setError(err.message); }
    });
  };
  const copy = async () => {
    if (!link) return;
    try { await navigator.clipboard.writeText(portalUrl(link.token)); toast.success('Link copied'); } catch { toast.error('Couldn’t copy. Select the link and copy it.'); }
  };

  if (link) {
    const url = portalUrl(link.token);
    const mail = `mailto:${encodeURIComponent(form.contact_email)}?subject=${encodeURIComponent('Security questionnaire')}&body=${encodeURIComponent(`${form.message ? form.message + '\n\n' : ''}Please answer our security questionnaire here:\n${url}`)}`;
    return (
      <Modal title="Send this link to the supplier" onClose={() => onStarted(link.id)}>
        <div className={g.fields}>
          <p className="muted small" style={{ margin: 0 }}>Anyone with the link can answer, so send it only to your contact at {profile.vendor_name}. It stops working when you complete or cancel the assessment.</p>
          <label>Private link<input readOnly value={url} onFocus={(e) => e.target.select()} /></label>
          <div className="form-actions">
            {form.contact_email && <a className="button" href={mail}>Open in email</a>}
            <button type="button" onClick={copy}>Copy link</button>
            <button type="button" className="primary" onClick={() => onStarted(link.id)}>Done</button>
          </div>
        </div>
      </Modal>
    );
  }

  return (
    <Modal title={`New assessment of ${profile.vendor_name}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Questionnaire<select value={form.template_id} onChange={(e) => set('template_id', e.target.value)}>
          {active.length === 0 && <option value="">Security review (starter, 20 questions)</option>}
          {active.map((t) => <option key={t.id} value={t.id}>{t.name} ({t.questions.length} questions)</option>)}
        </select></label>
        <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
          <legend className="small" style={{ marginBottom: 6 }}>Who answers</legend>
          <div className={g.checks}>
            <label><input type="radio" name="method" checked={form.method === 'portal'} onChange={() => set('method', 'portal')} /> The supplier, through a private link</label>
            <label><input type="radio" name="method" checked={form.method === 'manual'} onChange={() => set('method', 'manual')} /> We fill it in here</label>
          </div>
        </fieldset>
        {form.method === 'portal' && (
          <>
            <div className="form-grid">
              <label>Supplier contact email<input type="email" maxLength={200} value={form.contact_email} onChange={(e) => set('contact_email', e.target.value)} placeholder="security@supplier.com" /></label>
              <label>Answer by<input type="date" min={todayIso()} value={form.due_on} onChange={(e) => set('due_on', e.target.value)} /></label>
            </div>
            <label>Message to the supplier (optional)<textarea maxLength={2000} value={form.message} onChange={(e) => set('message', e.target.value)} placeholder="Why you’re asking and who to contact with questions" /></label>
          </>
        )}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{form.method === 'portal' ? 'Create link' : 'Start'}</button></div>
      </form>
    </Modal>
  );
}

function AnswerForm({ assessment, profile, canEdit, canManage, onClose, onChanged }: {
  assessment: Assessment; profile: Profile; canEdit: boolean; canManage: boolean; onClose: () => void; onChanged: () => void;
}) {
  const closed = assessment.status === 'completed' || assessment.status === 'cancelled';
  const editable = canEdit && !closed;
  const [answers, setAnswers] = useState(() => Object.fromEntries(assessment.answers.map((a) => [a.id, { answer: a.answer || '', comment: a.comment }])));
  const [respondent, setRespondent] = useState(assessment.respondent);
  const [rating, setRating] = useState('');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    setAnswers(Object.fromEntries(assessment.answers.map((a) => [a.id, { answer: a.answer || '', comment: a.comment }])));
    setRespondent(assessment.respondent);
  }, [assessment]);

  const setA = (id: string, k: 'answer' | 'comment', v: string) => setAnswers((now) => ({ ...now, [id]: { ...now[id], [k]: v } }));
  // Live score, the same sum the database runs
  let total = 0; let got = 0;
  assessment.answers.forEach((a) => {
    const v = answers[a.id]?.answer;
    if (v === 'yes' || v === 'partial' || v === 'no') { total += a.weight; got += a.weight * (v === 'yes' ? 1 : v === 'partial' ? 0.5 : 0); }
  });
  const score = total ? Math.round((1000 * got) / total) / 10 : null;
  const suggested = ratingOf(score);
  const missing = assessment.answers.filter((a) => !answers[a.id]?.answer).length;
  const sections = Array.from(new Set(assessment.answers.map((a) => a.section)));
  const payload = () => ({ respondent, answers: assessment.answers.map((a) => ({ id: a.id, answer: answers[a.id]?.answer || null, comment: answers[a.id]?.comment || '' })) });

  const save = () => run(async () => {
    try { await rpc('grc', 'save_vendor_answers', { p_id: assessment.id, p_data: payload() }); toast.success('Answers saved'); setError(''); onChanged(); } catch (err: any) { setError(err.message); }
  });
  const complete = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'save_vendor_answers', { p_id: assessment.id, p_data: payload() });
        const res = await rpc<{ score: number; rating: Level; next_review_on: string }>('grc', 'complete_vendor_assessment', { p_id: assessment.id, p_rating: rating || null, p_note: note || null });
        toast.success(`Rated ${LEVEL[res.rating].label.toLowerCase()} at ${res.score}%`, { detail: `Next review ${day(res.next_review_on)}. Add a finding for each gap that needs fixing.` });
        onChanged();
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  const cancel = async () => {
    if (!(await confirmDialog(assessment.method === 'portal' ? 'Cancel this assessment? The supplier’s link will stop working.' : 'Cancel this assessment?'))) return;
    run(async () => {
      try { await rpc('grc', 'cancel_vendor_assessment', { p_id: assessment.id }); toast.success('Assessment cancelled'); onChanged(); onClose(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!confirmDelete(`the assessment "${assessment.title}" and its answers`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_vendor_record', { p_kind: 'assessment', p_id: assessment.id }); toast.success('Assessment deleted'); onChanged(); onClose(); } catch (err: any) { setError(err.message); }
    });
  };
  const copy = async () => {
    if (!assessment.token) return;
    try { await navigator.clipboard.writeText(portalUrl(assessment.token)); toast.success('Link copied'); } catch { toast.error('Couldn’t copy the link'); }
  };

  return (
    <Modal title={assessment.title} onClose={onClose}>
      <form onSubmit={complete} className={g.fields}>
        <div className={g.row}>
          <Pill tone={A_STATUS[assessment.status].tone}>{A_STATUS[assessment.status].label}</Pill>
          <span className="muted small">{profile.vendor_name}{assessment.submitted_at ? ` · answered by ${assessment.respondent || 'the supplier'} ${day(assessment.submitted_at)}` : ''}</span>
        </div>
        {assessment.status === 'sent' && assessment.token && (
          <p className="notice" style={{ margin: 0 }}>Waiting for {assessment.contact_email || 'the supplier'} to answer through the private link{assessment.due_on ? ` by ${day(assessment.due_on)}` : ''}. You can also fill in answers they send another way.
            {' '}<button type="button" className="link" onClick={copy}>Copy the link</button></p>
        )}
        {assessment.status === 'submitted' && <p className="notice" style={{ margin: 0 }}>The supplier has answered. Check each answer against their evidence, correct anything you disagree with, then complete the review.</p>}

        {sections.map((sec) => (
          <fieldset key={sec} style={{ border: 0, padding: 0, margin: 0 }}>
            <legend><h4 style={{ margin: '8px 0' }}>{SECTION[sec] || sec}</h4></legend>
            <ol className={g.list} style={{ listStyle: 'none', paddingLeft: 0 }}>
              {assessment.answers.filter((a) => a.section === sec).map((a) => (
                <li key={a.id} style={{ display: 'grid', gap: 6 }}>
                  <strong style={{ fontWeight: 500 }}>{a.position}. {a.question}{a.weight === 3 ? <span className="muted small"> · key question</span> : ''}</strong>
                  {a.guidance && <span className="muted small">{a.guidance}</span>}
                  <div className="form-grid">
                    <label>Answer<select value={answers[a.id]?.answer || ''} disabled={!editable} onChange={(e) => setA(a.id, 'answer', e.target.value)}>
                      <option value="">Not answered</option>{Object.entries(ANSWER).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
                    <label>Comment<input maxLength={2000} disabled={!editable} value={answers[a.id]?.comment || ''} onChange={(e) => setA(a.id, 'comment', e.target.value)} /></label>
                  </div>
                </li>
              ))}
            </ol>
          </fieldset>
        ))}

        {assessment.status === 'completed' ? (
          <dl className={g.kv}>
            <div><dt>Score</dt><dd>{assessment.score}%</dd></div>
            <div><dt>Rating</dt><dd>{assessment.rating ? LEVEL[assessment.rating].label : '-'}{assessment.suggested_rating && assessment.rating !== assessment.suggested_rating ? ` (score suggested ${assessment.suggested_rating})` : ''}</dd></div>
            {assessment.rating_note && <div><dt>Why</dt><dd>{assessment.rating_note}</dd></div>}
          </dl>
        ) : editable && (
          <>
            <label>Answered by<input maxLength={160} value={respondent} onChange={(e) => setRespondent(e.target.value)} placeholder="Name and role at the supplier" /></label>
            <p className="muted small" style={{ margin: 0 }}>
              Score so far: <strong>{score === null ? '-' : `${score}%`}</strong>{suggested ? `, which suggests a ${suggested} rating` : ''}.
              {missing ? ` ${missing} ${missing === 1 ? 'question has' : 'questions have'} no answer yet.` : ''} Yes counts fully, partly counts half, and not applicable is left out. 85% and up is low, 70% medium, 50% high, below that critical.
            </p>
            <div className="form-grid">
              <label>Rating<select value={rating} onChange={(e) => setRating(e.target.value)}>
                <option value="">{suggested ? `${LEVEL[suggested].label}, from the score` : 'From the score'}</option>
                {(Object.keys(LEVEL) as Level[]).filter((l) => l !== suggested).map((l) => <option key={l} value={l}>{LEVEL[l].label}</option>)}</select></label>
              {rating && <label>Why a different rating<input required maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="For example: no SOC 2 report for a critical supplier" /></label>}
            </div>
          </>
        )}

        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {canEdit && (assessment.status !== 'completed' || canManage) && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          {editable && <button type="button" disabled={busy} onClick={cancel}>Cancel assessment</button>}
          {editable ? <><button type="button" disabled={busy} onClick={save}>Save answers</button><button className="primary" disabled={busy || missing > 0}>Complete review</button></>
            : <button type="button" className="primary" onClick={onClose}>Close</button>}
        </div>
      </form>
    </Modal>
  );
}

// ============================================================ evidence
function EvidenceSection({ profile, evidence, canEdit, onChanged }: { profile: Profile; evidence: Evidence[]; canEdit: boolean; onChanged: () => void }) {
  const blank = { kind: 'soc2_type2', title: '', issued_on: '', expires_on: '', note: '', file_path: '', file_name: '' };
  const [form, setForm] = useState<typeof blank | null>(null);
  const [uploading, setUploading] = useState(false);
  const { busy, run } = useSubmit();
  const today = todayIso();
  const soon = (() => { const d = new Date(); d.setDate(d.getDate() + 60); return d.toISOString().slice(0, 10); })();

  const upload = async (file: File | undefined) => {
    if (!file || !form) return;
    if (file.size > 20 * 1024 * 1024) { toast.error('That file is over 20 MB'); return; }
    setUploading(true);
    try {
      const tenant = await currentTenantId();
      const ext = (file.name.split('.').pop() || 'pdf').toLowerCase().replace(/[^a-z0-9]/g, '') || 'pdf';
      const path = `${tenant}/${crypto.randomUUID()}.${ext}`;
      const { error } = await getSupabase().storage.from(BUCKET).upload(path, file, { contentType: file.type || 'application/octet-stream' });
      if (error) throw error;
      setForm((f) => (f ? { ...f, file_path: path, file_name: file.name.slice(0, 200) } : f));
    } catch (err: any) { toast.error('Couldn’t upload the file', { detail: err.message }); } finally { setUploading(false); }
  };
  const openFile = async (path: string) => {
    const { data, error } = await getSupabase().storage.from(BUCKET).createSignedUrl(path, 300);
    if (error || !data) { toast.error('Couldn’t open the file', { detail: error?.message }); return; }
    window.open(data.signedUrl, '_blank', 'noopener');
  };
  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!form) return;
    run(async () => {
      try {
        await rpc('grc', 'save_vendor_evidence', { p_id: null, p_data: { ...form, profile_id: profile.id } });
        toast.success('Evidence added', { detail: form.expires_on ? `You’ll get a reminder before it expires on ${day(form.expires_on)}.` : undefined });
        setForm(null);
        onChanged();
      } catch (err: any) { toast.error('Couldn’t save it', { detail: err.message }); }
    });
  };
  const remove = (ev: Evidence) => {
    if (!confirmDelete(`${ev.title || EVIDENCE[ev.kind]}${ev.file_path ? ' and its file' : ''}`)) return;
    run(async () => {
      try {
        const res = await rpc<{ paths: string[] }>('grc', 'delete_vendor_record', { p_kind: 'evidence', p_id: ev.id });
        if (res?.paths?.length) await getSupabase().storage.from(BUCKET).remove(res.paths);
        toast.success('Evidence deleted');
        onChanged();
      } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };

  return (
    <div className={g.section}>
      <h4>Evidence<span className="muted small">{evidence.length}</span></h4>
      {evidence.length === 0 ? <span className="muted small">No reports or agreements on file. Ask for a SOC 2 Type II report or ISO 27001 certificate, and a signed DPA if they handle personal data.</span> : (
        <ul className={g.list}>
          {evidence.map((ev) => {
            const expired = !!ev.expires_on && ev.expires_on < today;
            const expiring = !!ev.expires_on && !expired && ev.expires_on <= soon;
            return (
              <li key={ev.id}>
                <div className={g.grow}>
                  {ev.file_path ? <button type="button" className="link" onClick={() => openFile(ev.file_path!)}>{ev.title || EVIDENCE[ev.kind]}</button> : <strong>{ev.title || EVIDENCE[ev.kind]}</strong>}
                  <span className="muted small">
                    {ev.title ? `${EVIDENCE[ev.kind]} · ` : ''}{ev.issued_on ? `issued ${day(ev.issued_on)}` : 'issue date not set'}
                    {ev.expires_on ? <> · <span className={expired ? g.bad : expiring ? g.warn : ''}>{expired ? 'expired' : 'expires'} {day(ev.expires_on)}</span></> : ' · no expiry'}
                    {ev.note ? ` · ${ev.note}` : ''}
                  </span>
                </div>
                {expired ? <Pill tone="bad">Expired</Pill> : expiring ? <Pill tone="warn">Expiring</Pill> : <Pill tone="good">Current</Pill>}
                {canEdit && <button className="small" disabled={busy} onClick={() => remove(ev)} aria-label={`Delete ${ev.title || EVIDENCE[ev.kind]}`}>Delete</button>}
              </li>
            );
          })}
        </ul>
      )}
      {canEdit && !form && <div className="form-actions"><button className="small" onClick={() => setForm(blank)}>Add evidence</button></div>}
      {canEdit && form && (
        <form onSubmit={save} className={g.fields}>
          <div className="form-grid">
            <label>Kind<select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>{Object.entries(EVIDENCE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            <label>Title (optional)<input maxLength={200} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} placeholder="For example: SOC 2 Type II, Oct 2025 to Sep 2026" /></label>
            <label>Issued<input type="date" max={today} value={form.issued_on} onChange={(e) => setForm({ ...form, issued_on: e.target.value })} /></label>
            <label>Expires<input type="date" min={form.issued_on || undefined} value={form.expires_on} onChange={(e) => setForm({ ...form, expires_on: e.target.value })} /></label>
          </div>
          {(form.kind === 'soc2_type2' || form.kind === 'soc2_type1') && !form.expires_on && <span className="muted small" style={{ marginTop: -4 }}>A SOC 2 report is usually treated as current for 12 months after its period ends.</span>}
          <label>File (PDF or image, up to 20 MB)<input type="file" accept=".pdf,.png,.jpg,.jpeg,.webp,.doc,.docx,.zip,.txt" disabled={uploading} onChange={(e) => upload(e.target.files?.[0])} />
            {uploading ? <span className="muted small">Uploading…</span> : form.file_name ? <span className="muted small">Attached: {form.file_name}</span> : null}</label>
          <label>Note (optional)<input maxLength={2000} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} placeholder="For example: two exceptions, both on change management" /></label>
          <div className="form-actions"><button type="button" onClick={() => setForm(null)}>Cancel</button><button className="primary small" disabled={busy || uploading}>Save evidence</button></div>
        </form>
      )}
    </div>
  );
}

// ============================================================ findings and actions
function FindingsSection({ profile, findings, assessments, people, canEdit, onChanged }: {
  profile: Profile; findings: Finding[]; assessments: Assessment[]; people: Person[]; canEdit: boolean; onChanged: () => void;
}) {
  const [editing, setEditing] = useState<Finding | 'new' | null>(null);
  const today = todayIso();
  const open = findings.filter((f) => f.status === 'open' || f.status === 'in_progress').length;
  return (
    <div className={g.section}>
      <h4>Findings<span className="muted small">{open} open of {findings.length}</span></h4>
      {findings.length === 0 ? <span className="muted small">No findings. Add one for each gap that needs fixing, such as no multi-factor login or an old pen test.</span> : (
        <ul className={g.list}>
          {findings.map((f) => {
            const late = (f.status === 'open' || f.status === 'in_progress') && !!f.due_on && f.due_on < today;
            const openActs = f.actions.filter((a) => a.status !== 'done').length;
            return (
              <li key={f.id}>
                <div className={g.grow}>
                  {canEdit ? <button type="button" className="link" onClick={() => setEditing(f)}>{f.title}</button> : <strong>{f.title}</strong>}
                  <span className="muted small">
                    {LEVEL[f.severity].label} · {f.owner || 'No owner'}
                    {f.closed_on ? ` · closed ${day(f.closed_on)}` : f.due_on ? <> · <span className={late ? g.bad : ''}>{dueText(f.due_on).toLowerCase()}</span></> : ' · no due date'}
                    {f.actions.length ? ` · ${openActs} of ${f.actions.length} actions open` : ''}
                  </span>
                </div>
                <Pill tone={late ? 'bad' : F_STATUS[f.status].tone}>{F_STATUS[f.status].label}</Pill>
              </li>
            );
          })}
        </ul>
      )}
      {canEdit && <div className="form-actions"><button className="small" onClick={() => setEditing('new')}>Add a finding</button></div>}
      {editing && <FindingForm profile={profile} finding={editing === 'new' ? null : editing} assessments={assessments} people={people} onClose={() => setEditing(null)}
        onChanged={onChanged} />}
    </div>
  );
}

function FindingForm({ profile, finding, assessments, people, onClose, onChanged }: {
  profile: Profile; finding: Finding | null; assessments: Assessment[]; people: Person[]; onClose: () => void; onChanged: () => void;
}) {
  const latest = assessments.find((a) => a.status !== 'cancelled');
  const [form, setForm] = useState({
    title: finding?.title || '', detail: finding?.detail || '', severity: finding?.severity || 'medium', status: finding?.status || 'open',
    owner_id: finding?.owner_id || profile.owner_id || '', due_on: finding?.due_on || '', assessment_id: finding ? finding.assessment_id || '' : latest?.id || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((f) => ({ ...f, [k]: v }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'save_vendor_finding', { p_id: finding?.id || null, p_data: { ...form, profile_id: profile.id } });
        toast.success(finding ? 'Saved' : 'Finding added', { detail: finding ? undefined : 'Add the actions that will fix it.' });
        onChanged();
        if (!finding) onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!finding || !confirmDelete(`the finding "${finding.title}" and its actions`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_vendor_record', { p_kind: 'finding', p_id: finding.id }); toast.success('Finding deleted'); onChanged(); onClose(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={finding ? 'Finding' : `New finding for ${profile.vendor_name}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Finding<input required maxLength={300} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="For example: no multi-factor login for support staff" /></label>
        <div className="form-grid">
          <label>Severity<select value={form.severity} onChange={(e) => set('severity', e.target.value)}>{(Object.keys(LEVEL) as Level[]).map((l) => <option key={l} value={l}>{LEVEL[l].label}</option>)}</select></label>
          <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}>{Object.entries(F_STATUS).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Fix by<input type="date" value={form.due_on} onChange={(e) => set('due_on', e.target.value)} /></label>
        </div>
        {assessments.length > 0 && !finding && (
          <label>From assessment<select value={form.assessment_id} onChange={(e) => set('assessment_id', e.target.value)}>
            <option value="">None</option>{assessments.filter((a) => a.status !== 'cancelled').map((a) => <option key={a.id} value={a.id}>{a.title}</option>)}</select></label>
        )}
        <label>Details<textarea maxLength={4000} value={form.detail} onChange={(e) => set('detail', e.target.value)} placeholder="What is missing, what the supplier said, and what could happen" /></label>
        {form.status === 'accepted' && <span className="muted small" style={{ marginTop: -4 }}>Record in the details who accepted the risk and why.</span>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {finding && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>{finding ? 'Close' : 'Cancel'}</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
      {finding && <FindingActions finding={finding} people={people} onChanged={onChanged} />}
    </Modal>
  );
}

function FindingActions({ finding, people, onChanged }: { finding: Finding; people: Person[]; onChanged: () => void }) {
  const blank = { title: '', owner_id: finding.owner_id || '', due_on: finding.due_on || '' };
  const [form, setForm] = useState(blank);
  const { busy, run } = useSubmit();
  const today = todayIso();
  const save = (a: Partial<Action> & { id?: string }, done: string) => run(async () => {
    try {
      await rpc('grc', 'save_vendor_action', { p_id: a.id || null, p_data: { finding_id: finding.id, ...a } });
      toast.success(done);
      setForm(blank);
      onChanged();
    } catch (err: any) { toast.error('Couldn’t save the action', { detail: err.message }); }
  });
  const remove = (a: Action) => {
    if (!confirmDelete(`the action "${a.title}"`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_vendor_record', { p_kind: 'action', p_id: a.id }); toast.success('Action deleted'); onChanged(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };
  const next = (st: Action['status']): Action['status'] => (st === 'open' ? 'in_progress' : st === 'in_progress' ? 'done' : 'open');
  const nextLabel = (st: Action['status']) => (st === 'open' ? 'Start' : st === 'in_progress' ? 'Done' : 'Reopen');

  return (
    <div className={g.section}>
      <h4>Remediation actions<span className="muted small">{finding.actions.filter((a) => a.status !== 'done').length} open of {finding.actions.length}</span></h4>
      {finding.actions.length > 0 && (
        <ul className={g.list}>
          {finding.actions.map((a) => (
            <li key={a.id}>
              <div className={g.grow}>
                <strong style={a.status === 'done' ? { textDecoration: 'line-through', fontWeight: 400 } : undefined}>{a.title}</strong>
                <span className="muted small">{a.owner || 'No owner'}{a.status === 'done' ? ` · done ${day(a.done_at)}` : a.due_on ? <> · <span className={a.due_on < today ? g.bad : ''}>{dueText(a.due_on).toLowerCase()}</span></> : ''}</span>
              </div>
              <Pill tone={a.status !== 'done' && a.due_on && a.due_on < today ? 'bad' : ACT_STATUS[a.status].tone}>{ACT_STATUS[a.status].label}</Pill>
              <span className={g.actions}>
                <button type="button" className="small" disabled={busy} onClick={() => save({ id: a.id, title: a.title, owner_id: a.owner_id, due_on: a.due_on, status: next(a.status) }, a.status === 'in_progress' ? 'Marked done' : a.status === 'done' ? 'Reopened' : 'Started')}>{nextLabel(a.status)}</button>
                <button type="button" className="small" disabled={busy} onClick={() => remove(a)} aria-label={`Delete ${a.title}`}>Delete</button>
              </span>
            </li>
          ))}
        </ul>
      )}
      <form onSubmit={(e) => { e.preventDefault(); save({ title: form.title, owner_id: form.owner_id || null, due_on: form.due_on || null, status: 'open' }, 'Action added'); }} className={g.fields}>
        <label>New action<input required maxLength={300} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} placeholder="For example: supplier turns on MFA for all support accounts" /></label>
        <div className="form-grid">
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => setForm({ ...form, owner_id: v })} />
          <label>Due<input type="date" value={form.due_on} onChange={(e) => setForm({ ...form, due_on: e.target.value })} /></label>
        </div>
        <div className="form-actions"><button className="primary small" disabled={busy || !form.title.trim()}>Add action</button></div>
      </form>
    </div>
  );
}

// ============================================================ links to the processing and risk registers
function LinksSection({ profile, detail, data, canEdit, onChanged }: { profile: Profile; detail: Detail; data: Data; canEdit: boolean; onChanged: () => void }) {
  const [pick, setPick] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { setPick(''); }, [profile.id]);
  const linked = new Set(detail.processing.map((p) => p.activity_id));
  const available = data.activities.filter((a) => !linked.has(a.id));
  const link = (id: string) => run(async () => {
    try { await rpc('grc', 'link_vendor_processing', { p_profile: profile.id, p_activity: id }); toast.success('Activity linked'); setPick(''); onChanged(); } catch (err: any) { toast.error('Couldn’t link it', { detail: err.message }); }
  });
  const unlink = (linkId: string) => run(async () => {
    try { await rpc('grc', 'delete_vendor_record', { p_kind: 'processing_link', p_id: linkId }); toast.success('Activity unlinked'); onChanged(); } catch (err: any) { toast.error('Couldn’t unlink it', { detail: err.message }); }
  });
  const raise = () => run(async () => {
    try { await rpc('grc', 'raise_vendor_risk', { p_id: profile.id }); toast.success('Risk added to the register', { detail: 'Scored from criticality, data access and the rating. Check it in the risk register.' }); onChanged(); } catch (err: any) { toast.error('Couldn’t add the risk', { detail: err.message }); }
  });

  return (
    <div className={g.section}>
      <h4>Processing register<span className="muted small">{detail.processing.length}</span></h4>
      {detail.processing.length === 0 ? <span className="muted small">Not linked to any processing activity.{profile.data_access === 'personal' || profile.data_access === 'special' ? ' Link the activities this supplier processes personal data for.' : ''}</span> : (
        <ul className={g.list}>
          {detail.processing.map((p) => (
            <li key={p.link_id}>
              <div className={g.grow}><Link href={`/dashboard/governance/processing?id=${p.activity_id}`}>{p.name}</Link>{p.special_category && <span className="muted small">Special category data</span>}</div>
              {canEdit && <button className="small" disabled={busy} onClick={() => unlink(p.link_id)} aria-label={`Unlink ${p.name}`}>Unlink</button>}
            </li>
          ))}
        </ul>
      )}
      {canEdit && detail.suggested.length > 0 && (
        <p className="muted small" style={{ margin: 0 }}>Named as a processor in: {detail.suggested.map((s, i) => (
          <span key={s.id}>{i > 0 ? ', ' : ''}<button type="button" className="link" disabled={busy} onClick={() => link(s.id)}>{s.name}</button></span>
        ))}. Choose one to link it.</p>
      )}
      {canEdit && (available.length ? (
        <form onSubmit={(e) => { e.preventDefault(); if (pick) link(pick); }} className={g.row}>
          <label style={{ display: 'grid', gap: 6, fontSize: 'var(--text-sm)' }}>Link an activity
            <select value={pick} onChange={(e) => setPick(e.target.value)}><option value="">Choose an activity</option>{available.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select>
          </label>
          <button className="small" disabled={busy || !pick}>Link</button>
        </form>
      ) : data.activities.length === 0 ? <span className="muted small">No processing activities yet. Add them in the <Link href="/dashboard/governance/processing">processing register</Link>.</span> : null)}

      <h4 style={{ marginTop: 'var(--s-4)' }}>Risk register</h4>
      {profile.risk ? (
        <ul className={g.list}>
          <li>
            <div className={g.grow}><Link href={`/dashboard/governance/risks?id=${profile.risk.id}`}>R-{profile.risk.ref} {profile.risk.title}</Link><span className="muted small">Residual score {profile.risk.residual_score}{profile.risk.status === 'closed' ? ' · closed' : ''}</span></div>
          </li>
        </ul>
      ) : (
        <>
          <span className="muted small">Not linked to a risk. Link an existing risk from Edit profile, or add one for this supplier.</span>
          {canEdit && <div className="form-actions"><button className="small" disabled={busy} onClick={raise}>Add a supplier risk</button></div>}
        </>
      )}
    </div>
  );
}

// ============================================================ profile form
function ProfileForm({ profile, data, onClose, onSaved, onDeleted }: { profile: Profile | null; data: Data; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void }) {
  const [form, setForm] = useState({
    vendor_id: profile?.vendor_id || data.suppliers[0]?.id || '', criticality: profile?.criticality || 'medium', data_access: profile?.data_access || 'none',
    services: profile?.services || '', owner_id: profile ? profile.owner_id || '' : data.people.find((p) => p.is_me)?.id || '',
    contact_email: profile?.contact_email || '', risk_id: profile?.risk_id || '', review_months: profile?.review_months ? String(profile.review_months) : '',
    status: profile?.status || 'active', notes: profile?.notes || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((f) => ({ ...f, [k]: v }));
  const tier = form.criticality === 'critical' || form.data_access === 'special' || (form.criticality === 'high' && form.data_access === 'personal') ? 'high'
    : form.criticality === 'high' || form.criticality === 'medium' || form.data_access === 'personal' ? 'medium' : 'low';
  const tierMonths = tier === 'high' ? 6 : tier === 'medium' ? 12 : 24;

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_vendor_profile', { p_id: profile?.id || null, p_data: form });
        toast.success(profile ? 'Saved' : 'Supplier added', { detail: profile ? undefined : 'Start an assessment and add their reports.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!profile || !confirmDelete(`the security profile of ${profile.vendor_name}, with its assessments, evidence files and findings. The supplier itself stays. To keep the history, mark it offboarded instead`)) return;
    run(async () => {
      try {
        const res = await rpc<{ paths: string[] }>('grc', 'delete_vendor_record', { p_kind: 'profile', p_id: profile.id });
        if (res?.paths?.length) await getSupabase().storage.from(BUCKET).remove(res.paths);
        toast.success('Profile deleted');
        onDeleted();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={profile ? `Edit ${profile.vendor_name}` : 'Add a supplier'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        {!profile && (data.suppliers.length ? (
          <label>Supplier<select required value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
            {data.suppliers.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select>
            <span className="muted small">From your suppliers list. Not there? Add them in <Link href="/dashboard/accounting/vendors">Suppliers</Link> first.</span></label>
        ) : <p className="notice" style={{ margin: 0 }}>Every supplier already has a profile. Add new suppliers in <Link href="/dashboard/accounting/vendors">Suppliers</Link> first.</p>)}
        <div className="form-grid">
          <label>How critical<select value={form.criticality} onChange={(e) => set('criticality', e.target.value)}>{(Object.keys(CRITICALITY) as Level[]).map((l) => <option key={l} value={l}>{CRITICALITY[l]}</option>)}</select></label>
          <label>Data it can reach<select value={form.data_access} onChange={(e) => set('data_access', e.target.value)}>{(Object.keys(ACCESS) as Access[]).map((a) => <option key={a} value={a}>{ACCESS[a]}</option>)}</select></label>
        </div>
        <label>Services provided<textarea maxLength={2000} value={form.services} onChange={(e) => set('services', e.target.value)} placeholder="For example: cloud hosting for the customer app and its database" /></label>
        <div className="form-grid">
          <PersonSelect people={data.people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Supplier security contact<input type="email" maxLength={200} value={form.contact_email} onChange={(e) => set('contact_email', e.target.value)} placeholder="security@supplier.com" /></label>
          <label>Review<select value={form.review_months} onChange={(e) => set('review_months', e.target.value)}>
            <option value="">{MONTHS[tierMonths]}, from the {tier} risk tier</option>
            {Object.entries(MONTHS).filter(([k]) => Number(k) !== tierMonths).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Linked risk<select value={form.risk_id} onChange={(e) => set('risk_id', e.target.value)}>
            <option value="">None</option>
            {data.risks.map((r) => <option key={r.id} value={r.id}>R-{r.ref} {r.title}</option>)}
            {profile?.risk && !data.risks.some((r) => r.id === profile.risk!.id) && <option value={profile.risk.id}>R-{profile.risk.ref} {profile.risk.title} (closed)</option>}</select></label>
          {profile && <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="active">Active</option><option value="offboarded">Offboarded, no longer used</option></select></label>}
        </div>
        <span className="muted small" style={{ marginTop: -4 }}>High tier suppliers are reviewed every 6 months, medium every year, low every 2 years. A supplier rated high or critical is always reviewed within 6 months.</span>
        <label>Notes<textarea maxLength={4000} value={form.notes} onChange={(e) => set('notes', e.target.value)} placeholder="Contract dates, exit plan, anything a reviewer should know" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {profile && data.can_manage && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || (!profile && !form.vendor_id)}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

// ============================================================ questionnaire templates
function Templates({ data, canEdit, onChanged }: { data: Data; canEdit: boolean; onChanged: () => void }) {
  const [editing, setEditing] = useState<Template | 'new' | null>(null);
  const { busy, run } = useSubmit();
  const hasStarter = data.templates.some((t) => t.is_starter);
  const addStarter = () => run(async () => {
    try { await rpc('grc', 'add_vendor_starter_template'); toast.success('Starter questionnaire added', { detail: '20 questions. Edit them to fit your suppliers.' }); onChanged(); } catch (err: any) { toast.error('Couldn’t add it', { detail: err.message }); }
  });

  return (
    <div className="card table-wrap">
      {data.templates.length === 0 ? (
        <EmptyState icon="docs" title="No questionnaires yet" line="Start with the 20 question security review: access control, encryption, incident response, backups, subprocessors and certifications. It is also used when you start an assessment without choosing one."
          action={canEdit ? { label: 'Add the starter questionnaire', onClick: addStarter } : undefined} />
      ) : (
        <>
          <table>
            <thead><tr><th>Questionnaire</th><th>Questions</th><th>Used</th><th>Status</th></tr></thead>
            <tbody>
              {data.templates.map((t) => (
                <tr key={t.id} {...openRow(() => setEditing(t))}>
                  <td className="wrap"><strong>{t.name}</strong>{t.description && <div className="muted small">{t.description}</div>}</td>
                  <td>{t.questions.length}</td>
                  <td>{t.used}</td>
                  <td><Pill tone={t.status === 'active' ? 'good' : 'muted'}>{t.status === 'active' ? 'Active' : 'Archived'}</Pill></td>
                </tr>
              ))}
            </tbody>
          </table>
          <div className="form-actions" style={{ padding: 'var(--s-3)' }}>
            {canEdit && !hasStarter && <button disabled={busy} onClick={addStarter}>Add the starter questionnaire</button>}
            {data.can_manage && <button className="primary" onClick={() => setEditing('new')}>New questionnaire</button>}
          </div>
        </>
      )}
      {!data.can_manage && data.templates.length > 0 && <p className="muted small" style={{ padding: '0 var(--s-3) var(--s-3)', margin: 0 }}>An owner or admin edits questionnaires.</p>}
      {editing && <TemplateForm template={editing === 'new' ? null : editing} canManage={data.can_manage} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); onChanged(); }} />}
    </div>
  );
}

function TemplateForm({ template, canManage, onClose, onSaved }: { template: Template | null; canManage: boolean; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ name: template?.name || '', description: template?.description || '', status: template?.status || 'active' });
  const [questions, setQuestions] = useState<Question[]>(template?.questions.map((q) => ({ ...q })) || [{ section: 'access_control', question: '', guidance: '', weight: 2 }]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const setQ = (i: number, k: keyof Question, v: string | number) => setQuestions((qs) => qs.map((q, j) => (j === i ? { ...q, [k]: v } : q)));
  const move = (i: number, d: number) => setQuestions((qs) => { const n = [...qs]; const j = i + d; if (j < 0 || j >= n.length) return qs; [n[i], n[j]] = [n[j], n[i]]; return n; });

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'save_vendor_template', { p_id: template?.id || null, p_data: { ...form, questions: questions.map(({ section, question, guidance, weight }) => ({ section, question, guidance, weight })) } });
        toast.success(template ? 'Saved' : 'Questionnaire added', { detail: template?.used ? 'Past assessments keep the questions they were sent with.' : undefined });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!template || !confirmDelete(`the questionnaire "${template.name}". Past assessments keep their questions and answers`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_vendor_record', { p_kind: 'template', p_id: template.id }); toast.success('Questionnaire deleted'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={template ? template.name : 'New questionnaire'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <fieldset disabled={!canManage} style={{ border: 0, padding: 0, margin: 0, display: 'grid', gap: 'var(--s-3)' }}>
          <div className="form-grid">
            <label>Name<input required maxLength={160} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="For example: Payment processor review" /></label>
            <label>Status<select value={form.status} onChange={(e) => setForm({ ...form, status: e.target.value as Template['status'] })}><option value="active">Active</option><option value="archived">Archived</option></select></label>
          </div>
          <label>Description<input maxLength={2000} value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></label>
          <h4 style={{ margin: 0 }}>Questions<span className="muted small"> {questions.length}. Weight 3 is a key question, 1 is minor.</span></h4>
          <ol className={g.list} style={{ listStyle: 'none', paddingLeft: 0 }}>
            {questions.map((q, i) => (
              <li key={i} style={{ display: 'grid', gap: 6 }}>
                <label>Question {i + 1}<input required maxLength={500} value={q.question} onChange={(e) => setQ(i, 'question', e.target.value)} /></label>
                <div className="form-grid">
                  <label>Section<select value={q.section} onChange={(e) => setQ(i, 'section', e.target.value)}>{Object.entries(SECTION).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
                  <label>Weight<select value={q.weight} onChange={(e) => setQ(i, 'weight', Number(e.target.value))}><option value={1}>1, minor</option><option value={2}>2, normal</option><option value={3}>3, key</option></select></label>
                  <label>Help for the supplier<input maxLength={1000} value={q.guidance} onChange={(e) => setQ(i, 'guidance', e.target.value)} /></label>
                </div>
                {canManage && (
                  <span className={g.actions}>
                    <button type="button" className="small" disabled={i === 0} onClick={() => move(i, -1)} aria-label={`Move question ${i + 1} up`}>Up</button>
                    <button type="button" className="small" disabled={i === questions.length - 1} onClick={() => move(i, 1)} aria-label={`Move question ${i + 1} down`}>Down</button>
                    <button type="button" className="small" disabled={questions.length === 1} onClick={() => setQuestions((qs) => qs.filter((_, j) => j !== i))} aria-label={`Remove question ${i + 1}`}>Remove</button>
                  </span>
                )}
              </li>
            ))}
          </ol>
          {canManage && <div><button type="button" className="small" onClick={() => setQuestions((qs) => [...qs, { section: qs[qs.length - 1]?.section || 'other', question: '', guidance: '', weight: 2 }])}>Add a question</button></div>}
        </fieldset>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {template && canManage && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>{canManage ? 'Cancel' : 'Close'}</button>{canManage && <button className="primary" disabled={busy}>Save</button>}
        </div>
      </form>
    </Modal>
  );
}
