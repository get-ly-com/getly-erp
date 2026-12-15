import { type FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/accounting.module.css';

// Quality checks on incoming or finished batches: what to measure, how many units to check per
// batch size, the accept or reject decision, and a process stability chart per measurement.
const BASE = '/api/accounting/quality-inspection';

type Characteristic = { id: string; name: string; lsl: number | null; usl: number | null };
type Band = { lotMin: number; lotMax: number; sampleSize: number; acceptNumber: number };
type Plan = { id: string; name: string; characteristics: Characteristic[]; sampling: Band[] };
type Inspection = { id: string; plan_id: string; lot_ref: string | null; lot_size: number; sample_size: number; accept_number: number; defect_count: number; decision: string; inspected_at: string };
type Spc = { characteristic: Characteristic; points: { seq: number; value: number }[]; mean: number; ucl: number; lcl: number; flagged: number[]; count: number };

const blankChar = () => ({ name: '', lsl: '', usl: '' });
const blankBand = () => ({ lotMin: '1', lotMax: '500', sampleSize: '20', acceptNumber: '0' });

export default function QualityInspection() {
  return <AppShell><QualityApp /></AppShell>;
}

function QualityApp() {
  const [plans, setPlans] = useState<Plan[]>([]);
  const [inspections, setInspections] = useState<Inspection[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState('');
  const [showPlan, setShowPlan] = useState(false);
  const [planName, setPlanName] = useState('');
  const [chars, setChars] = useState([blankChar()]);
  const [bands, setBands] = useState([blankBand()]);
  const [inspectPlan, setInspectPlan] = useState<Plan | null>(null);
  const [chartChar, setChartChar] = useState<Characteristic | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [p, i] = await Promise.all([api.get(`${BASE}/plans`), api.get(`${BASE}/inspections`)]);
      setPlans(p);
      setInspections(i);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoaded(true);
    }
  };

  useEffect(() => { load(); }, []);

  const savePlan = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await api.post(`${BASE}/plans`, { name: planName, characteristics: chars, sampling: bands });
        setPlanName(''); setChars([blankChar()]); setBands([blankBand()]); setShowPlan(false);
        await load();
        toast.success('Check plan saved', { detail: planName });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const planName_ = (id: string) => plans.find((p) => p.id === id)?.name || '—';

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Quality checks" line="Decide what to measure on each batch, check a few units, and see straight away whether to accept or reject it.">
        <button className="primary" onClick={() => setShowPlan((v) => !v)}>{showPlan ? 'Close' : 'New check plan'}</button>
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {showPlan && (
        <form className="card" onSubmit={savePlan}>
          <h2>New check plan</h2>
          <div className="report-filters"><label>Plan name<input required value={planName} placeholder="Bottle caps" onChange={(e) => setPlanName(e.target.value)} /></label></div>
          <h3>What to measure</h3>
          <p className="muted">Give each measurement a lowest and/or highest acceptable value. A unit outside either is faulty.</p>
          {chars.map((c, i) => (
            <div className="report-filters" key={i}>
              <label>Measurement<input required value={c.name} placeholder="Width (mm)" onChange={(e) => setChars(chars.map((x, j) => j === i ? { ...x, name: e.target.value } : x))} /></label>
              <label>Lowest OK<input type="number" step="any" value={c.lsl} onChange={(e) => setChars(chars.map((x, j) => j === i ? { ...x, lsl: e.target.value } : x))} /></label>
              <label>Highest OK<input type="number" step="any" value={c.usl} onChange={(e) => setChars(chars.map((x, j) => j === i ? { ...x, usl: e.target.value } : x))} /></label>
              {chars.length > 1 && <button type="button" className="link" onClick={() => setChars(chars.filter((_, j) => j !== i))}>Remove</button>}
            </div>
          ))}
          <button type="button" className="link" onClick={() => setChars([...chars, blankChar()])}>Add measurement</button>
          <h3>How many to check</h3>
          <p className="muted">For each batch size, how many units to check and how many faulty units you will still accept.</p>
          {bands.map((b, i) => (
            <div className="report-filters" key={i}>
              {(['lotMin', 'lotMax', 'sampleSize', 'acceptNumber'] as const).map((f) => (
                <label key={f}>{{ lotMin: 'Batch from', lotMax: 'Batch to', sampleSize: 'Units to check', acceptNumber: 'Faults allowed' }[f]}
                  <input type="number" min="0" step="1" required value={b[f]} onChange={(e) => setBands(bands.map((x, j) => j === i ? { ...x, [f]: e.target.value } : x))} /></label>
              ))}
              {bands.length > 1 && <button type="button" className="link" onClick={() => setBands(bands.filter((_, j) => j !== i))}>Remove</button>}
            </div>
          ))}
          <button type="button" className="link" onClick={() => setBands([...bands, blankBand()])}>Add batch size</button>
          <div className="form-actions"><button className="primary" disabled={busy}>Save plan</button></div>
        </form>
      )}

      {!loaded ? <SkeletonTable rows={4} columns={4} /> : plans.length === 0 ? (
        <EmptyState icon="clipboard" title="No check plans yet" line="Set up what you measure and how many units to check per batch." action={{ label: 'New check plan', onClick: () => setShowPlan(true) }} />
      ) : (
        <div className="card table-wrap">
          <h2>Check plans</h2>
          <table className={k.collapse}>
            <thead><tr><th>Plan</th><th>Measurements</th><th className={k.lo}>Batch sizes</th><th /></tr></thead>
            <tbody>
              {plans.map((p) => (
                <tr key={p.id}>
                  <td>{p.name}</td>
                  <td className="wrap">{p.characteristics.map((c) => (
                    <button key={c.id} className="link" title="Show process stability chart" onClick={() => setChartChar(c)} style={{ marginRight: 8 }}>{c.name}</button>))}</td>
                  <td className={`wrap ${k.lo}`}>{p.sampling.map((b) => `${b.lotMin}–${b.lotMax}: check ${b.sampleSize}, allow ${b.acceptNumber}`).join('; ')}</td>
                  <td><button onClick={() => setInspectPlan(p)}>Check a batch</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {inspectPlan && <InspectForm key={inspectPlan.id} plan={inspectPlan} onDone={() => { setInspectPlan(null); load(); }} onClose={() => setInspectPlan(null)} />}
      {chartChar && <StabilityChart key={chartChar.id} characteristic={chartChar} onClose={() => setChartChar(null)} />}

      {loaded && plans.length > 0 && (
        <div className="card table-wrap">
          <h2>Batches checked</h2>
          {inspections.length === 0 ? <EmptyState compact icon="clock" title="No batches checked yet" line="Use “Check a batch” on a plan." /> : (
            <table className={k.collapse}>
              <thead><tr><th>Batch</th><th className={k.lo}>Plan</th><th>Size</th><th>Faulty</th><th>Decision</th><th className={k.lo}>When</th></tr></thead>
              <tbody>
                {inspections.map((i) => (
                  <tr key={i.id}>
                    <td>{i.lot_ref || '—'}</td><td className={k.lo}>{planName_(i.plan_id)}</td><td>{i.lot_size}</td>
                    <td>{i.defect_count} of {i.sample_size} (allowed {i.accept_number})</td>
                    <td><strong>{i.decision === 'accept' ? 'Accepted' : 'Rejected'}</strong></td>
                    <td className={k.lo}>{new Date(i.inspected_at).toLocaleString()}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}
    </div>
  );
}

function InspectForm({ plan, onDone, onClose }: { plan: Plan; onDone: () => void; onClose: () => void }) {
  const [lotRef, setLotRef] = useState('');
  const [lotSize, setLotSize] = useState(String(plan.sampling[0]?.lotMin || 1));
  const [values, setValues] = useState<Record<number, Record<string, string>>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const band = plan.sampling.find((b) => Number(lotSize) >= b.lotMin && Number(lotSize) <= b.lotMax);
  const units = Array.from({ length: band?.sampleSize || 0 }, (_, i) => i + 1);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const samples = units.map((u) => ({ unit_no: u, measurements: Object.fromEntries(plan.characteristics.map((c) => [c.id, Number(values[u]?.[c.id])])) }));
        const out = await api.post(`${BASE}/plans/${plan.id}/inspections`, { lot_ref: lotRef, lot_size: Number(lotSize), samples });
        const detail = `${out.defectCount} faulty of ${out.sampleSize} checked (allowed ${out.acceptNumber}).`;
        if (out.decision === 'accept') toast.success('Batch accepted', { detail }); else toast.error('Batch rejected', { detail });
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={submit}>
      <h2>Check a batch · {plan.name}</h2>
      {error && <ErrorNotice message={error} />}
      <div className="report-filters">
        <label>Batch reference<input value={lotRef} placeholder="Delivery 2291" onChange={(e) => setLotRef(e.target.value)} /></label>
        <label>Units in batch<input type="number" min="1" step="1" required value={lotSize} onChange={(e) => setLotSize(e.target.value)} /></label>
      </div>
      {!band ? <p className="muted">No batch size in this plan covers {lotSize || 'that'} units.</p> : (
        <>
          <p className="muted">Measure {band.sampleSize} units. Up to {band.acceptNumber} faulty and the batch is accepted.</p>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Unit</th>{plan.characteristics.map((c) => <th key={c.id}>{c.name}</th>)}</tr></thead>
              <tbody>
                {units.map((u) => (
                  <tr key={u}><td>{u}</td>
                    {plan.characteristics.map((c) => (
                      <td key={c.id}><input type="number" step="any" required aria-label={`Unit ${u} ${c.name}`} value={values[u]?.[c.id] ?? ''}
                        onChange={(e) => setValues({ ...values, [u]: { ...values[u], [c.id]: e.target.value } })} /></td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
      <div className="form-actions"><button className="primary" disabled={busy || !band}>Decide</button><button type="button" onClick={onClose}>Cancel</button></div>
    </form>
  );
}

function StabilityChart({ characteristic, onClose }: { characteristic: Characteristic; onClose: () => void }) {
  const [data, setData] = useState<Spc | null>(null);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      setData(await api.get(`${BASE}/spc/${characteristic.id}`));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  return (
    <div className="card" aria-live="polite">
      <h2>Process stability chart · {characteristic.name}</h2>
      <p className="muted">Each dot is one measurement. The dashed lines show the normal range for your process; dots outside it, or long runs on one side of the average, are marked in red and worth a look.</p>
      {error ? <ErrorNotice message={/at least 2/.test(error) ? 'Not enough measurements yet. Check at least two units first.' : error} onRetry={load} />
        : !data ? <Skeleton width="100%" height={220} /> : <SpcSvg data={data} />}
      <div className="form-actions"><button onClick={onClose}>Close chart</button></div>
    </div>
  );
}

function SpcSvg({ data }: { data: Spc }) {
  const W = 640; const H = 220; const P = 36;
  const values = data.points.map((p) => p.value);
  const lo = Math.min(data.lcl, ...values); const hi = Math.max(data.ucl, ...values);
  const span = hi - lo || 1;
  const x = (i: number) => P + (values.length <= 1 ? 0 : (i * (W - 2 * P)) / (values.length - 1));
  const y = (v: number) => H - P - ((v - lo) / span) * (H - 2 * P);
  const flagged = new Set(data.flagged);
  const line = (v: number, label: string, dash?: string) => (
    <g>
      <line x1={P} x2={W - P} y1={y(v)} y2={y(v)} stroke="var(--muted, #888)" strokeDasharray={dash} />
      <text x={W - P + 4} y={y(v) + 4} fontSize="10" fill="currentColor">{label}</text>
    </g>
  );
  return (
    <svg viewBox={`0 0 ${W + 40} ${H}`} width="100%" role="img" aria-label={`Average ${data.mean.toFixed(3)}, normal range ${data.lcl.toFixed(3)} to ${data.ucl.toFixed(3)}, ${data.flagged.length} points flagged`}>
      {line(data.ucl, `High ${data.ucl.toFixed(2)}`, '4 4')}
      {line(data.mean, `Avg ${data.mean.toFixed(2)}`)}
      {line(data.lcl, `Low ${data.lcl.toFixed(2)}`, '4 4')}
      <polyline fill="none" stroke="var(--accent, #2563eb)" strokeWidth="1.5" points={values.map((v, i) => `${x(i)},${y(v)}`).join(' ')} />
      {values.map((v, i) => (
        <circle key={i} cx={x(i)} cy={y(v)} r={flagged.has(i) ? 4 : 2.5} fill={flagged.has(i) ? 'var(--bad, #dc2626)' : 'var(--accent, #2563eb)'}>
          <title>{`#${i + 1}: ${v}`}</title>
        </circle>
      ))}
    </svg>
  );
}
