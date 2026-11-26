import { plainError } from '../../../lib/plainError';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AnalyticsNav, { Attention } from '@/components/AnalyticsNav';
import Segmented from '@/components/ui/Segmented';
import a from '@/styles/analytics.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/dashboards.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Alerts() {
  return <AppShell><AlertsApp /></AppShell>;
}

type Person = { user_id: string; name: string; email: string; role: string };
type Measure = { key: string; label: string; unit: string; period: string; higher_is_better: boolean | null; description: string; in_pack: boolean };
type TileOption = { id: string; title: string; dashboard: string; kind: string };
type Metric = { label: string; unit: string; period: string | null; dashboard?: string; missing: boolean };
type Rule = {
  id: string; name: string; metric_kind: 'kpi' | 'tile'; measure: string | null; tile_id: string | null; metric: Metric;
  period: string; comparison: 'below' | 'above' | 'change'; threshold: number; change_direction: 'any' | 'up' | 'down';
  baseline_period: 'day' | 'week' | 'month'; frequency: 'hourly' | 'daily'; check_time: string; timezone: string;
  recipients: string[]; recipient_names: string[]; channels: ('bell' | 'email')[]; quiet_hours: number; active: boolean;
  next_check_at: string | null; last_checked_at: string | null; last_status: string | null; last_fired_at: string | null;
  last_value: number | null; value_hidden: boolean; quiet_until: string | null; created_by_name: string; can_edit: boolean;
};
type Data = { can_create: boolean; email_ready: boolean; rules: Rule[]; hidden_rules: number; team: Person[]; measures: Measure[]; tiles: TileOption[] };
type Recipient = { user_id: string; name?: string; outcome: 'sent' | 'skipped' | 'would_get' | 'can_see'; reason?: string };
type Event = {
  id: string; rule_id: string; rule_name: string; checked_at: string; status: string; manual: boolean; notified: number;
  detail: string | null; checked_by: string | null; value: number | null; baseline: number | null; value_hidden: boolean; unit: string | null;
  recipients: Recipient[];
};
type TestResult = { status: string; value: number | null; baseline: number | null; change_pct: number | null; unit: string; currency: string | null; detail: string | null; recipients: Recipient[] };

const STATUS: Record<string, { label: string; test: string; badge: string }> = {
  fired: { label: 'Alert sent', test: 'Would alert', badge: 'overdue' },
  quiet: { label: 'Past the line, quiet', test: 'Past the line, but quiet', badge: 'pending' },
  ok: { label: 'Fine', test: 'Fine, no alert', badge: 'paid' },
  no_value: { label: 'No number', test: 'No number', badge: '' },
  no_baseline: { label: 'Waiting to compare', test: 'Nothing to compare with yet', badge: '' },
  error: { label: 'Couldn’t check', test: 'Couldn’t check', badge: 'overdue' }
};
const TILE_PERIODS = [
  { id: 'saved', name: 'As saved on the tile' },
  { id: 'month', name: 'This month' },
  { id: 'last_month', name: 'Last month' },
  { id: 'quarter', name: 'This quarter' },
  { id: 'year', name: 'This year' },
  { id: '12', name: 'Last 12 months' }
];
const OUTCOME: Record<Recipient['outcome'], string> = { sent: 'Told', skipped: 'Skipped', would_get: 'Would be told', can_see: 'Can see it' };

