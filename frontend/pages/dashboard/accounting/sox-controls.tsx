import { type FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/accounting.module.css';

// Control checks: the key checks a business runs on its money processes (for example
// "a second person approves every payment"), the evidence collected for each, and test results.
const BASE = '/api/accounting/sox-controls';

const FREQUENCIES: [string, string][] = [
  ['daily', 'Every day'], ['weekly', 'Every week'], ['monthly', 'Every month'],
  ['quarterly', 'Every quarter'], ['annually', 'Every year'], ['per_event', 'Each time it happens']
];
const FREQ_LABEL = Object.fromEntries(FREQUENCIES);
const TYPE_LABEL: Record<string, string> = { preventive: 'Stops problems', detective: 'Catches problems' };

type Control = {
  id: string; code: string; name: string; process: string | null; objective: string | null;
  control_type: string; frequency: string; owner_role: string | null; owner_name: string | null;
  evidence_requirement: string | null; requires_approval: boolean;
};
type Sample = { id: string; sample_ref: string; evidence_ref: string | null; evidence_date: string | null; preparer: string | null; approver: string | null };
type Run = { id: string; period_start: string; period_end: string; result: string; sample_size: number; exception_count: number; tested_at: string; exceptions: { sampleId: string; reasons: { message: string }[] }[] };

const EMPTY_CONTROL = { code: '', name: '', process: '', objective: '', control_type: 'detective', frequency: 'monthly', owner_role: '', owner_name: '', evidence_requirement: '', requires_approval: true };
const EMPTY_SAMPLE = { sample_id: '', evidence_ref: '', evidence_date: today(), preparer: '', approver: '' };

export default function SoxControls() {
  return <AppShell><SoxControlsApp /></AppShell>;
}

function SoxControlsApp() {
  const [controls, setControls] = useState<Control[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState('');
  const [showForm, setShowForm] = useState(false);
  const [form, setForm] = useState(EMPTY_CONTROL);
  const [openId, setOpenId] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setControls(await api.get(BASE));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoaded(true);
    }
  };

  useEffect(() => { load(); }, []);

  const set = (field: string, value: unknown) => setForm((prev) => ({ ...prev, [field]: value }));

  const addLibrary = () => run(async () => {
    try {
      const out = await api.post(`${BASE}/library`, {});
      await load();
      toast.success('Standard checks added', { detail: `${out.added} new ${out.added === 1 ? 'check' : 'checks'}. Ones you already had were left alone.` });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await api.post(BASE, form);
        setForm(EMPTY_CONTROL);
        setShowForm(false);
        await load();
        toast.success('Check added', { detail: form.name });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Control checks" line="The key checks on your money processes, the proof you keep for each, and whether they passed when tested.">
        <button disabled={busy} onClick={addLibrary}>Add standard checks</button>
        <button className="primary" onClick={() => setShowForm((v) => !v)}>{showForm ? 'Close' : 'New check'}</button>
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {showForm && (
        <form className="card" onSubmit={save}>
          <h2>New check</h2>
          <div className="report-filters">
            <label>Code<input required value={form.code} placeholder="e.g. AP-01" onChange={(e) => set('code', e.target.value)} /></label>
            <label>Name<input required value={form.name} placeholder="Second person approves payments" onChange={(e) => set('name', e.target.value)} /></label>
            <label>Process<input value={form.process} placeholder="Payments" onChange={(e) => set('process', e.target.value)} /></label>
            <label>How often<select value={form.frequency} onChange={(e) => set('frequency', e.target.value)}>
              {FREQUENCIES.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
            <label>Kind<select value={form.control_type} onChange={(e) => set('control_type', e.target.value)}>
              <option value="preventive">Stops problems before they happen</option>
              <option value="detective">Catches problems after they happen</option></select></label>
            <label>Owner role<input value={form.owner_role} placeholder="Finance manager" onChange={(e) => set('owner_role', e.target.value)} /></label>
            <label>Owner name<input value={form.owner_name} onChange={(e) => set('owner_name', e.target.value)} /></label>
            <label>What it protects<input value={form.objective} onChange={(e) => set('objective', e.target.value)} /></label>
            <label>Proof needed<input value={form.evidence_requirement} placeholder="Signed approval on the payment run" onChange={(e) => set('evidence_requirement', e.target.value)} /></label>
            <label className="check"><input type="checkbox" checked={form.requires_approval} onChange={(e) => set('requires_approval', e.target.checked)} /> Needs a second person to sign off</label>
          </div>
          <div className="form-actions"><button className="primary" disabled={busy}>Save check</button></div>
        </form>
      )}

      {!loaded ? <SkeletonTable rows={5} columns={5} /> : controls.length === 0 ? (
        <EmptyState icon="shield" title="No control checks yet" line="Start with the standard set, then adjust them to how your team works."
          action={{ label: 'Add standard checks', onClick: addLibrary }} secondary={{ label: 'Write your own', onClick: () => setShowForm(true) }} />
      ) : (
        <div className="card table-wrap">
          <table className={k.collapse}>
            <thead><tr><th>Code</th><th>Check</th><th className={k.lo}>Area</th><th>How often</th><th className={k.lo}>Kind</th><th /></tr></thead>
            <tbody>
              {controls.map((c) => (
                <tr key={c.id}>
                  <td>{c.code}</td>
                  <td className="wrap">{c.name}{c.owner_role && <div className="muted">{c.owner_role}{c.owner_name ? ` · ${c.owner_name}` : ''}</div>}</td>
                  <td className={k.lo}>{c.process || '—'}</td>
                  <td>{FREQ_LABEL[c.frequency] || c.frequency}</td>
                  <td className={k.lo}>{TYPE_LABEL[c.control_type] || c.control_type}</td>
                  <td><button className="link" onClick={() => setOpenId(openId === c.id ? null : c.id)}>{openId === c.id ? 'Hide' : 'Proof and tests'}</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {openId && <ControlDetail key={openId} control={controls.find((c) => c.id === openId)!} />}
    </div>
  );
}

function ControlDetail({ control }: { control: Control }) {
  const [samples, setSamples] = useState<Sample[]>([]);
  const [runs, setRuns] = useState<Run[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState('');
  const [sample, setSample] = useState(EMPTY_SAMPLE);
  const [period, setPeriod] = useState({ period_start: `${today().slice(0, 4)}-01-01`, period_end: today() });
  const { busy, run } = useSubmit();
  const url = `${BASE}/${control.id}`;

  const load = async () => {
    try {
      const [s, r] = await Promise.all([api.get(`${url}/samples`), api.get(`${url}/runs`)]);
      setSamples(s);
      setRuns(r);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoaded(true);
    }
  };

  useEffect(() => { load(); }, []);

  const addSample = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await api.post(`${url}/samples`, sample);
        setSample(EMPTY_SAMPLE);
        await load();
        toast.success('Proof added', { detail: sample.sample_id });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const test = () => run(async () => {
    try {
      const out = await api.post(`${url}/test`, period);
      await load();
      if (out.result === 'pass') toast.success('Check passed', { detail: `${out.sampleSize} items looked at, no problems found.` });
      else toast.error('Check failed', { detail: `${out.exceptionCount} of ${out.sampleSize} items had a problem.` });
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <div className="card" aria-live="polite">
      <h2>{control.code} · {control.name}</h2>
      {control.evidence_requirement && <p className="muted">Proof needed: {control.evidence_requirement}</p>}
      {error && <ErrorNotice message={error} onRetry={load} />}

      <h3>Proof collected</h3>
      <p className="muted">Each item is one time the check was done: what was checked, who prepared it and who signed it off. The same person cannot do both.</p>
      <form onSubmit={addSample} className="report-filters">
        <label>Item reference<input required value={sample.sample_id} placeholder="Payment run 14" onChange={(e) => setSample({ ...sample, sample_id: e.target.value })} /></label>
        <label>Where the proof is<input value={sample.evidence_ref} placeholder="File or link" onChange={(e) => setSample({ ...sample, evidence_ref: e.target.value })} /></label>
        <label>Date<input type="date" value={sample.evidence_date} onChange={(e) => setSample({ ...sample, evidence_date: e.target.value })} /></label>
        <label>Prepared by<input value={sample.preparer} onChange={(e) => setSample({ ...sample, preparer: e.target.value })} /></label>
        <label>Signed off by<input value={sample.approver} onChange={(e) => setSample({ ...sample, approver: e.target.value })} /></label>
        <div className="form-actions"><button disabled={busy}>Add proof</button></div>
      </form>

      {!loaded ? <SkeletonTable rows={3} columns={4} /> : samples.length === 0 ? (
        <EmptyState compact icon="clipboard" title="No proof yet" line="Add the times this check was done, then test it." />
      ) : (
        <table className={k.collapse}>
          <thead><tr><th>Item</th><th>Date</th><th>Prepared by</th><th>Signed off by</th><th className={k.lo}>Proof</th></tr></thead>
          <tbody>
            {samples.map((s) => (
              <tr key={s.id}>
                <td>{s.sample_ref}</td><td>{s.evidence_date ? formatDate(s.evidence_date) : '—'}</td>
                <td>{s.preparer || '—'}</td><td>{s.approver || '—'}</td><td className={`wrap ${k.lo}`}>{s.evidence_ref || '—'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}

      <h3>Test this check</h3>
      <div className="report-filters">
        <label>From<input type="date" value={period.period_start} onChange={(e) => setPeriod({ ...period, period_start: e.target.value })} /></label>
        <label>To<input type="date" value={period.period_end} onChange={(e) => setPeriod({ ...period, period_end: e.target.value })} /></label>
        <div className="form-actions"><button className="primary" disabled={busy} onClick={test}>Run test</button></div>
      </div>

      {loaded && (runs.length === 0 ? (
        <EmptyState compact icon="clock" title="Not tested yet" line="Pick a period and run a test to see if the check held up." />
      ) : (
        <table className={k.collapse}>
          <thead><tr><th>Period</th><th>Result</th><th>Items</th><th>Problems</th><th className={k.lo}>Tested</th></tr></thead>
          <tbody>
            {runs.map((r) => (
              <tr key={r.id}>
                <td>{formatDate(r.period_start)} – {formatDate(r.period_end)}</td>
                <td>{r.result === 'pass' ? 'Passed' : 'Failed'}</td>
                <td>{r.sample_size}</td>
                <td className="wrap">{r.exception_count === 0 ? 'None' : (r.exceptions || []).map((x) => `${x.sampleId}: ${x.reasons.map((y) => y.message).join(', ')}`).join('; ')}</td>
                <td className={k.lo}>{new Date(r.tested_at).toLocaleString()}</td>
              </tr>
            ))}
          </tbody>
        </table>
      ))}
    </div>
  );
}
