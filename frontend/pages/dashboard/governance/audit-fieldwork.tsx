import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Card, GovPage, Loading, Meter, Pill, Stat, confirmDelete, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Audit fieldwork (migration 8361): the test steps for one audit, how many items to test (by a plain sampling rule), what failed.

export default function AuditFieldwork() {
  return <AppShell><FieldworkApp /></AppShell>;
}

type Step = {
  id: string; area: string; step: string; method: string; population: number | null; risk: 'low' | 'normal' | 'high';
  rule_sample: number | null; sample: number | null; sample_override: number | null; tested: number; exceptions: number;
  not_applicable: boolean; result: string; note: string; tested_on: string | null;
};
type Fieldwork = { can_edit: boolean; totals: { steps: number; done: number; passed: number; exceptions: number; items_tested: number; items_failed: number }; steps: Step[] };
type Audits = { audits: { id: string; title: string; status: string }[] };

const TITLE = 'Audit fieldwork';
const LINE = 'The checklist for one audit: what to check, how many items to test, and what was found.';
const METHOD: Record<string, string> = { inspect: 'Look at records', observe: 'Watch it done', ask: 'Ask staff', recalculate: 'Redo the sums', confirm: 'Confirm with outsiders' };
const RESULT: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  not_started: { label: 'Not started', tone: 'muted' }, in_progress: { label: 'Testing', tone: 'info' }, passed: { label: 'Passed', tone: 'good' },
  exceptions: { label: 'Failures found', tone: 'bad' }, not_applicable: { label: 'Does not apply', tone: 'muted' }
};
const STARTERS: Record<string, string> = { purchasing: 'Buying and paying suppliers', sales: 'Selling and getting paid', payroll: 'Payroll', cash: 'Cash and bank', stock: 'Stock', access: 'System access' };

function FieldworkApp() {
  const router = useRouter();
  const audit = typeof router.query.audit === 'string' ? router.query.audit : '';
  const audits = useRpc<Audits>('audits');
  if (!audit) {
    if (!audits.data) return <Loading title={TITLE} line={LINE} error={audits.error} onRetry={audits.reload} />;
    return (
      <GovPage title={TITLE} line={LINE}>
        {audits.data.audits.length === 0
          ? <EmptyState title="No audits yet" line="Create an audit first, then build its checklist here." action={<Link className="button primary" href="/dashboard/governance/audits">Go to audits</Link>} />
          : <Card title="Pick an audit"><ul>{audits.data.audits.map((a) => (
              <li key={a.id}><Link href={`/dashboard/governance/audit-fieldwork?audit=${a.id}`}>{a.title}</Link></li>))}</ul></Card>}
      </GovPage>
    );
  }
  return <Checklist audit={audit} title={audits.data?.audits.find((a) => a.id === audit)?.title || 'Audit'} />;
}