const when = (iso: string | null) => (iso ? new Date(iso).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' }) : '—');
const fmt = (v: number | null | undefined, unit?: string | null) => {
  if (v === null || v === undefined || Number.isNaN(Number(v))) return '—';
  const n = Number(v);
  if (unit === 'percent') return `${n.toLocaleString(undefined, { maximumFractionDigits: 1 })}%`;
  if (unit === 'money') return n.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  if (unit === 'days' || unit === 'hours' || unit === 'minutes') return `${n.toLocaleString(undefined, { maximumFractionDigits: 1 })} ${unit}`;
  return n.toLocaleString(undefined, { maximumFractionDigits: 2 });
};
const condition = (x: Pick<Rule, 'comparison' | 'threshold' | 'change_direction' | 'baseline_period'>, unit?: string) => {
  if (x.comparison === 'below') return `Below ${fmt(x.threshold, unit)}`;
  if (x.comparison === 'above') return `Above ${fmt(x.threshold, unit)}`;
  const dir = x.change_direction === 'up' ? 'Up' : x.change_direction === 'down' ? 'Down' : 'Changes';
  return `${dir} ${x.threshold}% or more on a ${x.baseline_period} ago`;
};
const cadence = (x: Rule) => (x.frequency === 'hourly' ? 'Every hour' : `Every day at ${x.check_time} (${x.timezone})`);

function AlertsApp() {
  const router = useRouter();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Rule | 'new' | null>(null);
  const [history, setHistory] = useState<Event[] | null>(null);
  const [historyError, setHistoryError] = useState('');
  const [testing, setTesting] = useState('');
  const [tested, setTested] = useState<{ rule: Rule; result: TestResult } | null>(null);
  const [view, setView] = useState<'all' | 'firing' | 'paused'>('all');
  const focus = typeof router.query.rule === 'string' ? router.query.rule : '';

  const load = useCallback(() => {
    rpc<Data>('analytics', 'list_alerts').then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
    rpc<Event[]>('analytics', 'alert_history', { p_rule: null, p_limit: 100 }).then((h) => { setHistory(h); setHistoryError(''); }).catch((err) => setHistoryError(err.message));
  }, []);
  useEffect(() => { load(); }, [load]);

  const test = async (x: Rule) => {
    setTesting(x.id);
    try {
      const result = await rpc<TestResult>('analytics', 'test_alert', { p_rule: x.id });
      setTested({ rule: x, result });
      load();
    } catch (err: any) {
      toast.error('Couldn’t test', { detail: err.message });
    } finally {
      setTesting('');
    }
  };

  const remove = async (x: Rule) => {
    if (!(await confirmDialog(`Delete the alert "${x.name}"? Its history goes too.`))) return;
    try {
      await rpc('analytics', 'delete_alert', { p_rule: x.id });
      toast.success('Alert deleted');
      load();
    } catch (err: any) {
      setError(err.message);
    }
  };

  const all = data?.rules || [];
  const firing = all.filter((x) => x.active && (x.last_status === 'fired' || x.last_status === 'quiet'));
  const broken = all.filter((x) => x.active && (x.last_status === 'error' || x.metric.missing));
  const paused = all.filter((x) => !x.active);
  const rows = view === 'firing' ? firing : view === 'paused' ? paused : all;
  const ordered = focus ? [...rows].sort((p, q) => (p.id === focus ? -1 : q.id === focus ? 1 : 0)) : rows;
  const unitOf = (x: Rule) => x.metric.unit;

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <p className="muted small"><Link href="/dashboard/analytics/dashboards">Dashboards</Link> · <Link href="/dashboard/analytics/schedules">Scheduled emails</Link></p>
          <h1>Alerts</h1>
          {all.length ? (
            <p className={a.headline}>
              <span>{all.length - paused.length} of {all.length} watching</span>
              <strong>{firing.length ? `${firing.length} past the line` : 'All inside the lines'}</strong>
              <span>Checked hourly or daily. Each person only hears about numbers they are allowed to see.</span>
            </p>
          ) : <p className="muted">Get told on the bell or by email when a number crosses a line, like margin below 30% or overdue invoices above 10,000.</p>}
        </div>
        <div className="row-actions">
          {data?.can_create && <button className="primary" onClick={() => setEditing('new')}>New alert</button>}
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {data && !data.email_ready && <p className="notice" role="status" aria-live="polite">Email sending isn’t switched on for Get-ly yet, so alerts show on the bell only until it is.</p>}
      {data && data.hidden_rules > 0 && <p className="muted small">{data.hidden_rules} {data.hidden_rules === 1 ? 'alert watches a number' : 'alerts watch numbers'} you can’t see, so {data.hidden_rules === 1 ? 'it isn’t' : 'they aren’t'} listed.</p>}

      {all.length > 0 && (
        <Attention clear="Every alert checked fine last time." items={broken.map((x) => ({
          key: x.id, tone: 'danger', flag: x.metric.missing ? 'Metric gone' : 'Couldn’t check',
          text: <>{x.name}{x.metric.missing ? `: ${x.metric.label.toLowerCase()}` : `, ${when(x.last_checked_at)}`}</>,
          action: x.can_edit ? <button type="button" className="link" onClick={() => setEditing(x)}>Fix it</button> : undefined
        }))} />
      )}
      {all.length > 0 && (
        <Segmented label="Show alerts" value={view} onChange={setView} options={[
          { value: 'all', label: `All ${all.length}` },
          { value: 'firing', label: `Past the line ${firing.length}` },
          { value: 'paused', label: `Paused ${paused.length}` }
        ]} />
      )}
      <p className="sr-only" role="status" aria-live="polite">{testing ? 'Checking…' : ''}</p>

      {!data ? (error ? null : <div aria-busy="true" aria-label="Loading alerts"><SkeletonTable rows={3} columns={5} /></div>) : all.length > 0 && rows.length === 0 ? (
        <div className="card"><EmptyState compact tone={view === 'firing' ? 'done' : 'plain'} icon="inbox" title={view === 'firing' ? 'Nothing past the line' : 'Nothing paused'} line="No alerts match this filter." action={{ label: 'Clear filter', onClick: () => setView('all') }} /></div>
      ) : all.length === 0 ? (
        <div className="card">
          <EmptyState icon="analytics" title="No alerts yet"
            line={data.can_create ? 'Pick a number, the line it shouldn’t cross, and who to tell.' : 'Alerts your team sets up will show here.'}
            action={data.can_create ? { label: 'New alert', onClick: () => setEditing('new') } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Alert</th><th className={a.hideSm}>When</th><th className="num">Last number</th><th>Last check</th><th className={a.hideSm}>Tells</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {ordered.map((x) => {
                const st = x.last_status ? STATUS[x.last_status] : null;
                return (
                  <tr key={x.id} style={x.id === focus ? { background: 'var(--surface-2)' } : undefined}>
                    <td className="wrap">
                      <strong>{x.name}</strong>{!x.active && <> <span className="badge">Paused</span></>}
                      <div className="muted small">{x.metric.label}{x.metric.dashboard ? ` on ${x.metric.dashboard}` : ''}{x.metric.period ? ` · ${x.metric.period}` : ''}</div>
                      <div className="small">{condition(x, unitOf(x))}</div>
                    </td>
                    <td className={`wrap ${a.hideSm}`}>{cadence(x)}<div className="muted small">Quiet for {x.quiet_hours} h after it fires</div></td>
                    <td className="num">{x.value_hidden ? <span className="muted small">Hidden</span> : fmt(x.last_value, unitOf(x))}</td>
                    <td className="wrap">
                      {st ? <span className={`badge ${st.badge}`}>{st.label}</span> : <span className="muted">Not yet</span>}
                      <div className="muted small">{x.last_checked_at ? when(x.last_checked_at) : x.active ? `First check ${when(x.next_check_at)}` : ''}</div>
                      {x.quiet_until && <div className="muted small">Quiet until {when(x.quiet_until)}</div>}
                    </td>
                    <td className={`wrap ${a.hideSm}`}>{x.recipient_names.join(', ')}<div className="muted small">{x.channels.map((c) => (c === 'bell' ? 'Bell' : 'Email')).join(' and ')}</div></td>
                    <td>
                      <div className="row-actions">
                        {x.can_edit && <button className="small ghost" disabled={testing === x.id} onClick={() => test(x)} aria-label={`Test ${x.name} now`}>{testing === x.id ? 'Checking…' : 'Test now'}</button>}
                        {x.can_edit && <button className="small ghost" onClick={() => setEditing(x)} aria-label={`Edit ${x.name}`}>Edit</button>}
                        {x.can_edit && <button className="small ghost danger" onClick={() => remove(x)} aria-label={`Delete ${x.name}`}>Delete</button>}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {data && all.length > 0 && <History events={history} error={historyError} onRetry={load} />}

      {editing && data && <AlertForm data={data} rule={editing === 'new' ? null : editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
      {tested && <TestOutcome rule={tested.rule} result={tested.result} onClose={() => setTested(null)} />}
    </div>
  );
}

function History({ events, error, onRetry }: { events: Event[] | null; error: string; onRetry: () => void }) {
  const [onlyFired, setOnlyFired] = useState(true);
  const shown = (events || []).filter((e) => !onlyFired || e.status === 'fired' || e.status === 'error');
  return (
    <section className="stack">
      <div className="page-head">
        <h2>History</h2>
        <label className="check"><input type="checkbox" checked={onlyFired} onChange={(e) => setOnlyFired(e.target.checked)} /> Only alerts and problems</label>
      </div>
      {error && <ErrorNotice message={error} onRetry={onRetry} />}
      {!events ? (error ? null : <SkeletonTable rows={3} columns={4} />) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="inbox" title={onlyFired ? 'No alerts yet' : 'No checks yet'} line={onlyFired ? 'Untick the box to see every check.' : 'Checks show here once they run.'} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>When</th><th>Alert</th><th>What happened</th><th className="num">Number</th><th className={a.hideSm}>People</th></tr></thead>
            <tbody>
              {shown.map((e) => {
                const st = STATUS[e.status];
                return (
                  <tr key={e.id}>
                    <td>{when(e.checked_at)}{e.manual && <div className="muted small">Test by {e.checked_by || 'someone'}</div>}</td>
                    <td className="wrap">{e.rule_name}</td>
                    <td className="wrap">
                      <span className={`badge ${st?.badge || ''}`}>{e.manual ? st?.test : st?.label || e.status}</span>
                      {e.detail && <div className="muted small">{plainError(e.detail)}</div>}
                    </td>
                    <td className="num">{e.value_hidden ? <span className="muted small">Hidden</span> : fmt(e.value, e.unit)}{e.baseline !== null && !e.value_hidden && <div className="muted small">was {fmt(e.baseline, e.unit)}</div>}</td>
                    <td className={`wrap ${a.hideSm}`}>
                      {e.recipients.length === 0 ? '—' : e.recipients.map((r) => (
                        <div key={r.user_id} className="small">{r.name}: {OUTCOME[r.outcome] || r.outcome}{r.reason ? <span className="muted"> ({r.reason.toLowerCase()})</span> : null}</div>
                      ))}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}

function TestOutcome({ rule, result, onClose }: { rule: Rule; result: TestResult; onClose: () => void }) {
  const st = STATUS[result.status];
  return (
    <Modal title={`Test of ${rule.name}`} onClose={onClose}>
      <div className="stack">
        <p><span className={`badge ${st?.badge || ''}`}>{st?.test || result.status}</span></p>
        <p className={a.headline}>
          <span>{rule.metric.label}</span>
          <strong>{fmt(result.value, result.unit)}</strong>
          <span>{condition(rule, result.unit)}{result.baseline !== null ? ` · a ${rule.baseline_period} ago it was ${fmt(result.baseline, result.unit)}` : ''}</span>
        </p>
        {result.detail && <p className="muted">{plainError(result.detail)}</p>}
        {result.recipients.length > 0 && (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Person</th><th>Gets it?</th></tr></thead>
              <tbody>
                {result.recipients.map((r) => (
                  <tr key={r.user_id}><td>{r.name}</td><td className="wrap">{OUTCOME[r.outcome]}{r.reason && <div className="muted small">{r.reason}</div>}</td></tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <p className="muted small">A test checks the number as you and shows who would be told. Nobody is notified and the quiet period doesn’t start.</p>
      </div>
      <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
    </Modal>
  );
}

function AlertForm({ data, rule, onClose, onSaved }: { data: Data; rule: Rule | null; onClose: () => void; onSaved: () => void }) {
  const zone = (() => { try { return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'; } catch { return 'UTC'; } })();
  const firstMeasure = data.measures.find((m) => m.in_pack) || data.measures[0];
  const [form, setForm] = useState({
    name: rule?.name || '',
    metric_kind: (rule?.metric_kind || (data.measures.length ? 'kpi' : 'tile')) as 'kpi' | 'tile',
    measure: rule?.measure || firstMeasure?.key || '',
    tile_id: rule?.tile_id || data.tiles[0]?.id || '',
    period: rule?.period || 'saved',
    comparison: (rule?.comparison || 'below') as Rule['comparison'],
    threshold: rule ? String(rule.threshold) : '',
    change_direction: (rule?.change_direction || 'any') as Rule['change_direction'],
    baseline_period: (rule?.baseline_period || 'week') as Rule['baseline_period'],
    frequency: (rule?.frequency || 'daily') as Rule['frequency'],
    check_time: rule?.check_time || '08:00',
    timezone: rule?.timezone || zone,
    quiet_hours: rule?.quiet_hours ?? 24,
    active: rule?.active ?? true,
    channels: new Set<string>(rule?.channels || ['bell']),
    recipients: new Set<string>(rule?.recipients || [])
  });
  const [search, setSearch] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (change: Partial<typeof form>) => setForm({ ...form, ...change });
  const toggle = (key: 'channels' | 'recipients', id: string) => {
    const next = new Set(form[key]);
    if (next.has(id)) next.delete(id); else next.add(id);
    set({ [key]: next } as Partial<typeof form>);
  };

  const measure = data.measures.find((m) => m.key === form.measure);
  const unit = form.metric_kind === 'kpi' ? measure?.unit : undefined;
  const found = useMemo(() => {
    const q = search.trim().toLowerCase();
    return data.measures.filter((m) => !q || m.label.toLowerCase().includes(q) || m.description.toLowerCase().includes(q) || m.key === form.measure).slice(0, 80);
  }, [data.measures, search, form.measure]);
  const pack = found.filter((m) => m.in_pack);
  const other = found.filter((m) => !m.in_pack);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('analytics', 'save_alert', {
          p_id: rule?.id || null,
          p_data: { ...form, threshold: Number(form.threshold), channels: Array.from(form.channels), recipients: Array.from(form.recipients) }
        });
        toast.success(rule ? 'Alert saved' : 'Alert set up', { detail: `"${form.name.trim()}" is checked ${form.frequency === 'hourly' ? 'every hour' : 'every day'}.` });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const nothing = form.metric_kind === 'kpi' ? !form.measure : !form.tile_id;
  return (
    <Modal title={rule ? 'Edit alert' : 'New alert'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required autoFocus maxLength={80} value={form.name} placeholder="Like Margin is slipping" onChange={(e) => set({ name: e.target.value })} /></label>
          <label>Watch
            <select value={form.metric_kind} onChange={(e) => set({ metric_kind: e.target.value as 'kpi' | 'tile' })}>
              <option value="kpi">A business measure</option>
              <option value="tile">A dashboard tile</option>
            </select>
          </label>
          {form.metric_kind === 'kpi' ? (
            <>
              <label>Find a measure<input type="search" value={search} placeholder="Like margin or overdue" onChange={(e) => setSearch(e.target.value)} /></label>
              <label>Measure
                <select value={form.measure} onChange={(e) => set({ measure: e.target.value })}>
                  {pack.length > 0 && <optgroup label="Your industry">{pack.map((m) => <option key={m.key} value={m.key}>{m.label}</option>)}</optgroup>}
                  {other.length > 0 && <optgroup label={pack.length ? 'Everything else' : 'Measures'}>{other.map((m) => <option key={m.key} value={m.key}>{m.label}</option>)}</optgroup>}
                </select>
              </label>
            </>
          ) : (
            <>
              <label>Tile
                <select value={form.tile_id} onChange={(e) => set({ tile_id: e.target.value })} disabled={!data.tiles.length}>
                  {data.tiles.length === 0 && <option value="">No dashboard tiles yet</option>}
                  {data.tiles.map((t) => <option key={t.id} value={t.id}>{t.title} ({t.dashboard})</option>)}
                </select>
              </label>
              <label>Numbers for
                <select value={form.period} onChange={(e) => set({ period: e.target.value })}>
                  {TILE_PERIODS.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
                </select>
              </label>
            </>
          )}
        </div>
        {form.metric_kind === 'kpi' && measure && <p className="muted small">{measure.description} Covers: {measure.period.toLowerCase()}.</p>}
        <div className="form-grid">
          <label>Tell me when it is
            <select value={form.comparison} onChange={(e) => set({ comparison: e.target.value as Rule['comparison'] })}>
              <option value="below">Below</option>
              <option value="above">Above</option>
              <option value="change">Changing by a percentage</option>
            </select>
          </label>
          {form.comparison === 'change' ? (
            <>
              <label>Change of at least (%)<input type="number" required min={0.1} step="any" value={form.threshold} onChange={(e) => set({ threshold: e.target.value })} /></label>
              <label>Which way
                <select value={form.change_direction} onChange={(e) => set({ change_direction: e.target.value as Rule['change_direction'] })}>
                  <option value="any">Up or down</option><option value="up">Up</option><option value="down">Down</option>
                </select>
              </label>
              <label>Compared with
                <select value={form.baseline_period} onChange={(e) => set({ baseline_period: e.target.value as Rule['baseline_period'] })}>
                  <option value="day">A day ago</option><option value="week">A week ago</option><option value="month">A month ago</option>
                </select>
              </label>
            </>
          ) : (
            <label>Line{unit === 'percent' ? ' (%)' : unit === 'money' ? ' (amount)' : ''}<input type="number" required step="any" value={form.threshold} placeholder={unit === 'percent' ? 'Like 30' : ''} onChange={(e) => set({ threshold: e.target.value })} /></label>
          )}
          <label>Check
            <select value={form.frequency} onChange={(e) => set({ frequency: e.target.value as Rule['frequency'] })}>
              <option value="daily">Every day</option><option value="hourly">Every hour</option>
            </select>
          </label>
          {form.frequency === 'daily' && <label>At<input type="time" required value={form.check_time} onChange={(e) => set({ check_time: e.target.value })} /></label>}
          {form.frequency === 'daily' && <label>Time zone<input required value={form.timezone} onChange={(e) => set({ timezone: e.target.value })} placeholder="Like Europe/London" /></label>}
          <label>Then stay quiet for (hours)<input type="number" required min={1} max={720} value={form.quiet_hours} onChange={(e) => set({ quiet_hours: Number(e.target.value) })} /></label>
        </div>
        {form.comparison === 'change' && <p className="muted small">The first alert can come once there is a reading from a {form.baseline_period} ago to compare with.</p>}
        <fieldset style={{ border: 0, padding: 0, margin: '12px 0 0' }}>
          <legend className="small">Tell them by</legend>
          <label className="check"><input type="checkbox" checked={form.channels.has('bell')} onChange={() => toggle('channels', 'bell')} /> The bell in Get-ly</label>
          <label className="check"><input type="checkbox" checked={form.channels.has('email')} onChange={() => toggle('channels', 'email')} /> Email</label>
        </fieldset>
        <fieldset style={{ border: 0, padding: 0, margin: '12px 0 0' }}>
          <legend className="small">Tell</legend>
          <div className={s.people}>
            {data.team.map((p) => (
              <label key={p.user_id} className="check">
                <input type="checkbox" checked={form.recipients.has(p.user_id)} onChange={() => toggle('recipients', p.user_id)} />
                {p.name}{p.email && p.email !== p.name ? <span className="muted small"> · {p.email}</span> : null}
              </label>
            ))}
          </div>
          <p className="muted small">Only people who can see this number can get alerts about it. If someone loses access later, they are skipped and the history says why.</p>
        </fieldset>
        {rule && <label className="check"><input type="checkbox" checked={form.active} onChange={(e) => set({ active: e.target.checked })} /> Keep checking (untick to pause)</label>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || nothing || form.channels.size === 0 || form.recipients.size === 0}>{busy ? 'Saving…' : 'Save alert'}</button>
        </div>
      </form>
    </Modal>
  );
}
