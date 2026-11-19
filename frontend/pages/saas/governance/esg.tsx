import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import Segmented from '@/components/ui/Segmented';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, GovPage, Loading, Meter, co2, day, money, num, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Esg() {
  return <AppShell><EsgApp /></AppShell>;
}

type Report = {
  year: number; company: string; base: string;
  notes: { environment: string; social: string; governance: string; updated_at: string } | null;
  environment: {
    s1: number; s2: number; s3: number; total: number; last_year: number; revenue: number; months: number; electricity_kwh: number;
    top: { name: string; scope: number; kg: number }[]; sources: string[];
    targets: { id: string; scope: string; baseline_year: number; target_year: number; reduction_pct: number; baseline_kg: number; target_kg: number; expected_kg: number; this_year_kg: number | null }[];
  };
  social: {
    headcount: number; headcount_start: number; joiners: number; leavers: number; by_type: Record<string, number>;
    by_department: { name: string; count: number }[]; gender_recorded: boolean; policy_signoff: { needed: number; signed: number };
  };
  governance: {
    entities: number; directors: number; meetings_held: number; resolutions_passed: number; policies: number; controls: number; controls_effective: number;
    frameworks: { name: string; pct: number }[]; audits: number; findings_open: { critical: number; high: number; medium: number; low: number };
    findings_closed: number; key_dates_late: number;
  };
};
const TYPE: Record<string, string> = { full_time: 'Full time', part_time: 'Part time', contractor: 'Contractors', temporary: 'Temporary', intern: 'Interns', other: 'Other' };
const SCOPE_TARGET: Record<string, string> = { all: 'all scopes', '12': 'Scopes 1 and 2', '3': 'Scope 3' };
const TITLE = 'ESG report';
const LINE = 'Environment, social and governance in one page, built from your own records. Add a few lines of your own and print or save it as a PDF.';

function EsgApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [year, setYear] = useState(new Date().getFullYear());
  const { data, error, reload } = useRpc<Report>('esg_report', { p_year: year }, [year]);
  const [editing, setEditing] = useState(false);
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const e = data.environment;
  const s = data.social;
  const gv = data.governance;
  const change = e.last_year > 0 ? ((e.total - e.last_year) / e.last_year) * 100 : null;
  const intensity = e.revenue > 0 ? e.total / (e.revenue / 1000) : null;
  const findings = gv.findings_open.critical + gv.findings_open.high + gv.findings_open.medium + gv.findings_open.low;
  const partial = year === new Date().getFullYear();
  const turnover = s.headcount_start > 0 ? (s.leavers / ((s.headcount_start + s.headcount) / 2)) * 100 : null;

  return (
    <GovPage title={TITLE} line={LINE} actions={<span className={`${g.actions} ${g.noPrint}`}>
      <Segmented<string> size="sm" label="Report year" value={String(year)} onChange={(v) => setYear(Number(v))} options={[0, 1, 2, 3].map((n) => String(new Date().getFullYear() - n)).map((y) => ({ value: y, label: y }))} />
      {canEdit && <button type="button" onClick={() => setEditing(true)}>Write the summary</button>}
      <button className="primary always" onClick={() => window.print()}>Print or save as PDF</button>
    </span>}>
      {(() => {
        const gaps = [
          e.months < (partial ? new Date().getMonth() + 1 : 12) && `emissions are missing for ${(partial ? new Date().getMonth() + 1 : 12) - e.months} ${(partial ? new Date().getMonth() + 1 : 12) - e.months === 1 ? 'month' : 'months'}`,
          !data.notes?.environment && !data.notes?.social && !data.notes?.governance && 'there is no written summary yet',
          e.targets.some((t) => t.this_year_kg !== null && t.this_year_kg > t.expected_kg) && 'a reduction target is behind',
          gv.key_dates_late > 0 && `${gv.key_dates_late} statutory ${gv.key_dates_late === 1 ? 'date was' : 'dates were'} missed`
        ].filter(Boolean) as string[];
        return gaps.length ? <p className={`notice ${g.noPrint}`} role="status"><strong>Before you share this:</strong> {gaps.join('; ')}.</p> : null;
      })()}
      <div className={`card ${g.report}`}>
        <div className={g.reportHead}>
          <div>
            <span className="muted small">Environmental, social and governance report</span>
            <h2>{data.company}, {year}{partial ? ' so far' : ''}</h2>
          </div>
          <span className="muted small">Prepared {day(new Date().toISOString())} from Get-ly records</span>
        </div>

        <section className={g.pillar}>
          <h3>Environment</h3>
          {data.notes?.environment && <p className={g.text}>{data.notes.environment}</p>}
          <div className="stats">
            <div className="card"><span className="stat-label">Total emissions</span><span className="stat-value">{co2(e.total)}</span><span className="muted">{change === null ? 'CO2 equivalent' : `${change > 0 ? 'Up' : 'Down'} ${Math.abs(change).toFixed(0)}% on ${year - 1}`}</span></div>
            <div className="card"><span className="stat-label">Scope 1</span><span className="stat-value">{co2(e.s1)}</span><span className="muted">Fuel burned</span></div>
            <div className="card"><span className="stat-label">Scope 2</span><span className="stat-value">{co2(e.s2)}</span><span className="muted">{num(e.electricity_kwh)} kWh of electricity</span></div>
            <div className="card"><span className="stat-label">Scope 3</span><span className="stat-value">{co2(e.s3)}</span><span className="muted">Goods and services bought</span></div>
          </div>
          <div className={g.grid2}>
            <dl className={g.kv}>
              <div><dt>Intensity</dt><dd>{intensity === null ? '-' : `${num(intensity)} kg CO2e per ${data.base} 1,000 of sales`}</dd></div>
              <div><dt>Sales in the period</dt><dd>{money(e.revenue, data.base)}</dd></div>
              <div><dt>Months with data</dt><dd>{e.months}</dd></div>
              {e.targets.map((t) => (
                <div key={t.id}><dt>Target: cut {SCOPE_TARGET[t.scope]} {num(t.reduction_pct)}% by {t.target_year} from {t.baseline_year}</dt>
                  <dd>{t.this_year_kg === null ? 'No data this year' : t.this_year_kg <= t.expected_kg ? 'On track' : `Behind by ${co2(t.this_year_kg - t.expected_kg)}`}</dd></div>
              ))}
            </dl>
            <div>
              <span className="muted small">Largest sources</span>
              <ul className={g.list}>{e.top.map((x) => <li key={x.name}><span>{x.name} <span className="muted small">scope {x.scope}</span></span><span className="num">{co2(x.kg)}</span></li>)}</ul>
            </div>
          </div>
          {e.sources.length > 0 && <ul className={g.sources}>{e.sources.map((src) => <li key={src}>{src}</li>)}</ul>}
        </section>

        <section className={g.pillar}>
          <h3>Social</h3>
          {data.notes?.social && <p className={g.text}>{data.notes.social}</p>}
          <div className="stats">
            <div className="card"><span className="stat-label">People</span><span className="stat-value">{s.headcount}</span><span className="muted">{s.headcount_start} at the start of the year</span></div>
            <div className="card"><span className="stat-label">Joined</span><span className="stat-value">{s.joiners}</span></div>
            <div className="card"><span className="stat-label">Left</span><span className="stat-value">{s.leavers}</span><span className="muted">{turnover === null ? '' : `${turnover.toFixed(0)}% turnover`}</span></div>
            <div className="card"><span className="stat-label">Policies signed</span><span className="stat-value">{s.policy_signoff.needed ? `${Math.round((s.policy_signoff.signed / s.policy_signoff.needed) * 100)}%` : '-'}</span><span className="muted">{s.policy_signoff.signed} of {s.policy_signoff.needed}</span></div>
          </div>
          <dl className={g.kv}>
            {Object.entries(s.by_type).map(([k, v]) => <div key={k}><dt>{TYPE[k] || k}</dt><dd>{v}</dd></div>)}
            {s.by_department.length > 1 && s.by_department.map((d) => <div key={d.name}><dt>{d.name}</dt><dd>{d.count}</dd></div>)}
          </dl>
          {!s.gender_recorded && <p className="muted small" style={{ margin: 0 }}>HR doesn’t record gender, so a gender split isn’t shown.</p>}
        </section>

        <section className={g.pillar}>
          <h3>Governance</h3>
          {data.notes?.governance && <p className={g.text}>{data.notes.governance}</p>}
          <div className="stats">
            <div className="card"><span className="stat-label">Board meetings held</span><span className="stat-value">{gv.meetings_held}</span><span className="muted">{gv.resolutions_passed} resolutions passed</span></div>
            <div className="card"><span className="stat-label">Directors</span><span className="stat-value">{gv.directors}</span><span className="muted">Across {gv.entities} {gv.entities === 1 ? 'company' : 'companies'}</span></div>
            <div className="card"><span className="stat-label">Controls working</span><span className="stat-value">{gv.controls ? `${Math.round((gv.controls_effective / gv.controls) * 100)}%` : '-'}</span><span className="muted">{gv.controls_effective} of {gv.controls}</span></div>
            <div className="card"><span className="stat-label">Open audit findings</span><span className="stat-value">{findings}</span><span className="muted">{gv.findings_open.critical + gv.findings_open.high} high or critical · {gv.findings_closed} closed this year</span></div>
          </div>
          <div className={g.grid2}>
            <div className="stack">
              {gv.frameworks.map((f) => <div key={f.name} className={g.framework}><div className={g.frameworkHead}><span>{f.name}</span><strong>{f.pct}% ready</strong></div><Meter pct={f.pct} label={f.name} /></div>)}
            </div>
            <dl className={g.kv}>
              <div><dt>Published policies</dt><dd>{gv.policies}</dd></div>
              <div><dt>Audits this year</dt><dd>{gv.audits}</dd></div>
              <div><dt>Statutory dates missed</dt><dd>{gv.key_dates_late}</dd></div>
            </dl>
          </div>
        </section>
        <p className="muted small" style={{ margin: 0 }}>Emissions follow the GHG Protocol scopes. Electricity is location-based. Purchases use spend-based factors, which are estimates; supplier-specific data would be more precise.</p>
      </div>
      {editing && <NotesForm year={year} notes={data.notes} onClose={() => setEditing(false)} onSaved={() => { setEditing(false); reload(); }} />}
    </GovPage>
  );
}

function NotesForm({ year, notes, onClose, onSaved }: { year: number; notes: Report['notes']; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ environment: '', social: '', governance: '' });
  useEffect(() => { if (notes) setForm({ environment: notes.environment, social: notes.social, governance: notes.governance }); }, [notes]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_esg_notes', { p_year: year, p_data: form }); toast.success('Summary saved'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Summary for ${year}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Environment<textarea maxLength={4000} value={form.environment} onChange={(e) => setForm({ ...form, environment: e.target.value })} placeholder="What changed, and what you plan next" /></label>
        <label>Social<textarea maxLength={4000} value={form.social} onChange={(e) => setForm({ ...form, social: e.target.value })} placeholder="Your people, training, pay and benefits" /></label>
        <label>Governance<textarea maxLength={4000} value={form.governance} onChange={(e) => setForm({ ...form, governance: e.target.value })} placeholder="How the company is run and checked" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
      </form>
    </Modal>
  );
}