function Checklist({ audit, title }: { audit: string; title: string }) {
  const { data, error, reload } = useRpc<Fieldwork>('am_fieldwork', { p_audit: audit }, [audit]);
  const [editing, setEditing] = useState<Step | 'new' | null>(null);
  const [starter, setStarter] = useState('purchasing');
  const { busy, run } = useSubmit();
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const t = data.totals;
  const pct = t.steps ? (100 * t.done) / t.steps : 0;

  const addStarter = () => run(async () => {
    try {
      const n = await rpc<number>('grc', 'am_fieldwork_starter', { p_audit: audit, p_area: starter });
      toast.success(n ? `Added ${n} steps` : 'Those steps are already on the list');
      await reload();
    } catch (err: any) { toast.error('Could not add the steps', { detail: err.message }); }
  });
  const remove = async (s: Step) => {
    if (!(await confirmDelete('this step'))) return;
    try { await rpc('grc', 'am_step_delete', { p_id: s.id }); toast.success('Step removed'); await reload(); }
    catch (err: any) { toast.error('Could not remove it', { detail: err.message }); }
  };

  return (
    <GovPage title={`${TITLE}: ${title}`} line={LINE} actions={<>
      <Link className="button ghost" href={`/dashboard/governance/audit-report?audit=${audit}`}>Report</Link>
      {data.can_edit && <button className="primary" onClick={() => setEditing('new')}>Add a step</button>}
    </>}>
      <div className="stats">
        <Stat label="Steps finished" value={`${t.done} of ${t.steps}`} note={<Meter pct={pct} label="Steps finished" />} />
        <Stat label="Passed" value={t.passed} tone="good" />
        <Stat label="Failures found" value={t.exceptions} tone={t.exceptions ? 'bad' : 'good'} note={`${t.items_failed} of ${t.items_tested} items tested failed`} />
      </div>
      {data.can_edit && (
        <section className="card row" style={{ gap: 12, flexWrap: 'wrap' }}>
          <span>Add the usual steps for</span>
          <select value={starter} onChange={(e) => setStarter(e.target.value)}>{Object.entries(STARTERS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>
          <button type="button" disabled={busy} onClick={addStarter}>{busy ? 'Adding…' : 'Add steps'}</button>
        </section>
      )}
      {data.steps.length === 0 ? (
        <EmptyState title="No steps yet" line="Add the usual steps for an area above, or write your own." />
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th>Area</th><th>Step</th><th>How</th><th>Sample</th><th>Tested</th><th>Result</th><th /></tr></thead>
          <tbody>{data.steps.map((s) => (
            <tr key={s.id}>
              <td>{s.area || <span className="muted">General</span>}</td>
              <td>{s.step}{s.note && <div className="muted small">{s.note}</div>}</td>
              <td>{METHOD[s.method]}{s.risk === 'high' && <div><Pill tone="warn">High risk</Pill></div>}</td>
              <td>{s.sample ?? <span className="muted">Set how often it runs</span>}{s.sample_override != null && <div className="muted small">Rule says {s.rule_sample ?? '-'}</div>}</td>
              <td>{s.tested}{s.exceptions > 0 && <span className="muted small"> ({s.exceptions} failed)</span>}</td>
              <td><Pill tone={RESULT[s.result].tone}>{RESULT[s.result].label}</Pill></td>
              <td className="row" style={{ gap: 6 }}>
                {data.can_edit && <button type="button" className="ghost small" onClick={() => setEditing(s)}>Record</button>}
                {data.can_edit && <button type="button" className="ghost small" onClick={() => remove(s)}>Remove</button>}
              </td>
            </tr>))}</tbody>
        </table></div>
      )}
      {editing && <StepForm audit={audit} step={editing === 'new' ? null : editing} onClose={() => setEditing(null)} onSaved={async () => { setEditing(null); await reload(); }} />}
    </GovPage>
  );
}

const ruleSample = (pop: number | null, risk: string) => {
  if (pop == null) return null;
  if (pop <= 1) return pop;
  const pick = (l: number, n: number, h: number) => (risk === 'low' ? l : risk === 'high' ? h : n);
  const size = pop <= 4 ? 2 : pop <= 12 ? pick(2, 3, 5) : pop <= 52 ? pick(5, 10, 15) : pop <= 365 ? pick(20, 30, 40) : pick(25, 40, 60);
  return Math.min(pop, size);
};

function StepForm({ audit, step, onClose, onSaved }: { audit: string; step: Step | null; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [f, setF] = useState({
    area: step?.area || '', step: step?.step || '', method: step?.method || 'inspect', population: step?.population != null ? String(step.population) : '',
    risk: step?.risk || 'normal', override: step?.sample_override != null ? String(step.sample_override) : '',
    tested: step?.tested ?? 0, exceptions: step?.exceptions ?? 0, na: step?.not_applicable || false, note: step?.note || ''
  });
  const set = (patch: Partial<typeof f>) => setF((old) => ({ ...old, ...patch }));
  const suggested = ruleSample(f.population === '' ? null : Number(f.population), f.risk);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (f.exceptions > f.tested) { toast.error('Failed items cannot be more than items tested'); return; }
    run(async () => {
      try {
        await rpc('grc', 'am_step_save', {
          p_id: step?.id || null, p_audit: audit, p_area: f.area, p_step: f.step, p_method: f.method,
          p_population: f.population === '' ? null : Number(f.population), p_risk: f.risk,
          p_sample_override: f.override === '' ? null : Number(f.override), p_tested: f.tested, p_exceptions: f.exceptions,
          p_not_applicable: f.na, p_note: f.note
        });
        toast.success('Saved');
        onSaved();
      } catch (err: any) { toast.error('Could not save it', { detail: err.message }); }
    });
  };

  return (
    <Modal title={step ? 'Record this step' : 'Add a step'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>Area<input value={f.area} onChange={(e) => set({ area: e.target.value })} placeholder="e.g. Payroll" /></label>
        <label>What to check<textarea required rows={2} maxLength={500} value={f.step} onChange={(e) => set({ step: e.target.value })} /></label>
        <div className="row" style={{ gap: 12 }}>
          <label>How<select value={f.method} onChange={(e) => set({ method: e.target.value })}>{Object.entries(METHOD).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Risk<select value={f.risk} onChange={(e) => set({ risk: e.target.value as Step['risk'] })}>
            <option value="low">Low</option><option value="normal">Normal</option><option value="high">High</option></select></label>
        </div>
        <div className="row" style={{ gap: 12 }}>
          <label>Times it happened in the period<input type="number" min={0} value={f.population} onChange={(e) => set({ population: e.target.value })} placeholder="e.g. 12 for monthly" /></label>
          <label>Items to test<input type="number" min={0} value={f.override} onChange={(e) => set({ override: e.target.value })} placeholder={suggested != null ? `Rule says ${suggested}` : 'Set how often first'} /></label>
        </div>
        <p className="muted small">Sampling rule: monthly 2-5, weekly 5-15, daily 20-40, more often 25-60, by risk. Never more than the total.</p>
        <div className="row" style={{ gap: 12 }}>
          <label>Items tested<input type="number" min={0} value={f.tested} onChange={(e) => set({ tested: Math.max(0, Number(e.target.value) || 0) })} /></label>
          <label>Items that failed<input type="number" min={0} value={f.exceptions} onChange={(e) => set({ exceptions: Math.max(0, Number(e.target.value) || 0) })} /></label>
        </div>
        <label className="row" style={{ gap: 8 }}><input type="checkbox" checked={f.na} onChange={(e) => set({ na: e.target.checked })} />This step does not apply here</label>
        <label>What you saw<textarea rows={3} value={f.note} onChange={(e) => set({ note: e.target.value })} /></label>
        <div className="row" style={{ gap: 8 }}>
          <button className="primary" type="submit" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
