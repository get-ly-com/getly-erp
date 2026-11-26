import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import { SkeletonText } from '@/components/Skeleton';
import AppShell, { useAccount } from '@/components/AppShell';
import { openFile } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import EvidenceForm, { EvidencePayload } from '@/components/GovEvidence';
import { CONTROL_STATE, FREQUENCY, GovPage, Loading, PersonSelect, Pill, SEVERITY, Stat, confirmDelete, day, dueText, todayIso, useRpc, openRow } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import type { ComplianceData, Control } from '@/lib/governance';

export default function Controls() {
  return <AppShell><ControlsApp /></AppShell>;
}

type Filter = 'all' | 'attention' | 'failing' | 'working' | 'auto';
type Detail = {
  evidence: { id: string; kind: string; title: string; url: string | null; note: string; document_id: string | null; file_name: string | null; file_path: string | null; result: any; collected_on: string; review_by: string | null; expired: boolean; added_by: string | null }[];
  tests: { id: string; tested_on: string; result: string; notes: string; tested_by: string | null }[];
  findings: { id: string; audit_id: string; title: string; severity: string; status: string }[];
};

const TITLE = 'Controls and evidence';
const LINE = 'What you do to stay in control, who owns it, how often it is tested, and the proof. Get-ly checks some of them for you from your own settings.';
const ATTENTION = ['no_evidence', 'evidence_expired', 'not_tested', 'test_overdue'];

function ControlsApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<ComplianceData>('compliance');
  const [filter, setFilter] = useState<Filter>('all');
  const [q, setQ] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Control | 'new' | null>(null);

  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);

  const itemsById = useMemo(() => new Map((data?.items || []).map((i) => [i.id, i])), [data]);
  const fwName = useMemo(() => new Map((data?.frameworks || []).map((f) => [f.id, f.name])), [data]);
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const active = data.controls.filter((c) => c.status === 'active');
  const term = q.trim().toLowerCase();
  const inFilter = (c: (typeof data.controls)[number], f: Filter) => {
    if (f === 'all') return true;
    if (f === 'attention') return ATTENTION.includes(c.state);
    if (f === 'failing') return c.state === 'failing';
    if (f === 'working') return c.state === 'effective';
    return !!c.auto_check;
  };
  const matches = data.controls.filter((c) => !term || c.title.toLowerCase().includes(term) || `c-${String(c.ref).padStart(2, '0')}`.includes(term));
  const count = (f: Filter) => matches.filter((c) => inFilter(c, f)).length;
  const shown = matches.filter((c) => {
    if (filter === 'all') return true;
    if (filter === 'attention') return ATTENTION.includes(c.state);
    if (filter === 'failing') return c.state === 'failing';
    if (filter === 'working') return c.state === 'effective';
    return !!c.auto_check;
  });
  const open = data.controls.find((c) => c.id === openId) || null;
  const close = () => {
    setOpenId(null);
    if (router.query.id) router.replace('/dashboard/governance/controls', undefined, { shallow: true });
  };

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? <button className="primary" onClick={() => setEditing('new')}>New control</button> : undefined}>
      <div className="stats">
        <Stat label="Working" value={`${active.filter((c) => c.state === 'effective').length} of ${active.length}`} tone="good" note="Current evidence and a passed test" />
        <Stat label="Failing" value={active.filter((c) => c.state === 'failing').length} tone={active.some((c) => c.state === 'failing') ? 'bad' : 'good'} note="A test or automatic check failed" />
        <Stat label="Need attention" value={active.filter((c) => ATTENTION.includes(c.state)).length} tone={active.some((c) => ATTENTION.includes(c.state)) ? 'warn' : 'good'} note="Evidence missing or out of date, or a test is due" />
        <Stat label="Checked by Get-ly" value={active.filter((c) => c.auto_check).length} note="Evidence collected automatically" />
      </div>

      {data.due.length > 0 && (
        <section className="card">
          <h3 className={g.cardTitle}>Evidence to collect again<span>Review date in the next 30 days or already passed</span></h3>
          <ul className={g.list}>
            {data.due.map((d) => (
              <li key={d.id}>
                <div className={g.grow}><button type="button" className="link always" onClick={() => setOpenId(d.control_id)}>{d.control}</button><span className="muted small">{d.title}</span></div>
                <Pill tone={d.review_by < todayIso() ? 'bad' : 'warn'}>{d.review_by < todayIso() ? `Was due ${day(d.review_by)}` : `Review by ${day(d.review_by)}`}</Pill>
              </li>
            ))}
          </ul>
        </section>
      )}

      <div className="card table-wrap">
        <div className="report-filters">
          <input type="search" aria-label="Search controls" placeholder="Search by name or C-number" value={q} onChange={(e) => setQ(e.target.value)} />
          <Segmented<Filter> label="Show controls" value={filter} onChange={setFilter} options={[
            { value: 'all', label: `All (${count('all')})` }, { value: 'attention', label: `Needs attention (${count('attention')})` }, { value: 'failing', label: `Failing (${count('failing')})` },
            { value: 'working', label: `Working (${count('working')})` }, { value: 'auto', label: `Checked by Get-ly (${count('auto')})` }
          ]} />
          <span className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'control' : 'controls'} shown</span>
        </div>
        {data.controls.length === 0 ? (
          <EmptyState icon="check" title="No controls yet" line="Add a framework first and Get-ly sets up the controls it can check for you. Then add your own."
            action={{ label: 'Go to frameworks', href: '/dashboard/governance/compliance' }} />
        ) : shown.length === 0 ? (
          <EmptyState compact icon="check" title="No controls match" line={term ? `Nothing matches “${q.trim()}” here.` : 'No controls match this filter.'} action={{ label: 'Clear filters', onClick: () => { setFilter('all'); setQ(''); } }} />
        ) : (
          <table>
            <thead><tr><th>Control</th><th>Owner</th><th>Tested</th><th>Evidence</th><th>Covers</th><th>Status</th></tr></thead>
            <tbody>
              {shown.map((c) => (
                <tr key={c.id} {...openRow(() => setOpenId(c.id))}>
                  <td className="wrap"><strong>C-{String(c.ref).padStart(2, '0')}</strong> {c.title}{c.auto_check && <div className="muted small">Checked by Get-ly{c.auto?.summary ? `: ${c.auto.summary}` : ''}</div>}</td>
                  <td>{c.owner || <span className="muted">No owner</span>}</td>
                  <td>{c.auto_check ? <span className="muted">Every visit</span> : <>{FREQUENCY[c.frequency]}<div className="muted small">{c.last_tested_on ? `Last ${day(c.last_tested_on)}` : 'Never tested'}</div></>}</td>
                  <td className="num">{c.auto_check ? <span className="muted">Automatic</span> : <>{c.evidence_current}{c.evidence_expired > 0 && <div className="muted small">{c.evidence_expired} out of date</div>}</>}</td>
                  <td className="num">{c.items.length}</td>
                  <td><Pill tone={CONTROL_STATE[c.state]?.tone || 'muted'}>{CONTROL_STATE[c.state]?.label || c.state}</Pill></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <Drawer open={!!open} title={open ? `C-${String(open.ref).padStart(2, '0')} ${open.title}` : ''} subtitle={open ? `${open.owner || 'No owner'} · ${open.auto_check ? 'Checked by Get-ly' : FREQUENCY[open.frequency]}` : ''} onClose={close} width={620}
        footer={open && canEdit ? <><button onClick={() => setEditing(open)}>Edit</button></> : undefined}>
        {open && <ControlDetail control={open} canEdit={canEdit} itemsById={itemsById} fwName={fwName} onChanged={reload} />}
      </Drawer>

      {editing && <ControlForm control={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); reload(); if (id) setOpenId(id); }} onDeleted={() => { setEditing(null); close(); reload(); }} />}
    </GovPage>
  );
}

function ControlDetail({ control, canEdit, itemsById, fwName, onChanged }: {
  control: Control; canEdit: boolean; itemsById: Map<string, any>; fwName: Map<string, string>; onChanged: () => void;
}) {
  const { data, error, reload } = useRpc<Detail>('control_detail', { p_control: control.id }, [control.id]);
  const [adding, setAdding] = useState(false);
  const [testing, setTesting] = useState(false);
  const { busy, run } = useSubmit();
  const refresh = () => { reload(); onChanged(); };

  const capture = () => run(async () => {
    try {
      await rpc('grc', 'add_evidence', { p_control: control.id, p_data: { kind: 'auto' } });
      toast.success('Check saved as evidence', { detail: 'A dated copy auditors can see.' });
      refresh();
    } catch (err: any) { toast.error('Couldn’t save it', { detail: err.message }); }
  });

  const removeEvidence = (id: string, title: string) => {
    if (!confirmDelete(title)) return;
    run(async () => {
      try { await rpc('grc', 'delete_record', { p_kind: 'evidence', p_id: id }); toast.success('Evidence removed'); refresh(); } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
    });
  };

  const addEvidence = async (p: EvidencePayload) => {
    await rpc('grc', 'add_evidence', { p_control: control.id, p_data: p });
    toast.success('Evidence added', { detail: p.review_by ? `Review by ${day(p.review_by)}` : 'Review date set from how often it is tested.' });
    setAdding(false);
    refresh();
  };

  const items = control.items.map((id) => itemsById.get(id)).filter(Boolean);
  const byFw = Array.from(new Set(items.map((i: any) => i.framework_id)));

  return (
    <div>
      <div className={g.section}>
        <div><Pill tone={CONTROL_STATE[control.state]?.tone || 'muted'}>{CONTROL_STATE[control.state]?.label}</Pill>
          {!control.auto_check && control.next_test_on && <span className="muted small"> · next test {dueText(control.next_test_on).toLowerCase()}</span>}</div>
        {control.description && <p className={g.text}>{control.description}</p>}
      </div>

      {control.auto && (
        <div className={g.section}>
          <h4>What Get-ly sees right now {canEdit && <button className="small" disabled={busy} onClick={capture}>Save as evidence</button>}</h4>
          <div className={g.auto}>
            <span><Pill tone={control.auto.pass ? 'good' : 'bad'}>{control.auto.pass ? 'Passing' : 'Failing'}</Pill> {control.auto.summary}</span>
            {Array.isArray(control.auto.detail?.people) && control.auto.detail.people.length > 0 && (
              <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                {control.auto.detail.people.map((p: any, i: number) => <li key={i}>{p.name}, {p.role}{p.two_step !== undefined ? (p.two_step ? ', two-step on' : ', two-step off') : ''}</li>)}
              </ul>
            )}
            {control.auto_check === 'segregation' || control.auto_check === 'period_lock' ? <Link className="small" href="/dashboard/accounting/controls">Change this in Accounting, Controls</Link> : null}
            {control.auto_check === 'two_step' || control.auto_check === 'user_roles' ? <Link className="small" href="/dashboard/team">Open Team and settings</Link> : null}
            {control.auto_check === 'policy_acks' ? <Link className="small" href="/dashboard/governance/policies">Open policies</Link> : null}
          </div>
        </div>
      )}

      <div className={g.section}>
        <h4>Covers {items.length} {items.length === 1 ? 'item' : 'items'}</h4>
        {items.length === 0 ? <span className="muted small">Not mapped to any framework yet.</span> : byFw.map((f: any) => (
          <div key={f}>
            <span className="muted small">{fwName.get(f)}</span>
            <div className={g.items}>{items.filter((i: any) => i.framework_id === f).map((i: any) => <span key={i.id} className={g.chipRef} title={i.title}>{i.ref} {i.title.length > 40 ? `${i.title.slice(0, 40)}…` : i.title}</span>)}</div>
          </div>
        ))}
      </div>

      <div className={g.section}>
        <h4>Evidence {canEdit && <button className="small primary" onClick={() => setAdding(true)}>Add evidence</button>}</h4>
        {error && <ErrorNotice message={error} />}
        {!data ? <span role="status" aria-label="Loading"><SkeletonText lines={2} /></span> : data.evidence.length === 0
          ? <span className="muted small">{control.auto_check ? 'Nothing saved yet. Save today’s check to keep a dated copy.' : 'No evidence yet. Upload a file, add a link, or write what you checked.'}</span>
          : (
            <ul className={g.list}>
              {data.evidence.map((e) => (
                <li key={e.id}>
                  <div className={g.grow}>
                    <strong>{e.title}</strong>
                    <span className="muted small">{e.kind === 'file' ? `File: ${e.file_name || 'removed from Documents'}` : e.kind === 'link' ? 'Link' : e.kind === 'auto' ? 'Automatic check' : 'Note'} · collected {day(e.collected_on)}{e.added_by ? ` by ${e.added_by}` : ''}</span>
                    {e.note && <span className="small">{e.note}</span>}
                    {e.kind === 'auto' && e.result?.summary && <span className="small">{e.result.summary}</span>}
                    <span className={g.actions}>
                      {e.file_path && <button className="link small always" onClick={() => openFile(e.file_path!, e.file_name || undefined).catch((err) => toast.error(err.message))}>Open file</button>}
                      {e.url && <a className="small" href={e.url} target="_blank" rel="noreferrer">Open link</a>}
                      {canEdit && <button className="link small" onClick={() => removeEvidence(e.id, e.title)}>Remove</button>}
                    </span>
                  </div>
                  {e.review_by && <Pill tone={e.expired ? 'bad' : 'good'}>{e.expired ? `Expired ${day(e.review_by)}` : `Until ${day(e.review_by)}`}</Pill>}
                </li>
              ))}
            </ul>
          )}
      </div>

      {!control.auto_check && (
        <div className={g.section}>
          <h4>Tests {canEdit && <button className="small" onClick={() => setTesting(true)}>Record a test</button>}</h4>
          {!data ? null : data.tests.length === 0 ? <span className="muted small">Never tested. Test it to show it works.</span> : (
            <ul className={g.list}>
              {data.tests.map((t) => (
                <li key={t.id}>
                  <div className={g.grow}><strong>{day(t.tested_on)}</strong><span className="small">{t.notes || 'No notes'}</span>{t.tested_by && <span className="muted small">By {t.tested_by}</span>}</div>
                  <Pill tone={t.result === 'pass' ? 'good' : 'bad'}>{t.result === 'pass' ? 'Passed' : 'Failed'}</Pill>
                </li>
              ))}
            </ul>
          )}
        </div>
      )}

      {data && data.findings.length > 0 && (
        <div className={g.section}>
          <h4>Open audit findings</h4>
          <ul className={g.list}>
            {data.findings.map((f) => (
              <li key={f.id}><Link href={`/dashboard/governance/audits?id=${f.audit_id}`}>{f.title}</Link><Pill tone={SEVERITY[f.severity].tone}>{SEVERITY[f.severity].label}</Pill></li>
            ))}
          </ul>
        </div>
      )}

      {adding && <EvidenceForm title={`Evidence for ${control.title}`} onClose={() => setAdding(false)} onSubmit={addEvidence} />}
      {testing && <TestForm control={control} onClose={() => setTesting(false)} onSaved={() => { setTesting(false); refresh(); }} />}
    </div>
  );
}

function TestForm({ control, onClose, onSaved }: { control: Control; onClose: () => void; onSaved: () => void }) {
  const [result, setResult] = useState('pass');
  const [on, setOn] = useState(todayIso());
  const [notes, setNotes] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'record_test', { p_control: control.id, p_data: { result, tested_on: on, notes } });
        if (result === 'pass') toast.success('Test recorded: passed'); else toast.info('Test recorded: failed', { detail: 'Consider raising an audit finding to track the fix.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Test ${control.title}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Result<select value={result} onChange={(e) => setResult(e.target.value)}><option value="pass">Passed</option><option value="fail">Failed</option></select></label>
          <label>Tested on<input type="date" max={todayIso()} value={on} onChange={(e) => setOn(e.target.value)} /></label>
        </div>
        <label>{result === 'pass' ? 'What you checked' : 'What went wrong'}<textarea maxLength={4000} value={notes} onChange={(e) => setNotes(e.target.value)} required={result === 'fail'} placeholder="e.g. sampled 5 of 23 bills, all approved by someone else" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save test</button></div>
      </form>
    </Modal>
  );
}

function ControlForm({ control, data, onClose, onSaved, onDeleted }: { control: Control | null; data: ComplianceData; onClose: () => void; onSaved: (id?: string) => void; onDeleted: () => void }) {
  const [form, setForm] = useState({
    title: control?.title || '', description: control?.description || '', owner_id: control?.owner_id || data.people.find((p) => p.is_me)?.id || '',
    frequency: control?.frequency || 'quarterly', status: control?.status || 'active'
  });
  const [items, setItems] = useState<string[]>(control?.items || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const toggle = (id: string) => setItems((now) => (now.includes(id) ? now.filter((x) => x !== id) : [...now, id]));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_control', { p_id: control?.id || null, p_data: { ...form, items } });
        toast.success(control ? 'Control saved' : 'Control added', { detail: control ? undefined : 'Add evidence next to show it works.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!control || !confirmDelete(`${control.title}, its evidence and tests`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_record', { p_kind: 'control', p_id: control.id }); toast.success('Control deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={control ? 'Edit control' : 'New control'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Name<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="e.g. Quarterly access review" disabled={!!control?.auto_check} /></label>
        <label>What happens, and who does it<textarea maxLength={4000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
        <div className="form-grid">
          <PersonSelect people={data.people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          {!control?.auto_check && (
            <label>Tested
              <select value={form.frequency} onChange={(e) => set('frequency', e.target.value)}>
                {Object.entries(FREQUENCY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
          )}
          {control && <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="active">Active</option><option value="retired">Retired</option></select></label>}
        </div>
        {data.frameworks.length > 0 && (
          <div>
            <span className="small">Framework items it covers ({items.length})</span>
            <div className={g.checks}>
              {data.frameworks.map((f) => (
                <div key={f.id}>
                  <div className={g.group}>{f.name}</div>
                  {data.items.filter((i) => i.framework_id === f.id && i.applicable).map((i) => (
                    <label key={i.id}><input type="checkbox" checked={items.includes(i.id)} onChange={() => toggle(i.id)} /> <span><strong>{i.ref}</strong> {i.title}</span></label>
                  ))}
                </div>
              ))}
            </div>
          </div>
        )}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {control && !control.auto_check && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
