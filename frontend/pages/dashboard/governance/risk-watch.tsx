import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Card, GovPage, Loading, Person, PersonSelect, Pill, Stat, Tabs, confirmDelete, day, todayIso, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Risk watch: key risk indicators with amber and red limits, how much risk the company will carry in each category,
// open risks above that limit, and risks that keep producing incidents. Rules only; every flag has a Why? line.
export default function RiskWatch() {
  return <AppShell><RiskWatchApp /></AppShell>;
}

type Level = 'red' | 'amber' | 'green' | 'none';
type Reading = { id: string; read_on: string; value: number; note: string };
type Kri = {
  id: string; name: string; unit: string; worse_when: 'up' | 'down'; amber: number; red: number; check_days: number;
  owner_id: string | null; owner: string | null; risk_id: string | null; risk: string | null;
  latest: number | null; latest_on: string | null; previous: number | null; level: Level; stale: boolean; why: string; readings: Reading[];
};
type Appetite = { category: string; max_score: number; statement: string; updated_at: string };
type Breach = { id: string; ref: number; title: string; category: string; residual_score: number; max_score: number; owner: string | null; why: string };
type Pressure = { id: string; ref: number; title: string; residual_score: number; incidents: number; last_at: string; why: string };
type Data = {
  can_manage: boolean; appetite: Appetite[]; breaches: Breach[]; incident_pressure: Pressure[]; kris: Kri[];
  risks: { id: string; ref: number; title: string; category: string }[]; people: Person[];
};

const CATEGORY: Record<string, string> = {
  strategic: 'Strategic', financial: 'Financial', operational: 'Operational', compliance: 'Legal and compliance', cyber: 'Cyber and IT',
  people: 'People', health_safety: 'Health and safety', third_party: 'Suppliers and partners', reputational: 'Reputation',
  environmental: 'Environmental', other: 'Other'
};
const LEVEL: Record<Level, { label: string; tone: 'good' | 'warn' | 'bad' | 'muted' }> = {
  red: { label: 'Red', tone: 'bad' }, amber: { label: 'Amber', tone: 'warn' }, green: { label: 'Green', tone: 'good' }, none: { label: 'No reading', tone: 'muted' }
};
const TITLE = 'Risk watch';
const LINE = 'Early warning numbers for your biggest risks, how much risk you are willing to carry in each area, and the risks that keep turning into incidents.';
type Tab = 'indicators' | 'appetite' | 'incidents';

function RiskWatchApp() {
  const { data, error, reload } = useRpc<Data>('risk_watch');
  const [tab, setTab] = useState<Tab>('indicators');
  const [editing, setEditing] = useState<Kri | 'new' | null>(null);
  const [reading, setReading] = useState<Kri | null>(null);
  const [appetite, setAppetite] = useState<string | null>(null);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const red = data.kris.filter((k) => k.level === 'red').length;
  const amber = data.kris.filter((k) => k.level === 'amber').length;
  const stale = data.kris.filter((k) => k.stale).length;

  return (
    <GovPage title={TITLE} line={LINE} actions={data.can_manage && tab === 'indicators' ? <button className="primary" onClick={() => setEditing('new')}>New indicator</button> : undefined}>
      {error && <ErrorNotice title="Couldn’t refresh" message={error} onRetry={reload} />}
      <div className="stats">
        <Stat label="Indicators in red" value={red} tone={red ? 'bad' : 'good'} note={red ? 'Past the red limit now' : 'None past the red limit'} />
        <Stat label="Indicators in amber" value={amber} tone={amber ? 'warn' : 'good'} />
        <Stat label="Risks above appetite" value={data.breaches.length} tone={data.breaches.length ? 'bad' : 'good'} note={data.appetite.length ? undefined : 'Set limits to check this'} />
        <Stat label="Readings overdue" value={stale} tone={stale ? 'warn' : 'good'} />
      </div>
      <Tabs value={tab} onChange={(id) => setTab(id as Tab)} options={[
        { id: 'indicators', label: `Key risk indicators (${data.kris.length})` },
        { id: 'appetite', label: `Risk appetite (${data.breaches.length} above)` },
        { id: 'incidents', label: `Incident links (${data.incident_pressure.length})` }
      ]} />
      {tab === 'indicators' && <Indicators data={data} onEdit={setEditing} onRead={setReading} />}
      {tab === 'appetite' && <AppetiteView data={data} onEdit={setAppetite} />}
      {tab === 'incidents' && <IncidentView data={data} />}
      {editing && <KriForm data={data} kri={editing === 'new' ? null : editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); reload(); }} />}
      {reading && <ReadingForm kri={reading} canManage={data.can_manage} onClose={() => setReading(null)} onSaved={() => { setReading(null); reload(); }} />}
      {appetite && <AppetiteForm category={appetite} current={data.appetite.find((a) => a.category === appetite) || null} onClose={() => setAppetite(null)} onSaved={() => { setAppetite(null); reload(); }} />}
    </GovPage>
  );
}

