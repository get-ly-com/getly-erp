import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, withCount, ALERT_STATUS, CHECK_STATUS, CHECK_TYPES, ItemSelect, Lookups, PRIORITY, Status, TRIGGERS, qty, ref, text, useLookups } from '@/components/MfgKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { CompareBars } from '@/components/ui/DataViz';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

export default function ManufacturingQuality() {
  return <AppShell><QualityApp /></AppShell>;
}

const ALERT_COLUMNS = [
  { key: 'new', tone: 'var(--danger)' },
  { key: 'investigating', tone: 'var(--warn)' },
  { key: 'resolved', tone: 'var(--good)' },
  { key: 'closed', tone: 'var(--faint)' }
];

function QualityApp() {
  const canEdit = useAccount()?.canEdit;
  const lookups = useLookups();
  const [summary, setSummary] = useState<any>(null);
  const [points, setPoints] = useState<any[] | null>(null);
  const [checks, setChecks] = useState<any[]>([]);
  const [alerts, setAlerts] = useState<any[]>([]);
  const [orders, setOrders] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'todo' | 'alerts' | 'points' | 'history'>('todo');
  const [recording, setRecording] = useState<any>(null);
  const [pointForm, setPointForm] = useState<any>(null);
  const [alertForm, setAlertForm] = useState<any>(null);
  const [adding, setAdding] = useState(false);
  const [search, setSearch] = useState('');
  const [result, setResult] = useState<'all' | 'pass' | 'fail'>('all');

  const load = async () => {
    try {
      const [sum, p, c, a, o] = await Promise.all([
        rpc('mfg', 'quality_summary', { p_days: 90 }),
        rows('mfg', 'qc_points', (q) => q.order('name')),
        rows('mfg', 'qc_checks', (q) => q.order('created_at', { ascending: false }).limit(300)),
        rows('mfg', 'qc_alerts', (q) => q.order('created_at', { ascending: false })),
        rows('mfg', 'orders', (q) => q.order('created_at', { ascending: false }).limit(200))
      ]);
      setSummary(sum);
      setPoints(p);
      setChecks(c);
      setAlerts(a);
      setOrders(o);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const point = (id: string) => (points || []).find((p) => p.id === id);
  const orderRef = (id: string) => {
    const o = orders.find((row) => row.id === id);
    return o ? ref('MO', o.number) : '';
  };
  const todo = checks.filter((c) => c.status === 'todo');
  const done = checks.filter((c) => c.status !== 'todo');
  const openAlerts = alerts.filter((a) => a.status === 'new' || a.status === 'investigating');
  const rate = summary?.pass_rate;
  const words = search.trim().toLowerCase();
  const matches = (c: any) => !words || `${point(c.point_id)?.name || ''} ${c.item_id ? lookups.itemName(c.item_id) : ''} ${c.order_id ? orderRef(c.order_id) : ''}`.toLowerCase().includes(words);
  const todoShown = todo.filter(matches);
  const doneShown = done.filter((c) => result === 'all' || c.status === result).filter(matches);
  const clear = () => { setSearch(''); setResult('all'); };
  const urgentAlerts = openAlerts.filter((a) => a.priority === 'high' || a.status === 'new');
  const searchBar = (
    <>
      <input type="search" aria-label="Search checks" placeholder="Search by check, product or order" value={search} onChange={(e) => setSearch(e.target.value)} />
      {(search || result !== 'all') && <button type="button" className="ghost small" onClick={clear}>Clear filters</button>}
    </>
  );
  const noMatch = <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word or clear the filters." action={{ label: 'Clear filters', onClick: clear }} /></div>;

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Quality</h1>
          <p className="muted">Set what to check and when, record the results, and follow up anything that fails until it is fixed.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setPointForm({})}><Icon name="plus" size={16} /> New control point</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {summary && (
        <Attention tone="danger" items={urgentAlerts.map((a) => ({
          key: a.id, tag: a.priority === 'high' ? 'High priority' : 'New alert',
          text: <>{ref('QA', a.number)} · {a.title}{a.item_id ? ` · ${lookups.itemName(a.item_id)}` : ''}</>,
          onClick: () => setAlertForm(a), action: 'Open alert'
        }))} />
      )}

      {!summary ? (error ? null : <SkeletonStats count={4} />) : (
        <div className={s.tiles}>
          <div className={`${s.tile} ${rate == null ? '' : rate >= 95 ? s.tileGood : rate >= 85 ? s.tileWarn : s.tileBad}`}>
            <span className={s.tileLabel}><Icon name="check" size={15} /> Pass rate</span>
            <span className={s.tileValue}>{rate == null ? '—' : `${qty(rate)}%`}</span>
            {rate != null && <span className={s.tileNote}>{rate >= 95 ? 'On target (95% or better)' : rate >= 85 ? 'Below the 95% target' : 'Well below the 95% target'}</span>}
            <span className={s.tileNote}>{summary.checks} checks in 90 days</span>
          </div>
          <button type="button" className={`${s.tile} ${summary.todo ? s.tileWarn : ''}`} onClick={() => setTab('todo')}>
            <span className={s.tileLabel}><Icon name="clock" size={15} /> To check</span>
            <span className={s.tileValue}>{summary.todo}</span>
            <span className={s.tileNote}>{summary.todo ? 'Waiting for a result' : 'All caught up'}</span>
          </button>
          <div className={`${s.tile} ${summary.failed ? s.tileBad : ''}`}>
            <span className={s.tileLabel}><Icon name="error" size={15} /> Failed</span>
            <span className={s.tileValue}>{summary.failed}</span>
            <span className={s.tileNote}>{summary.passed} passed</span>
          </div>
          <button type="button" className={`${s.tile} ${summary.open_alerts ? s.tileBad : ''}`} onClick={() => setTab('alerts')}>
            <span className={s.tileLabel}><Icon name="warn" size={15} /> Open alerts</span>
            <span className={s.tileValue}>{summary.open_alerts}</span>
            <span className={s.tileNote}>{summary.open_alerts ? 'Being looked into' : 'Nothing to fix'}</span>
          </button>
        </div>
      )}

      <div className="tabs" role="tablist" style={{ overflowX: 'auto' }}>
        <button role="tab" aria-selected={tab === 'todo'} className={tab === 'todo' ? 'active' : ''} onClick={() => setTab('todo')}>To check {todo.length > 0 && <span className="count-pill">{todo.length}</span>}</button>
        <button role="tab" aria-selected={tab === 'alerts'} className={tab === 'alerts' ? 'active' : ''} onClick={() => setTab('alerts')}>Alerts {openAlerts.length > 0 && <span className="count-pill">{openAlerts.length}</span>}</button>
        <button role="tab" aria-selected={tab === 'points'} className={tab === 'points' ? 'active' : ''} onClick={() => setTab('points')}>Control points</button>
        <button role="tab" aria-selected={tab === 'history'} className={tab === 'history' ? 'active' : ''} onClick={() => setTab('history')}>History</button>
      </div>

      {!points ? (error ? null : <SkeletonTable rows={3} columns={4} />) : tab === 'todo' ? (
        <>
          {canEdit && points.length > 0 && (
            <div className={s.toolbar}><button type="button" onClick={() => setAdding(true)}><Icon name="plus" size={14} /> Add a check</button></div>
          )}
          {todo.length > 0 && <div className={s.toolbar}>{searchBar}<span className={s.toolbarEnd} aria-live="polite">{todoShown.length} to check</span></div>}
          {todo.length === 0 ? (
            <div className="card">
              {points.length === 0
                ? <EmptyState icon="check" title="Nothing to check yet" line="Make a control point first: what to check, on which product, and when. Checks then appear here each time something is made."
                  action={canEdit ? { label: 'New control point', onClick: () => setPointForm({}) } : undefined} />
                : <EmptyState tone="done" icon="check" title="All checks done" line="New checks appear here when something is made or stock arrives." />}
            </div>
          ) : todoShown.length === 0 ? noMatch : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Check</th><th className={s.hideSm}>Product</th><th className={s.hideSm}>From</th><th className={s.hideSm}>Added</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {todoShown.map((c) => {
                    const p = point(c.point_id);
                    return (
                      <tr key={c.id}>
                        <td className="wrap"><div className={s.name}><strong>{p?.name || 'Check'}</strong><span className={s.ref}>QC-{String(c.number).padStart(4, '0')} · {CHECK_TYPES[p?.check_type] || ''}</span></div></td>
                        <td className={`wrap ${s.hideSm}`}>{c.item_id ? lookups.itemName(c.item_id) : <span className="muted">—</span>}</td>
                        <td className={s.hideSm}>{c.order_id ? <Link href={`/dashboard/manufacturing/orders/${c.order_id}`}>{orderRef(c.order_id)}</Link> : <span className="muted">{c.source === 'receipt' ? 'Stock arrived' : 'Added by hand'}</span>}</td>
                        <td className={s.hideSm}>{formatDate(c.created_at)}</td>
                        <td>{canEdit && <div className="row-actions"><button type="button" aria-label={`Record result for ${p?.name || 'check'}`} onClick={() => setRecording(c)}>Record</button></div>}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </>
      ) : tab === 'alerts' ? (
        <>
          {canEdit && <div className={s.toolbar}><button type="button" onClick={() => setAlertForm({})}><Icon name="plus" size={14} /> Raise an alert</button></div>}
          {alerts.length === 0 ? (
            <div className="card"><EmptyState tone="done" icon="check" title="No quality alerts" line="A failed check raises an alert here, so the problem gets a cause and a fix. You can also raise one by hand." /></div>
          ) : (
            <div className={s.board}>
              {ALERT_COLUMNS.map((col) => {
                const list = alerts.filter((a) => a.status === col.key);
                return (
                  <section key={col.key} className={s.column} style={{ ['--tone' as any]: col.tone }} aria-label={ALERT_STATUS[col.key][0]}>
                    <div className={s.columnHead}><span className={s.stagePill}>{ALERT_STATUS[col.key][0]}</span><span className={s.count}>{list.length}</span></div>
                    {list.length === 0 ? <div className={s.empty}>None</div> : list.map((a) => (
                      <article key={a.id} className={s.card}>
                        <span className={s.ref}>{ref('QA', a.number)}{a.priority === 'high' ? ' · High priority' : ''}</span>
                        <button type="button" className={s.cardTitle} onClick={() => setAlertForm(a)}>{a.title}</button>
                        <div className={s.cardMeta}>
                          {a.item_id && <span>{lookups.itemName(a.item_id)}</span>}
                          <span>{formatDate(a.created_at)}</span>
                        </div>
                        {a.root_cause && <span className="muted" style={{ fontSize: 'var(--text-xs)' }}>Cause: {a.root_cause}</span>}
                      </article>
                    ))}
                  </section>
                );
              })}
            </div>
          )}
        </>
      ) : tab === 'points' ? (
        points.length === 0 ? (
          <div className="card"><EmptyState icon="check" title="No control points" line="A control point says what to check: a pass or fail look, a measurement with limits, or a photo."
            action={canEdit ? { label: 'New control point', onClick: () => setPointForm({}) } : undefined} /></div>
        ) : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Control point</th><th className={s.hideSm}>Product</th><th className={s.hideSm}>When</th><th>Type</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {points.map((p) => (
                  <tr key={p.id} className={p.active ? '' : s.inactive}>
                    <td className="wrap"><div className={s.name}><strong>{p.name}</strong>{p.work_centre_id && <span className={s.ref}>At {lookups.centreName(p.work_centre_id)}</span>}</div></td>
                    <td className={`wrap ${s.hideSm}`}>{p.item_id ? lookups.itemName(p.item_id) : <span className="muted">Every product</span>}</td>
                    <td className={`wrap ${s.hideSm}`}>{TRIGGERS[p.trigger_on]}</td>
                    <td>{CHECK_TYPES[p.check_type]}{p.check_type === 'measure' ? ` · ${qty(p.tol_min)}–${qty(p.tol_max)} ${p.unit || ''}` : ''}{!p.active && <> · <span className="badge inactive">Off</span></>}</td>
                    <td>{canEdit && <div className="row-actions"><button type="button" aria-label={`Edit ${p.name}`} onClick={() => setPointForm(p)}>Edit</button></div>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      ) : (
        <>
          {summary?.by_product?.length > 0 && (
            <section className="card" aria-label="Pass rate by product">
              <div className={s.sectionHead}><div><h2>Pass rate by product</h2><p className="muted">Last 90 days. The table below has the counts.</p></div></div>
              <CompareBars rows={summary.by_product.filter((row: any) => row.pass_rate != null).slice(0, 8).map((row: any) => ({
                label: `${row.name}${row.pass_rate < 95 ? ' · below target' : ''}`, pct: Number(row.pass_rate),
                tone: row.pass_rate >= 95 ? 'good' as const : row.pass_rate >= 85 ? 'warn' as const : 'danger' as const
              }))} />
            </section>
          )}
          {summary?.by_product?.length > 0 && (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Product (90 days)</th><th className={`num ${s.hideSm}`}>Checks</th><th className="num">Failed</th><th className="num">Pass rate</th><th className={`num ${s.hideSm}`}>Open alerts</th></tr></thead>
                <tbody>
                  {summary.by_product.map((row: any) => (
                    <tr key={row.item_id}>
                      <td className="wrap">{row.name}</td>
                      <td className={`num ${s.hideSm}`}>{row.checks}</td>
                      <td className="num">{row.failed ? <span className={s.bad}>{row.failed}</span> : 0}</td>
                      <td className="num">{row.pass_rate == null ? '—' : <span className={row.pass_rate >= 95 ? s.good : s.bad}>{qty(row.pass_rate)}%</span>}</td>
                      <td className={`num ${s.hideSm}`}>{row.open_alerts}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {done.length > 0 && (
            <div className={s.toolbar}>
              {searchBar}
              <Segmented label="Result" value={result} onChange={setResult} options={[
                { value: 'all', label: withCount('All', done.length) },
                { value: 'pass', label: withCount('Passed', done.filter((c) => c.status === 'pass').length) },
                { value: 'fail', label: withCount('Failed', done.filter((c) => c.status === 'fail').length) }
              ]} />
            </div>
          )}
          {done.length === 0 ? <div className="card"><EmptyState compact icon="clock" title="No results yet" line="Recorded checks show here." /></div> : doneShown.length === 0 ? noMatch : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Check</th><th>Result</th><th className={s.hideSm}>Reading</th><th className={s.hideSm}>From</th><th>Checked</th></tr></thead>
                <tbody>
                  {doneShown.map((c) => {
                    const p = point(c.point_id);
                    return (
                      <tr key={c.id}>
                        <td className="wrap"><div className={s.name}><strong>{p?.name || 'Check'}</strong><span className={s.ref}>{c.item_id ? lookups.itemName(c.item_id) : ''}</span></div></td>
                        <td><Status map={CHECK_STATUS} value={c.status} /></td>
                        <td className={`wrap ${s.hideSm}`}>{c.measured != null ? `${qty(c.measured)} ${p?.unit || ''}` : c.photo_url ? <a href={c.photo_url} target="_blank" rel="noreferrer noopener">Photo</a> : ''}{c.note ? <span className="muted"> {c.note}</span> : ''}</td>
                        <td className={s.hideSm}>{c.order_id ? <Link href={`/dashboard/manufacturing/orders/${c.order_id}`}>{orderRef(c.order_id)}</Link> : <span className="muted">—</span>}</td>
                        <td>{formatDate(c.checked_at)}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {recording && <RecordCheck check={recording} point={point(recording.point_id)} itemName={recording.item_id ? lookups.itemName(recording.item_id) : ''} onClose={() => setRecording(null)} onSaved={load} />}
      {pointForm && <PointForm lookups={lookups} point={pointForm.id ? pointForm : undefined} onClose={() => setPointForm(null)} onSaved={load} />}
      {alertForm && <AlertForm lookups={lookups} alert={alertForm.id ? alertForm : undefined} onClose={() => setAlertForm(null)} onSaved={load} />}
      {adding && <AddCheck points={points || []} orders={orders} lookups={lookups} onClose={() => setAdding(false)} onSaved={load} />}
    </div>
  );
}

function RecordCheck({ check, point, itemName, onClose, onSaved }: { check: any; point: any; itemName: string; onClose: () => void; onSaved: () => void }) {
  const [result, setResult] = useState('');
  const [measured, setMeasured] = useState('');
  const [note, setNote] = useState('');
  const [photo, setPhoto] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const isMeasure = point?.check_type === 'measure';
  const value = Number(measured);
  const inRange = measured !== '' && value >= Number(point?.tol_min) && value <= Number(point?.tol_max);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const out = await rpc<any>('mfg', 'record_check', {
          p_check: check.id,
          p_data: { result: isMeasure ? undefined : result, measured: isMeasure ? measured : undefined, note: note || null, photo_url: photo || null }
        });
        if (out.status === 'pass') toast.success('Check passed', { detail: point?.name });
        else toast.error('Check failed', { detail: 'A quality alert was raised so it gets fixed' });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={point?.name || 'Record check'} onClose={onClose}>
      <form onSubmit={submit}>
        {itemName && <p className="muted" style={{ marginTop: 0 }}>{itemName}</p>}
        {point?.instructions && <p>{point.instructions}</p>}
        <div className="form-grid">
          {isMeasure ? (
            <label style={{ gridColumn: '1 / -1' }}>Reading{point.unit ? ` (${point.unit})` : ''}
              <input type="number" required step="any" inputMode="decimal" autoFocus value={measured} onChange={(e) => setMeasured(e.target.value)} />
              <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>
                Allowed {qty(point.tol_min)} to {qty(point.tol_max)}{point.target != null ? `, aiming for ${qty(point.target)}` : ''}.
                {measured !== '' && <> {inRange ? <span className={s.good}>Within limits</span> : <span className={s.bad}>Outside limits</span>}</>}
              </span>
            </label>
          ) : (
            <div className={s.choice} style={{ gridColumn: '1 / -1' }} role="group" aria-label="Result">
              <button type="button" className="pass" aria-pressed={result === 'pass'} onClick={() => setResult('pass')}><Icon name="check" size={16} /> Pass</button>
              <button type="button" className="fail" aria-pressed={result === 'fail'} onClick={() => setResult('fail')}><Icon name="x" size={16} /> Fail</button>
            </div>
          )}
          {point?.check_type === 'photo' && <label style={{ gridColumn: '1 / -1' }}>Photo link<input type="url" placeholder="https://" maxLength={1000} value={photo} onChange={(e) => setPhoto(e.target.value)} /></label>}
          <label style={{ gridColumn: '1 / -1' }}>Note<textarea rows={2} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy || (!isMeasure && !result)} aria-busy={busy || undefined} className="primary">Save result</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function PointForm({ lookups, point, onClose, onSaved }: { lookups: Lookups; point?: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: text(point?.name), item_id: text(point?.item_id), work_centre_id: text(point?.work_centre_id),
    trigger_on: point?.trigger_on || 'production', check_type: point?.check_type || 'pass_fail', instructions: text(point?.instructions),
    target: text(point?.target), tol_min: text(point?.tol_min), tol_max: text(point?.tol_max), unit: text(point?.unit), active: point ? !!point.active : true
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'save_qc_point', {
          p_id: point?.id || null,
          p_data: { ...form, item_id: form.item_id || null, work_centre_id: form.work_centre_id || null, ...(point ? {} : { active: undefined }) }
        });
        toast.success(point ? 'Control point saved' : 'Control point added', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={point ? 'Edit control point' : 'New control point'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>What to check<input required maxLength={120} placeholder="e.g. Bag weight" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <ItemSelect items={lookups.items} value={form.item_id} onChange={(id) => set('item_id', id)} label="Product" blank="Every product" />
          <label>When
            <select value={form.trigger_on} onChange={(e) => set('trigger_on', e.target.value)}>
              {Object.entries(TRIGGERS).map(([key, label]) => <option key={key} value={key}>{label}</option>)}
            </select>
          </label>
          {form.trigger_on === 'production' && (
            <label>Only at
              <select value={form.work_centre_id} onChange={(e) => set('work_centre_id', e.target.value)}>
                <option value="">Any work centre</option>
                {lookups.centres.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </label>
          )}
          <label>Type
            <select value={form.check_type} onChange={(e) => set('check_type', e.target.value)}>
              {Object.entries(CHECK_TYPES).map(([key, label]) => <option key={key} value={key}>{label}</option>)}
            </select>
          </label>
          {form.check_type === 'measure' && (
            <>
              <label>Lowest allowed<input type="number" required step="any" inputMode="decimal" value={form.tol_min} onChange={(e) => set('tol_min', e.target.value)} /></label>
              <label>Highest allowed<input type="number" required step="any" inputMode="decimal" value={form.tol_max} onChange={(e) => set('tol_max', e.target.value)} /></label>
              <label>Target<input type="number" step="any" inputMode="decimal" placeholder="Middle of the range" value={form.target} onChange={(e) => set('target', e.target.value)} /></label>
              <label>Unit<input maxLength={20} placeholder="g, mm, °C" value={form.unit} onChange={(e) => set('unit', e.target.value)} /></label>
            </>
          )}
          <label style={{ gridColumn: '1 / -1' }}>How to check<textarea rows={3} maxLength={2000} value={form.instructions} onChange={(e) => set('instructions', e.target.value)} /></label>
          {point && (
            <label className={s.check} style={{ gridColumn: '1 / -1' }}>
              <input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> On (new checks are added automatically)
            </label>
          )}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{point ? 'Save' : 'Add control point'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function AlertForm({ lookups, alert, onClose, onSaved }: { lookups: Lookups; alert?: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    title: text(alert?.title), item_id: text(alert?.item_id), priority: alert?.priority || 'normal', status: alert?.status || 'new',
    description: text(alert?.description), root_cause: text(alert?.root_cause), corrective_action: text(alert?.corrective_action)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();
  const closing = form.status === 'resolved' || form.status === 'closed';

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'save_alert', { p_id: alert?.id || null, p_data: { ...form, item_id: form.item_id || null } });
        toast.success(alert ? 'Alert saved' : 'Alert raised', { detail: form.title });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={alert ? `${ref('QA', alert.number)} quality alert` : 'Raise a quality alert'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Problem<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <ItemSelect items={lookups.items} value={form.item_id} onChange={(id) => set('item_id', id)} label="Product" blank="Not about one product" />
          <label>Priority
            <select value={form.priority} onChange={(e) => set('priority', e.target.value)}>
              {Object.entries(PRIORITY).map(([key, label]) => <option key={key} value={key}>{label}</option>)}
            </select>
          </label>
          <label>Status
            <select value={form.status} onChange={(e) => set('status', e.target.value)}>
              {Object.entries(ALERT_STATUS).map(([key, [label]]) => <option key={key} value={key}>{label}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>What happened<textarea rows={2} maxLength={4000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Root cause<textarea rows={2} maxLength={4000} value={form.root_cause} onChange={(e) => set('root_cause', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>What was done to fix it{closing ? ' (needed to resolve)' : ''}
            <textarea rows={2} maxLength={4000} required={closing} value={form.corrective_action} onChange={(e) => set('corrective_action', e.target.value)} />
          </label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{alert ? 'Save' : 'Raise alert'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function AddCheck({ points, orders, lookups, onClose, onSaved }: { points: any[]; orders: any[]; lookups: Lookups; onClose: () => void; onSaved: () => void }) {
  const [pointId, setPointId] = useState(points.find((p) => p.active)?.id || '');
  const [orderId, setOrderId] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const open = orders.filter((o) => ['confirmed', 'in_progress', 'done'].includes(o.status)).slice(0, 50);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'add_check', { p_point: pointId, p_item: null, p_order: orderId || null });
        toast.success('Check added', { detail: 'It is waiting under To check' });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Add a check" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Control point
            <select required value={pointId} onChange={(e) => setPointId(e.target.value)}>
              <option value="">Choose</option>
              {points.filter((p) => p.active).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>For an order
            <select value={orderId} onChange={(e) => setOrderId(e.target.value)}>
              <option value="">No order</option>
              {open.map((o) => <option key={o.id} value={o.id}>{ref('MO', o.number)} · {lookups.itemName(o.item_id)}</option>)}
            </select>
          </label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy || !pointId} aria-busy={busy || undefined} className="primary">Add check</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
