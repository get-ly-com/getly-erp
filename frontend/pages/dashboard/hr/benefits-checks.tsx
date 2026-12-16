import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Benefits checks for HR: cost ahead (8114), family member proof (8115) and good-practice compliance (8116).
export default function BenefitsChecks() {
  return <AppShell><BenefitsChecksApp /></AppShell>;
}

type View = 'cost' | 'family' | 'rules';

function BenefitsChecksApp() {
  const [view, setView] = useState<View>('cost');
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Benefits checks</h1>
          <p className="muted">What benefits will cost, whether covered family members are verified, and a checklist of good practice.</p>
        </div>
      </div>
      <Segmented<View> label="Show" value={view} onChange={setView}
        options={[{ value: 'cost', label: 'Cost ahead' }, { value: 'family', label: 'Family members' }, { value: 'rules', label: 'Compliance checklist' }]} />
      {view === 'cost' && <CostView />}
      {view === 'family' && <FamilyView />}
      {view === 'rules' && <RulesView />}
    </div>
  );
}

type Projection = { currency: string; months: number; rise_pct: number; staff_monthly: number; company_monthly: number;
  period_total: number; period_company: number; why: string;
  plans: { plan: string; kind: string | null; people: number; pending: number; staff_monthly: number; company_monthly: number; total_monthly: number }[];
  series: { month: string; staff: number; company: number; total: number; renewal: boolean }[] };

function CostView() {
  const [months, setMonths] = useState('12');
  const [rise, setRise] = useState('8');
  const [pending, setPending] = useState(false);
  const [data, setData] = useState<Projection | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try {
      setData(await rpc<Projection>('comp', 'bn8114_projection', { p_months: Number(months) || 12, p_rise_pct: Number(rise) || 0, p_include_pending: pending }));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [months, rise, pending]);
  useEffect(() => { load(); }, [load]);
  const cur = data?.currency;
  return (
    <div className="stack">
      <form className="card form-grid" onSubmit={(e: FormEvent) => { e.preventDefault(); load(); }}>
        <label>Months ahead<input type="number" min={1} max={36} value={months} onChange={(e) => setMonths(e.target.value)} /></label>
        <label>Price rise at each yearly renewal (%)<input type="number" min={0} max={50} step="0.5" value={rise} onChange={(e) => setRise(e.target.value)} /></label>
        <label className="checkbox"><input type="checkbox" checked={pending} onChange={(e) => setPending(e.target.checked)} /> Include choices still waiting for approval</label>
      </form>
      {error && <ErrorNotice title="Cost ahead didn’t load" message={error} onRetry={load} />}
      {!data && !error && <SkeletonTable rows={4} columns={4} />}
      {data && (
        <>
          <div className="stats">
            <Stat label="Company pays each month" value={money(data.company_monthly, cur)} />
            <Stat label="Staff pay each month" value={money(data.staff_monthly, cur)} />
            <Stat label={`Total over ${data.months} months`} value={money(data.period_total, cur)} note={`Company share ${money(data.period_company, cur)}`} />
          </div>
          <p className="muted small">{data.why}</p>
          {!data.plans.length
            ? <div className="card"><EmptyState icon="inbox" title="No running enrolments" line="Once HR approves benefit choices, their costs are projected here." /></div>
            : (
              <div className="card">
                <table>
                  <thead><tr><th>Plan</th><th>People</th><th>Staff a month</th><th>Company a month</th><th>Total a month</th></tr></thead>
                  <tbody>{data.plans.map((p) => (
                    <tr key={p.plan}><td>{p.plan}{p.kind ? <span className="muted small"> · {p.kind}</span> : null}</td>
                      <td>{p.people}{p.pending ? <span className="muted small"> ({p.pending} waiting)</span> : null}</td>
                      <td>{money(p.staff_monthly, cur)}</td><td>{money(p.company_monthly, cur)}</td><td>{money(p.total_monthly, cur)}</td></tr>
                  ))}</tbody>
                </table>
                <h3>Month by month</h3>
                <table>
                  <thead><tr><th>Month</th><th>Company</th><th>Staff</th><th>Total</th></tr></thead>
                  <tbody>{data.series.map((s) => (
                    <tr key={s.month}><td>{s.month}{s.renewal && <span className="badge"> Renewal</span>}</td>
                      <td>{money(s.company, cur)}</td><td>{money(s.staff, cur)}</td><td>{money(s.total, cur)}</td></tr>
                  ))}</tbody>
                </table>
              </div>
            )}
        </>
      )}
    </div>
  );
}

type Dep = { id: string; employee: string; name: string; relationship: string; birth_date: string | null; age: number | null;
  covered: boolean; status: 'waiting' | 'verified' | 'rejected'; evidence: string | null; note: string | null; checked_at: string | null; flags: string[] };