const fmt = (v: number | null, unit: string) => (v === null || v === undefined ? '-' : `${Number(v).toLocaleString('en-US')}${unit ? ` ${unit}` : ''}`);

function Indicators({ data, onEdit, onRead }: { data: Data; onEdit: (k: Kri) => void; onRead: (k: Kri) => void }) {
  if (data.kris.length === 0) {
    return <EmptyState icon="governance" title="No indicators yet"
      line="Pick a number that moves before a risk turns into a problem, such as days of cash left, staff leaving per month or overdue supplier checks. Set an amber and a red limit and record it regularly." />;
  }
  return (
    <Card title="Key risk indicators" aside="Worst first">
      <table>
        <thead><tr><th>Indicator</th><th>Risk</th><th>Latest</th><th>Limits</th><th>Status</th><th>Why?</th><th /></tr></thead>
        <tbody>
          {data.kris.map((k) => (
            <tr key={k.id}>
              <td className="wrap"><strong>{k.name}</strong><div className="muted small">{k.owner ? `Owner ${k.owner}` : 'No owner'} · check every {k.check_days} days</div></td>
              <td className="wrap">{k.risk || <span className="muted small">Not linked</span>}</td>
              <td>{fmt(k.latest, k.unit)}<div className="muted small">{day(k.latest_on)}</div></td>
              <td className="small">Amber {k.worse_when === 'up' ? '≥' : '≤'} {k.amber}<br />Red {k.worse_when === 'up' ? '≥' : '≤'} {k.red}</td>
              <td><Pill tone={LEVEL[k.level].tone}>{LEVEL[k.level].label}</Pill>{k.stale && k.level !== 'none' && <div className={`small ${g.bad}`}>Reading overdue</div>}</td>
              <td className="wrap small muted">{k.why}</td>
              <td>
                <button className="small" onClick={() => onRead(k)}>Add reading</button>
                {data.can_manage && <button className="small ghost" onClick={() => onEdit(k)}>Edit</button>}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </Card>
  );
}

function AppetiteView({ data, onEdit }: { data: Data; onEdit: (c: string) => void }) {
  const set = new Map(data.appetite.map((a) => [a.category, a]));
  return (
    <div className="stack">
      <Card title="Risks above appetite" aside="Open risks, score after controls">
        {data.breaches.length === 0
          ? <span className="muted small">{data.appetite.length ? 'Every open risk is within the limit for its area.' : 'Set a limit for at least one area below to start checking.'}</span>
          : (
            <table>
              <thead><tr><th>Risk</th><th>Area</th><th>Score</th><th>Limit</th><th>Why?</th></tr></thead>
              <tbody>{data.breaches.map((b) => (
                <tr key={b.id}>
                  <td className="wrap"><Link href="/dashboard/governance/risks"><strong>R-{b.ref} {b.title}</strong></Link><div className="muted small">{b.owner || 'No owner'}</div></td>
                  <td>{CATEGORY[b.category] || b.category}</td>
                  <td><Pill tone="bad">{b.residual_score}</Pill></td>
                  <td>{b.max_score}</td>
                  <td className="wrap small muted">{b.why}</td>
                </tr>))}
              </tbody>
            </table>)}
      </Card>
      <Card title="Appetite by area" aside="Highest score after controls you will carry (1-25)">
        <table>
          <thead><tr><th>Area</th><th>Limit</th><th>What it means</th><th /></tr></thead>
          <tbody>{Object.keys(CATEGORY).map((c) => {
            const a = set.get(c);
            return (
              <tr key={c}>
                <td>{CATEGORY[c]}</td>
                <td>{a ? a.max_score : <span className="muted small">Not set</span>}</td>
                <td className="wrap small">{a?.statement || <span className="muted">-</span>}</td>
                <td>{data.can_manage && <button className="small ghost" onClick={() => onEdit(c)}>{a ? 'Change' : 'Set limit'}</button>}</td>
              </tr>
            );
          })}</tbody>
        </table>
      </Card>
    </div>
  );
}

function IncidentView({ data }: { data: Data }) {
  if (data.incident_pressure.length === 0) {
    return <EmptyState icon="governance" title="No risk is producing repeat incidents"
      line="When two or more incidents in the last 12 months are linked to the same open risk, it shows here so you can check its score. Link incidents to risks in the incident log." />;
  }
  return (
    <Card title="Risks with repeat incidents" aside="Last 12 months">
      <table>
        <thead><tr><th>Risk</th><th>Score</th><th>Incidents</th><th>Latest</th><th>Why?</th></tr></thead>
        <tbody>{data.incident_pressure.map((p) => (
          <tr key={p.id}>
            <td className="wrap"><Link href="/dashboard/governance/risks"><strong>R-{p.ref} {p.title}</strong></Link></td>
            <td>{p.residual_score}</td>
            <td><Link href="/dashboard/governance/incidents">{p.incidents}</Link></td>
            <td>{day(p.last_at)}</td>
            <td className="wrap small muted">{p.why}</td>
          </tr>))}
        </tbody>
      </table>
    </Card>
  );
}

function KriForm({ data, kri, onClose, onSaved }: { data: Data; kri: Kri | null; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [err, setErr] = useState('');
  const [f, setF] = useState({
    name: kri?.name || '', unit: kri?.unit || '', worse_when: kri?.worse_when || 'up', amber: kri ? String(kri.amber) : '', red: kri ? String(kri.red) : '',
    check_days: String(kri?.check_days ?? 30), risk_id: kri?.risk_id || '', owner_id: kri?.owner_id || ''
  });
  const set = (k: keyof typeof f, v: string) => setF((p) => ({ ...p, [k]: v }));
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'save_kri', { p_id: kri?.id || null, p_data: f });
        toast.success(kri ? 'Indicator saved' : 'Indicator added');
        onSaved();
      } catch (x: any) { setErr(x.message); }
    });
  };
  const archive = () => run(async () => {
    if (!kri || !(await confirmDelete(`the indicator "${kri.name}" and stop tracking it`))) return;
    try { await rpc('grc', 'archive_kri', { p_id: kri.id }); toast.success('Indicator removed'); onSaved(); } catch (x: any) { setErr(x.message); }
  });
  return (
    <Modal title={kri ? 'Edit indicator' : 'New indicator'} onClose={onClose}>
      <form onSubmit={save} className={g.fields}>
        {err && <p className="error">{err}</p>}
        <label>Name<input value={f.name} onChange={(e) => set('name', e.target.value)} placeholder="Days of cash left" required maxLength={200} /></label>
        <label>Unit<input value={f.unit} onChange={(e) => set('unit', e.target.value)} placeholder="days, %, count" maxLength={30} /></label>
        <label>Which way is worse<select value={f.worse_when} onChange={(e) => set('worse_when', e.target.value)}>
          <option value="up">Higher is worse</option><option value="down">Lower is worse</option></select></label>
        <label>Amber at<input type="number" step="any" value={f.amber} onChange={(e) => set('amber', e.target.value)} required /></label>
        <label>Red at<input type="number" step="any" value={f.red} onChange={(e) => set('red', e.target.value)} required /></label>
        <label>Check every (days)<input type="number" min={1} max={366} value={f.check_days} onChange={(e) => set('check_days', e.target.value)} /></label>
        <label>Risk it warns about<select value={f.risk_id} onChange={(e) => set('risk_id', e.target.value)}>
          <option value="">Not linked</option>{data.risks.map((r) => <option key={r.id} value={r.id}>R-{r.ref} {r.title}</option>)}</select></label>
        <PersonSelect people={data.people} value={f.owner_id} onChange={(v) => set('owner_id', v)} />
        <div className="form-actions">
          {kri && <button type="button" className="ghost danger" onClick={archive} disabled={busy}>Remove</button>}
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}

