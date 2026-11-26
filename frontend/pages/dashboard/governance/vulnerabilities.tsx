import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { GovPage, ListFilter, Loading, Person, PersonSelect, Pill, Stat, confirmDelete, day, dueText, hasText, openRow, todayIso, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Vulnerability register: security weaknesses from scans, pen tests, advisories and reports, each with a fix-by
// date from the company's SLA for its severity. Server side: grc.vulnerabilities_list and friends in migration 922d.
export default function Vulnerabilities() {
  return <AppShell><VulnApp /></AppShell>;
}

type Severity = 'critical' | 'high' | 'medium' | 'low';
type Status = 'open' | 'in_progress' | 'fixed' | 'accepted' | 'false_positive';
type Vuln = {
  id: string; number: number; title: string; description: string; asset: string; severity: Severity; cvss: number | null; cve: string;
  source: string; found_on: string; due_on: string; due_reason: string; sla_days: number; owner_id: string | null; owner: string | null;
  status: Status; fixed_on: string | null; fix_notes: string; accepted_reason: string; accepted_until: string | null; accepted_by: string | null;
  risk_id: string | null; risk: string | null; reported_by: string | null; open: boolean; overdue: boolean; met_sla: boolean | null; days_open: number; can_edit: boolean;
};
type Data = {
  can_manage: boolean; settings: Record<Severity, number>; people: Person[]; risks: { id: string; title: string }[]; items: Vuln[];
  stats: { open: number; open_critical: number; open_high: number; overdue: number; due_week: number; fixed_90: number; met_90: number; avg_fix_days: number | null; accepted_review: number };
};

const SEV: Record<Severity, { label: string; tone: 'bad' | 'warn' | 'info' | 'muted' }> = {
  critical: { label: 'Critical', tone: 'bad' }, high: { label: 'High', tone: 'warn' }, medium: { label: 'Medium', tone: 'info' }, low: { label: 'Low', tone: 'muted' }
};
const STATUS: Record<Status, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  open: { label: 'Open', tone: 'warn' }, in_progress: { label: 'Being fixed', tone: 'info' }, fixed: { label: 'Fixed', tone: 'good' },
  accepted: { label: 'Risk accepted', tone: 'muted' }, false_positive: { label: 'False positive', tone: 'muted' }
};
const SOURCE: Record<string, string> = {
  scan: 'Vulnerability scan', pentest: 'Penetration test', bug_report: 'Bug report', advisory: 'Supplier advisory', audit: 'Audit', internal: 'Found by staff', other: 'Other'
};
const addDays = (iso: string, n: number) => { const d = new Date(`${iso}T00:00:00`); d.setDate(d.getDate() + n); return d.toISOString().slice(0, 10); };
type View = 'open' | 'overdue' | 'closed' | 'all';
const TITLE = 'Vulnerabilities';
const LINE = 'Record security weaknesses, who fixes each one and by when. Fix-by dates follow your SLA for each severity.';

function VulnApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Data>('vulnerabilities_list');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('open');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Vuln | 'new' | null>(null);
  const [slas, setSlas] = useState(false);

  useEffect(() => { if (typeof router.query.id === 'string') setOpenId(router.query.id); }, [router.query.id]);
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const matching = data.items.filter((v) => hasText(q, v.title, v.asset, v.cve, v.owner, `VULN-${v.number}`, SOURCE[v.source]));
  const inView = (v: Vuln, w: View) => w === 'all' || (w === 'open' ? v.open : w === 'overdue' ? v.overdue : !v.open);
  const shown = matching.filter((v) => inView(v, view));
  const count = (w: View) => matching.filter((v) => inView(v, w)).length;
  const open = data.items.find((v) => v.id === openId) || null;
  const metPct = data.stats.fixed_90 ? Math.round((data.stats.met_90 / data.stats.fixed_90) * 100) : null;
  const close = () => { setOpenId(null); if (router.query.id) router.replace('/dashboard/governance/vulnerabilities', undefined, { shallow: true }); };

  return (
    <GovPage title={TITLE} line={LINE} actions={<>
      {data.can_manage && <button onClick={() => setSlas(true)}>Fix-by SLAs</button>}
      {canEdit && <button className="primary" onClick={() => setEditing('new')}>Record vulnerability</button>}
    </>}>
      <div className="stats">
        <Stat label="Open" value={data.stats.open} tone={data.stats.open_critical ? 'bad' : data.stats.open ? 'warn' : 'good'}
          note={`${data.stats.open_critical} critical, ${data.stats.open_high} high`} />
        <Stat label="Past fix-by date" value={data.stats.overdue} tone={data.stats.overdue ? 'bad' : 'good'} note={`${data.stats.due_week} more due in the next 7 days`} />
        <Stat label="Fixed within SLA" value={metPct === null ? '-' : `${metPct}%`} tone={metPct === null ? undefined : metPct >= 90 ? 'good' : metPct >= 70 ? 'warn' : 'bad'}
          note={`${data.stats.fixed_90} fixed in the last 90 days`} />
        <Stat label="Average days to fix" value={data.stats.avg_fix_days ?? '-'} note={data.stats.accepted_review ? `${data.stats.accepted_review} accepted ${data.stats.accepted_review === 1 ? 'risk needs' : 'risks need'} review` : 'Last 12 months'} />
      </div>
      <p className="muted small" style={{ margin: 0 }}>
        SLAs: critical {data.settings.critical} days, high {data.settings.high}, medium {data.settings.medium}, low {data.settings.low}.
        {!data.can_manage && ' You see the items you reported or own.'}
      </p>

      <div className="card table-wrap">
        {data.items.length === 0 ? (
          <EmptyState icon="shield" title="No vulnerabilities recorded" line="Add findings from scans, pen tests and supplier advisories so each one has an owner and a fix-by date."
            action={canEdit ? { label: 'Record vulnerability', onClick: () => setEditing('new') } : undefined} />
        ) : (
          <>
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search title, asset or CVE" value={view} onChange={setView} shown={shown.length} noun="vulnerabilities"
              options={[{ value: 'open', label: `Open (${count('open')})` }, { value: 'overdue', label: `Past SLA (${count('overdue')})` },
                { value: 'closed', label: `Closed (${count('closed')})` }, { value: 'all', label: `All (${count('all')})` }]} />
            {shown.length === 0 ? <EmptyState compact tone="done" icon="check" title="Nothing here" line="Try another filter." /> : (
              <table>
                <thead><tr><th>Vulnerability</th><th>Severity</th><th>Owner</th><th>Fix by</th><th>Status</th></tr></thead>
                <tbody>
                  {shown.map((v) => (
                    <tr key={v.id} {...openRow(() => setOpenId(v.id))}>
                      <td className="wrap"><strong>{v.title}</strong><div className="muted small">VULN-{v.number}{v.asset ? ` · ${v.asset}` : ''}{v.cve ? ` · ${v.cve}` : ''}</div></td>
                      <td><Pill tone={SEV[v.severity].tone}>{SEV[v.severity].label}{v.cvss !== null ? ` ${Number(v.cvss).toFixed(1)}` : ''}</Pill></td>
                      <td>{v.owner || <span className="muted">No one yet</span>}</td>
                      <td className={v.overdue ? g.bad : ''}>{v.open ? dueText(v.due_on) : v.status === 'fixed' ? (v.met_sla ? 'Met SLA' : 'Fixed late') : '-'}</td>
                      <td><Pill tone={STATUS[v.status].tone}>{STATUS[v.status].label}</Pill></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </>
        )}
      </div>

      <Drawer open={!!open} title={open?.title || ''} subtitle={open ? `VULN-${open.number} · ${SEV[open.severity].label} · found ${day(open.found_on)}` : ''} width={620} onClose={close}
        footer={open?.can_edit && (open.open || data.can_manage) ? <button onClick={() => setEditing(open)}>Edit</button> : undefined}>
        {open && <VulnDetail v={open} canManage={data.can_manage} onChanged={reload} onDeleted={() => { close(); reload(); }} />}
      </Drawer>

      {editing && <VulnForm v={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)} onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} />}
      {slas && <SlaForm data={data} onClose={() => setSlas(false)} onSaved={() => { setSlas(false); reload(); }} />}
    </GovPage>
  );
}

function VulnDetail({ v, canManage, onChanged, onDeleted }: { v: Vuln; canManage: boolean; onChanged: () => void; onDeleted: () => void }) {
  const [mode, setMode] = useState<'fixed' | 'accepted' | 'false_positive' | null>(null);
  const [note, setNote] = useState('');
  const [date, setDate] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { setMode(null); setNote(''); setDate(''); }, [v.id]);
  const status = (s: Status, extra: Record<string, unknown> = {}) => run(async () => {
    try { await rpc('grc', 'vulnerability_status', { p_id: v.id, p_status: s, p_data: { note, ...extra } }); toast.success(STATUS[s].label); setMode(null); onChanged(); }
    catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });
  const remove = () => {
    if (!confirmDelete(`VULN-${v.number}`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_vulnerability', { p_id: v.id }); toast.success('Deleted'); onDeleted(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };
  return (
    <div>
      {v.can_edit && (
        <div className={g.section}>
          <div className={g.actions}>
            {v.status === 'open' && <button className="small" disabled={busy} onClick={() => status('in_progress')}>Start fixing</button>}
            {v.open && <button className="small primary" disabled={busy} onClick={() => setMode('fixed')}>Mark fixed</button>}
            {v.open && canManage && <button className="small" disabled={busy} onClick={() => setMode('accepted')}>Accept risk</button>}
            {v.open && canManage && <button className="small" disabled={busy} onClick={() => setMode('false_positive')}>False positive</button>}
            {!v.open && (canManage || v.status === 'fixed') && <button className="small" disabled={busy} onClick={() => status('open')}>Reopen</button>}
          </div>
          {mode && (
            <div className={g.fields} style={{ marginTop: 8 }}>
              {mode === 'fixed' && <label>Fixed on<input type="date" min={v.found_on} max={todayIso()} value={date} onChange={(e) => setDate(e.target.value)} /></label>}
              {mode === 'accepted' && <label>Review again by<input type="date" required min={addDays(todayIso(), 1)} value={date} onChange={(e) => setDate(e.target.value)} /></label>}
              <label>{mode === 'fixed' ? 'How it was fixed' : 'Why'}<textarea rows={2} maxLength={4000} value={note} onChange={(e) => setNote(e.target.value)}
                placeholder={mode === 'fixed' ? 'Patched to version 3.0.13 and rescanned clean' : mode === 'accepted' ? 'The compensating control and who agreed' : 'Why it doesn’t apply'} /></label>
              <div className={g.actions}>
                <button className="small" type="button" onClick={() => setMode(null)}>Cancel</button>
                <button className="small primary" disabled={busy || !note.trim() || (mode === 'accepted' && !date)}
                  onClick={() => status(mode, mode === 'fixed' ? { fixed_on: date || todayIso() } : mode === 'accepted' ? { accepted_until: date } : {})}>Save</button>
              </div>
            </div>
          )}
        </div>
      )}
      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Status</dt><dd>{STATUS[v.status].label}</dd></div>
          <div><dt>Severity</dt><dd>{SEV[v.severity].label}{v.cvss !== null ? `, CVSS ${Number(v.cvss).toFixed(1)}` : ''}</dd></div>
          {v.cve && <div><dt>CVE</dt><dd>{v.cve}</dd></div>}
          <div><dt>Affected</dt><dd>{v.asset || '-'}</dd></div>
          <div><dt>Found by</dt><dd>{SOURCE[v.source]}{v.reported_by ? `, recorded by ${v.reported_by}` : ''}</dd></div>
          <div><dt>Owner</dt><dd>{v.owner || 'No one yet'}</dd></div>
          <div><dt>Fix by</dt><dd className={v.overdue ? g.bad : ''}>{day(v.due_on)} ({v.sla_days} day SLA{v.due_reason ? `, changed: ${v.due_reason}` : ''})</dd></div>
          <div><dt>{v.open ? 'Open for' : 'Took'}</dt><dd>{v.days_open} days</dd></div>
          {v.fixed_on && <div><dt>Fixed</dt><dd>{day(v.fixed_on)}{v.met_sla === false ? ', after the SLA' : ''}</dd></div>}
          {v.status === 'accepted' && <div><dt>Accepted until</dt><dd>{day(v.accepted_until)}{v.accepted_by ? ` by ${v.accepted_by}` : ''}</dd></div>}
          {v.risk && <div><dt>Risk</dt><dd>{v.risk}</dd></div>}
        </dl>
      </div>
      {(v.description || v.fix_notes || v.accepted_reason) && (
        <div className={g.section}>
          {v.description && <><h4>Details</h4><pre className={g.doc}>{v.description}</pre></>}
          {v.fix_notes && <><h4>Fix</h4><pre className={g.doc}>{v.fix_notes}</pre></>}
          {v.accepted_reason && <><h4>{v.status === 'false_positive' ? 'Why it is a false positive' : 'Why the risk was accepted'}</h4><pre className={g.doc}>{v.accepted_reason}</pre></>}
        </div>
      )}
      {canManage && <div className={g.actions}><button className="small danger" disabled={busy} onClick={remove}>Delete</button></div>}
    </div>
  );
}

function VulnForm({ v, data, onClose, onSaved }: { v: Vuln | null; data: Data; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState({
    title: v?.title || '', description: v?.description || '', asset: v?.asset || '', severity: (v?.severity || 'high') as Severity,
    cvss: v?.cvss !== null && v?.cvss !== undefined ? String(v.cvss) : '', cve: v?.cve || '', source: v?.source || 'scan',
    found_on: v?.found_on || todayIso(), due_on: v?.due_on || '', due_reason: v?.due_reason || '', owner_id: v?.owner_id || '', risk_id: v?.risk_id || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof form>(k: K, val: (typeof form)[K]) => setForm((f) => ({ ...f, [k]: val }));
  const slaDue = addDays(form.found_on || todayIso(), data.settings[form.severity]);
  const due = form.due_on || slaDue;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { setError(''); const id = await rpc<string>('grc', 'save_vulnerability', { p_id: v?.id || null, p_data: form }); toast.success(v ? 'Saved' : 'Recorded', { detail: `Fix by ${day(due)}.` }); onSaved(id); }
      catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={v ? `Edit VULN-${v.number}` : 'Record vulnerability'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="Outdated OpenSSL on the web server" /></label>
        <div className="form-grid">
          <label>Severity<select value={form.severity} onChange={(e) => set('severity', e.target.value as Severity)}>
            {(Object.keys(SEV) as Severity[]).map((s) => <option key={s} value={s}>{SEV[s].label} ({data.settings[s]} days)</option>)}</select></label>
          <label>CVSS score<input type="number" step="0.1" min={0} max={10} value={form.cvss} onChange={(e) => set('cvss', e.target.value)} placeholder="9.8" /></label>
          <label>CVE<input maxLength={30} value={form.cve} onChange={(e) => set('cve', e.target.value)} placeholder="CVE-2024-12345" /></label>
          <label>What is affected<input maxLength={200} value={form.asset} onChange={(e) => set('asset', e.target.value)} placeholder="web-01, the customer portal" /></label>
          <label>Found by<select value={form.source} onChange={(e) => set('source', e.target.value)}>{Object.entries(SOURCE).map(([k, s]) => <option key={k} value={k}>{s}</option>)}</select></label>
          <label>Found on<input type="date" required max={todayIso()} value={form.found_on} onChange={(e) => set('found_on', e.target.value)} /></label>
          <PersonSelect people={data.people} label="Owner" value={form.owner_id} onChange={(val) => set('owner_id', val)} />
          <label>Fix by<input type="date" min={form.found_on} max={data.can_manage ? undefined : slaDue} value={form.due_on} onChange={(e) => set('due_on', e.target.value)} />
            {!form.due_on && <span className="muted small">{day(slaDue)} from the SLA</span>}</label>
        </div>
        {form.due_on && form.due_on !== slaDue && <label>Why a different fix-by date<input required maxLength={500} value={form.due_reason} onChange={(e) => set('due_reason', e.target.value)} placeholder="Needs a supplier patch due on 12 March" /></label>}
        {data.can_manage && data.risks.length > 0 && (
          <label>Linked risk<select value={form.risk_id} onChange={(e) => set('risk_id', e.target.value)}>
            <option value="">None</option>{data.risks.map((r) => <option key={r.id} value={r.id}>{r.title}</option>)}</select></label>
        )}
        <label>Details<textarea rows={4} maxLength={8000} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="What the scanner or tester found, and how to reproduce it" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}

function SlaForm({ data, onClose, onSaved }: { data: Data; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ critical: String(data.settings.critical), high: String(data.settings.high), medium: String(data.settings.medium), low: String(data.settings.low) });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { setError(''); await rpc('grc', 'save_vuln_settings', { p_data: form }); toast.success('SLAs saved', { detail: 'New items use them. Existing fix-by dates stay as they are.' }); onSaved(); }
      catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Fix-by SLAs" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <p className="muted small" style={{ margin: 0 }}>Days from when a vulnerability is found to when it must be fixed.</p>
        <div className="form-grid">
          {(Object.keys(SEV) as Severity[]).map((s) => (
            <label key={s}>{SEV[s].label}<input type="number" min={1} max={s === 'critical' || s === 'high' ? 365 : 730} required value={form[s]} onChange={(e) => setForm((f) => ({ ...f, [s]: e.target.value }))} /></label>
          ))}
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}