type DepData = { totals: { all: number; covered: number; verified: number; to_check: number }; rows: Dep[] };
const STATUS: Record<Dep['status'], string> = { waiting: 'Not checked', verified: 'Verified', rejected: 'Not accepted' };

function FamilyView() {
  const [data, setData] = useState<DepData | null>(null);
  const [error, setError] = useState('');
  const [edit, setEdit] = useState<{ dep: Dep; status: Dep['status']; evidence: string; note: string } | null>(null);
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try { setData(await rpc<DepData>('comp', 'bn8115_dependants')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!edit) return;
    run(async () => {
      try {
        await rpc('comp', 'bn8115_check', { p_dependant: edit.dep.id, p_status: edit.status, p_evidence: edit.evidence, p_note: edit.note });
        toast.success('Check saved');
        setEdit(null);
        await load();
      } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    });
  };

  if (error) return <ErrorNotice title="Family members didn’t load" message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={4} columns={5} />;
  if (!data.rows.length) return <div className="card"><EmptyState icon="team" title="No family members on file" line="When staff add a spouse, partner or child on My benefits, they show here to check." /></div>;
  return (
    <div className="stack">
      <div className="stats">
        <Stat label="Family members" value={data.totals.all} />
        <Stat label="Covered on a plan" value={data.totals.covered} />
        <Stat label="Verified" value={data.totals.verified} tone="good" />
        <Stat label="To look at" value={data.totals.to_check} tone={data.totals.to_check ? 'warn' : undefined} />
      </div>
      <div className="card">
        <table>
          <thead><tr><th>Name</th><th>Staff member</th><th>Relationship</th><th>Age</th><th>Covered</th><th>Status</th><th>To look at</th><th /></tr></thead>
          <tbody>{data.rows.map((d) => (
            <tr key={d.id}>
              <td>{d.name}</td><td>{d.employee}</td><td>{d.relationship}</td>
              <td>{d.age ?? '-'}</td><td>{d.covered ? 'Yes' : 'No'}</td>
              <td>{STATUS[d.status]}{d.checked_at && <div className="muted small">{formatDate(d.checked_at)}{d.evidence ? ` · ${d.evidence}` : ''}</div>}</td>
              <td className="small">{d.flags.length ? d.flags.join(' ') : <span className="muted">Nothing</span>}</td>
              <td><button className="small" onClick={() => setEdit({ dep: d, status: d.status === 'waiting' ? 'verified' : d.status, evidence: d.evidence || '', note: d.note || '' })}>Check</button></td>
            </tr>
          ))}</tbody>
        </table>
      </div>
      {edit && (
        <Modal title={`Check ${edit.dep.name}`} onClose={() => setEdit(null)}>
          <form className="stack" onSubmit={save}>
            <label>Result
              <select value={edit.status} onChange={(e) => setEdit({ ...edit, status: e.target.value as Dep['status'] })}>
                <option value="verified">Verified</option><option value="rejected">Not accepted</option><option value="waiting">Not checked yet</option>
              </select>
            </label>
            <label>Proof seen<input maxLength={200} value={edit.evidence} onChange={(e) => setEdit({ ...edit, evidence: e.target.value })} placeholder="For example: birth certificate" /></label>
            <label>Note<textarea maxLength={500} value={edit.note} onChange={(e) => setEdit({ ...edit, note: e.target.value })} /></label>
            <p className="muted small">Keep the document itself in Staff documents. Only what you saw is recorded here.</p>
            <div className="row-actions"><button type="button" onClick={() => setEdit(null)}>Cancel</button><button className="primary" type="submit" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

type Check = { key: string; title: string; count: number; ok: boolean; examples: string[]; why: string };
type Rules = { as_of: string; passed: number; total: number; note: string; checks: Check[] };

function RulesView() {
  const [data, setData] = useState<Rules | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    try { setData(await rpc<Rules>('comp', 'bn8116_compliance')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  if (error) return <ErrorNotice title="Checklist didn’t load" message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={6} columns={2} />;
  return (
    <div className="stack">
      <div className="stats">
        <Stat label="Checks passed" value={`${data.passed} of ${data.total}`} tone={data.passed === data.total ? 'good' : 'warn'} note={`As of ${formatDate(data.as_of)}`} />
      </div>
      <p className="muted small">{data.note}</p>
      {data.checks.map((c) => (
        <div key={c.key} className="card stack">
          <div className="page-head">
            <h2>{c.title}</h2>
            <span className={`badge${c.ok ? '' : ' overdue'}`}>{c.ok ? 'OK' : `${c.count} to fix`}</span>
          </div>
          <p className="muted small">{c.why}</p>
          {!c.ok && c.examples.length > 0 && <ul>{c.examples.map((x) => <li key={x} className="small">{x}</li>)}</ul>}
        </div>
      ))}
    </div>
  );
}