function ReadingForm({ kri, canManage, onClose, onSaved }: { kri: Kri; canManage: boolean; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [err, setErr] = useState('');
  const [value, setValue] = useState('');
  const [on, setOn] = useState(todayIso());
  const [note, setNote] = useState('');
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'add_kri_reading', { p_kri: kri.id, p_value: Number(value), p_read_on: on, p_note: note || null });
        toast.success('Reading added');
        onSaved();
      } catch (x: any) { setErr(x.message); }
    });
  };
  const remove = (r: Reading) => run(async () => {
    if (!(await confirmDelete(`the reading from ${day(r.read_on)}`))) return;
    try { await rpc('grc', 'delete_kri_reading', { p_id: r.id }); toast.success('Reading deleted'); onSaved(); } catch (x: any) { setErr(x.message); }
  });
  return (
    <Modal title={kri.name} onClose={onClose}>
      <form onSubmit={save} className={g.fields}>
        {err && <p className="error">{err}</p>}
        <label>Reading{kri.unit ? ` (${kri.unit})` : ''}<input type="number" step="any" value={value} onChange={(e) => setValue(e.target.value)} required /></label>
        <label>Date<input type="date" value={on} max={todayIso()} onChange={(e) => setOn(e.target.value)} required /></label>
        <label>Note<input value={note} onChange={(e) => setNote(e.target.value)} maxLength={500} placeholder="Optional" /></label>
        <div className="form-actions"><button type="button" onClick={onClose}>Close</button><button className="primary" disabled={busy || value === ''}>Add reading</button></div>
      </form>
      {kri.readings.length > 0 && (
        <table>
          <thead><tr><th>Date</th><th>Reading</th><th>Note</th>{canManage && <th />}</tr></thead>
          <tbody>{kri.readings.map((r) => (
            <tr key={r.id}><td>{day(r.read_on)}</td><td>{fmt(r.value, kri.unit)}</td><td className="wrap small">{r.note}</td>
              {canManage && <td><button className="small ghost" onClick={() => remove(r)} disabled={busy}>Delete</button></td>}</tr>))}
          </tbody>
        </table>
      )}
    </Modal>
  );
}

