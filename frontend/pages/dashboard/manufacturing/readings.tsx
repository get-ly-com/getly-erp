import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ManufacturingNav from '@/components/ManufacturingNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Operational readings: one shift log for wells, mines, quarries and power plants (output, run hours,
// downtime with reason, totaliser readings) and the daily production report built from it.
// A customer meter reading taken on the round goes to Meters and billing, which raises usage invoices.
export default function Readings() {
  return <AppShell><ReadingsApp /></AppShell>;
}

const DOWN: Record<string, string> = { planned_maintenance: 'Planned maintenance', breakdown: 'Breakdown', weather: 'Weather', grid_curtailment: 'Grid curtailment', power_outage: 'Power outage', no_feed: 'No feed or ore', safety_stop: 'Safety stop', waiting: 'Waiting on parts or crew', other: 'Other' };
const num = (v: any) => Number(v || 0);
const daysAgo = (n: number) => new Date(Date.now() - n * 864e5).toISOString().slice(0, 10);

function ReadingsApp() {
  const [range, setRange] = useState({ from: daysAgo(6), to: today() });
  const [site, setSite] = useState('');
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [logging, setLogging] = useState(false);
  const load = () => rpc('mfg', 'res_daily_report', { p_from: range.from, p_to: range.to, p_site: site || null })
    .then((d: any) => { setData(d); setError(''); }).catch((err) => { setError(err.message); setData({ sites: [], meters: [], days: [], downtime: [] }); });
  useEffect(() => { load(); }, [range.from, range.to, site]);

  const days: any[] = data?.days || [];
  const downTotal = days.reduce((n, d) => n + num(d.downtime_hours), 0);
  const runTotal = days.reduce((n, d) => n + num(d.operating_hours), 0);

  return (
    <div className="stack">
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Operational readings</h1>
          <p className="muted">Log each shift’s output, run hours and downtime for every well, mine, quarry or plant, and get the daily production report. Customer meter readings go to <Link href="/dashboard/manufacturing/resources?tab=meters">Meters and billing</Link>. Telecom and internet usage is billed on <Link href="/dashboard/subscriptions/isp">Internet service</Link> and <Link href="/dashboard/subscriptions/telecom">Telecom tools</Link>.</p>
        </div>
        <div className="actions"><button onClick={() => window.print()}>Print report</button><button className="primary" disabled={!data?.sites?.length} onClick={() => setLogging(true)}>Log reading</button></div>
      </div>
      <div className="form-grid no-print">
        <label>From<input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
        <label>To<input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
        <label>Site<select value={site} onChange={(e) => setSite(e.target.value)}><option value="">All sites</option>{(data?.sites || []).map((s: any) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
      </div>
      {error && <ErrorNotice title="Readings didn’t load" message={error} onRetry={load} />}
      {!data ? <SkeletonTable rows={4} columns={6} /> : data.sites.length === 0 ? (
        <div className="card"><EmptyState icon="manufacturing" title="No sites yet" line="Add each well, mine, quarry or plant with the unit it produces in. Then log readings here every shift." action={{ label: 'Add a site', href: '/dashboard/manufacturing/resources' }} /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Run hours</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{runTotal.toLocaleString()}</strong></div>
            <div className="card"><span className="muted small">Downtime</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{downTotal.toLocaleString()} h</strong>{data.downtime[0] && <span className="muted small">Mostly {DOWN[data.downtime[0].category]?.toLowerCase()}</span>}</div>
            <div className="card"><span className="muted small">Availability</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{runTotal + downTotal > 0 ? `${Math.round(1000 * runTotal / (runTotal + downTotal)) / 10}%` : '—'}</strong></div>
          </div>
          {days.length === 0 ? <div className="card"><EmptyState compact icon="search" title="No readings in this period" action={{ label: 'Log reading', onClick: () => setLogging(true) }} /></div> : (
            <div className="card table-wrap">
              <h2>Daily production report</h2>
              <table>
                <thead><tr><th scope="col">Date</th><th scope="col">Site</th><th scope="col">Shift</th><th scope="col" className="num">Output</th><th scope="col" className="num">Run h</th><th scope="col" className="num">Down h</th><th scope="col">Downtime reason</th><th scope="col" className="num">Availability</th></tr></thead>
                <tbody>{days.flatMap((d) => d.shifts.map((s: any, i: number) => (
                  <tr key={s.id}>
                    <td>{i === 0 ? formatDate(d.log_date) : ''}</td>
                    <td>{i === 0 ? <strong>{d.site}</strong> : ''}</td>
                    <td>{s.shift || '—'}{s.crew && <div className="muted small">{s.crew}</div>}</td>
                    <td className="num">{num(s.quantity).toLocaleString()} {d.unit}{s.reading_end != null && <div className="muted small">{num(s.reading_start).toLocaleString()} → {num(s.reading_end).toLocaleString()}</div>}</td>
                    <td className="num">{s.operating_hours ?? '—'}</td>
                    <td className="num">{num(s.downtime_hours) > 0 ? s.downtime_hours : '—'}</td>
                    <td className="wrap">{s.downtime_category ? <>{DOWN[s.downtime_category]}{s.downtime_reason && <div className="muted small">{s.downtime_reason}</div>}</> : '—'}</td>
                    <td className="num">{i === d.shifts.length - 1 ? <><strong>{num(d.output).toLocaleString()} {d.unit}</strong><div className="muted small">{d.availability != null ? `${d.availability}% available` : ''}{num(d.value) > 0 ? ` · ${money(d.value)}` : ''}</div></> : ''}</td>
                  </tr>
                )))}</tbody>
              </table>
            </div>
          )}
        </>
      )}
      {logging && data && <ReadingForm data={data} onClose={() => setLogging(false)} onSaved={load} />}
    </div>
  );
}

function ReadingForm({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => any }) {
  const [form, setForm] = useState<Record<string, string>>({ site_id: data.sites[0]?.id || '', log_date: today(), shift: 'Day', crew: '', reading_start: '', reading_end: '', quantity: '', value: '', operating_hours: '', downtime_hours: '', downtime_category: '', downtime_reason: '', grade: '', notes: '', meter_id: '', meter_reading: '' });
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const s = data.sites.find((x: any) => x.id === form.site_id);
  const meters = data.meters.filter((m: any) => !m.site_id || m.site_id === form.site_id);
  const down = num(form.downtime_hours) > 0;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const r: any = await rpc('mfg', 'res_reading_log', { p_data: form });
        toast.success('Reading logged', { detail: `${num(r.quantity).toLocaleString()} ${s?.unit || ''}${r.meter ? ` · meter ${num(r.meter.consumption).toLocaleString()} ${r.meter.unit} ready to bill (${money(r.meter.amount)})` : ''}` });
        await onSaved();
        onClose();
      } catch (err: any) { toast.error('Could not log the reading', { detail: err.message }); }
    });
  };
  return (
    <Modal title="Log reading" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Site<select value={form.site_id} onChange={set('site_id')}>{data.sites.map((x: any) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></label>
          <label>Date<input type="date" required max={today()} value={form.log_date} onChange={set('log_date')} /></label>
        </div>
        <div className="form-grid">
          <label>Shift<select value={form.shift} onChange={set('shift')}>{['Day', 'Night', 'A', 'B', 'C', '24 h'].map((x) => <option key={x}>{x}</option>)}</select></label>
          <label>Crew or supervisor<input value={form.crew} onChange={set('crew')} maxLength={200} /></label>
        </div>
        <div className="form-grid">
          <label>Opening reading<input type="number" step="any" value={form.reading_start} onChange={set('reading_start')} placeholder="Totaliser or meter" /></label>
          <label>Closing reading<input type="number" step="any" value={form.reading_end} onChange={set('reading_end')} /></label>
          <label>Output ({s?.unit || 'unit'})<input type="number" min="0" step="any" value={form.quantity} onChange={set('quantity')} placeholder={form.reading_start && form.reading_end ? String(num(form.reading_end) - num(form.reading_start)) : ''} /></label>
        </div>
        <div className="form-grid">
          <label>Run hours<input type="number" min="0" max="24" step="0.25" value={form.operating_hours} onChange={set('operating_hours')} /></label>
          <label>Downtime hours<input type="number" min="0" max="24" step="0.25" value={form.downtime_hours} onChange={set('downtime_hours')} /></label>
        </div>
        {down && (
          <div className="form-grid">
            <label>Why it was down<select required value={form.downtime_category} onChange={set('downtime_category')}><option value="">Choose</option>{Object.entries(DOWN).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            <label>What happened<input value={form.downtime_reason} onChange={set('downtime_reason')} maxLength={500} placeholder="Separator level controller fault" /></label>
          </div>
        )}
        <div className="form-grid">
          <label>Grade or quality<input value={form.grade} onChange={set('grade')} maxLength={80} placeholder="CaCO3 94%, 1012 BTU" /></label>
          <label>Value (optional)<input type="number" min="0" step="0.01" value={form.value} onChange={set('value')} /></label>
        </div>
        {meters.length > 0 && (
          <div className="form-grid">
            <label>Customer meter<select value={form.meter_id} onChange={set('meter_id')}><option value="">None this shift</option>{meters.map((m: any) => <option key={m.id} value={m.id}>{m.name} ({m.customer})</option>)}</select></label>
            {form.meter_id && <label>Meter reading<input type="number" step="any" required value={form.meter_reading} onChange={set('meter_reading')} placeholder={`Last ${meters.find((m: any) => m.id === form.meter_id)?.last ?? ''}`} /></label>}
          </div>
        )}
        <label>Notes<textarea rows={2} value={form.notes} onChange={set('notes')} /></label>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Log reading'}</button></div>
      </form>
    </Modal>
  );
}