function AppetiteForm({ category, current, onClose, onSaved }: { category: string; current: Appetite | null; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [err, setErr] = useState('');
  const [max, setMax] = useState(String(current?.max_score ?? 9));
  const [statement, setStatement] = useState(current?.statement || '');
  const save = (clear: boolean) => run(async () => {
    try {
      await rpc('grc', 'save_risk_appetite', { p_category: category, p_max_score: clear ? null : Number(max), p_statement: statement || null });
      toast.success(clear ? 'Limit cleared' : 'Limit saved');
      onSaved();
    } catch (x: any) { setErr(x.message); }
  });
  return (
    <Modal title={`Appetite: ${CATEGORY[category] || category}`} onClose={onClose}>
      <form onSubmit={(e) => { e.preventDefault(); save(false); }} className={g.fields}>
        {err && <p className="error">{err}</p>}
        <label>Highest score after controls (1-25)
          <select value={max} onChange={(e) => setMax(e.target.value)}>
            {[2, 4, 6, 9, 12, 16, 20, 25].map((n) => <option key={n} value={n}>{n} ({n >= 15 ? 'critical' : n >= 10 ? 'high' : n >= 5 ? 'medium' : 'low'} at most)</option>)}
          </select>
        </label>
        <label>What it means<textarea rows={3} value={statement} onChange={(e) => setStatement(e.target.value)} maxLength={1000}
          placeholder="We take no chances with health and safety law, but accept some risk to grow sales." /></label>
        <p className="muted small">Score = likelihood (1-5) x impact (1-5) after controls, as on the risk register. Open risks above this limit show as above appetite.</p>
        <div className="form-actions">
          {current && <button type="button" className="ghost danger" onClick={() => save(true)} disabled={busy}>Clear limit</button>}
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
