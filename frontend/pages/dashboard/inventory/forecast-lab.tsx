import Link from 'next/link';
import { FormEvent, useState } from 'react';
import { DrawerSection, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { SearchBox } from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { call, monthName, ops, qty, useProcure } from '@/components/OpsKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/inventory.module.css';

const METHOD: Record<string, string> = {
  naive: 'Last month',
  moving_avg: 'Moving average',
  smoothing: 'Smoothing',
  trend: 'Trend',
  seasonal: 'Seasonal trend'
};
const METHOD_LINE: Record<string, string> = {
  naive: 'Next month sells what last month sold.',
  moving_avg: 'The average of the last three months.',
  smoothing: 'A running average where recent months count more (30% weight on the newest month).',
  trend: 'A running average plus the direction sales are heading (Holt).',
  seasonal: 'Level, direction and the same month last year, so busy and quiet months repeat (Holt-Winters). Needs two years.'
};
const BIAS: Record<string, { label: string; cls: string }> = {
  high: { label: 'Forecasts too high', cls: 'badge overdue' },
  low: { label: 'Forecasts too low', cls: 'badge overdue' },
  ok: { label: 'Balanced', cls: 'badge paid' },
  unknown: { label: 'Not enough sales', cls: 'badge inactive' }
};

export default function ForecastLab() {
  return <AppShell><Lab /></AppShell>;
}

function Lab() {
  const { data, error, reload } = useProcure<any>('df_overview');
  const [view, setView] = useState<'items' | 'alerts' | 'bias' | 'saved' | 'scenarios'>('items');
  const [search, setSearch] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [scenarioOpen, setScenarioOpen] = useState(false);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const { busy, run } = useSubmit();
  const items: any[] = data?.items || [];
  const months: string[] = data?.months || [];
  const q = search.trim().toLowerCase();
  const alerts = items.filter((i) => i.alert);
  const biased = items.filter((i) => i.bias === 'high' || i.bias === 'low');
  const list = (view === 'alerts' ? alerts : view === 'bias' ? biased : items)
    .filter((i) => !q || `${i.name} ${i.sku || ''}`.toLowerCase().includes(q));
  const open = items.find((i) => i.item_id === openId);

  const snapshot = () => run(async () => {
    try {
      const r = await call('df_save_snapshot');
      toast.success(`Saved ${r.saved} forecasts for ${monthName(r.month)}`, { detail: 'Once the month ends they are checked against real sales.' });
      reload();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  const removeScenario = (id: string) => run(async () => {
    try {
      await call('df_delete_scenario', { p_id: id });
      reload();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  const baseline = (item: any, n: number) => (item?.forecast || []).slice(0, n).reduce((s: number, v: number) => s + Number(v || 0), 0);

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Forecast lab" line="Five forecasting methods tried on every item. The one that would have been closest recently is picked, with the reason.">
        <button type="button" onClick={() => setSettingsOpen(true)}>Alert levels</button>
        <button type="button" onClick={snapshot} disabled={busy}>Save next month&apos;s forecast</button>
        <Link className="button primary" href="/dashboard/inventory/sop">Monthly plan review</Link>
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load the forecast lab" message={error} onRetry={reload} />

      {data && (
        <div className={styles.statRow}>
          <Stat label="Items forecast" value={items.filter((i) => i.best).length} note={`of ${items.length} items`} />
          <Stat label="Demand alerts" value={alerts.length} tone={alerts.length ? 'warn' : 'good'} note={`Selling ${data.settings.alert_pct}%+ off forecast`} />
          <Stat label="Biased forecasts" value={biased.length} tone={biased.length ? 'warn' : 'good'} note={`Off by ${data.settings.bias_pct}%+ one way`} />
          <Stat label="Scenarios" value={(data.scenarios || []).length} />
        </div>
      )}

      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search items" placeholder="Name or SKU" />
        <Segmented label="Show" value={view} onChange={setView} options={[
          { value: 'items', label: 'All items' },
          { value: 'alerts', label: `Alerts ${alerts.length}` },
          { value: 'bias', label: `Bias ${biased.length}` },
          { value: 'saved', label: 'Saved vs actual' },
          { value: 'scenarios', label: 'Scenarios' }
        ]} />
      </div>

      {!data ? <SkeletonTable rows={6} columns={6} /> : view === 'saved' ? <Saved rows={data.saved || []} />
        : view === 'scenarios' ? (
          <div className="card">
            <div className="form-actions"><button className="primary" type="button" onClick={() => setScenarioOpen(true)}>New scenario</button></div>
            {(data.scenarios || []).length === 0 ? <EmptyState compact icon="chart" title="No scenarios yet" line="Try 'What if a promotion lifts sales 20% for 2 months?'" /> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Scenario</th><th>Applies to</th><th className="num">Change</th><th className="num">Months</th><th className="num">Normal forecast</th><th className="num">With scenario</th><th /></tr></thead>
                <tbody>{data.scenarios.map((sc: any) => {
                  const scope = sc.item_id ? items.filter((i) => i.item_id === sc.item_id) : items;
                  const base = scope.reduce((s, i) => s + baseline(i, sc.months), 0);
                  return (
                    <tr key={sc.id}>
                      <td className="wrap"><span className={ops.title}>{sc.name}</span>{sc.note && <span className={ops.sub}>{sc.note}</span>}</td>
                      <td>{sc.item_name || 'All items'}</td>
                      <td className="num">{Number(sc.change_pct) > 0 ? '+' : ''}{qty(sc.change_pct)}%</td>
                      <td className="num">{sc.months}</td>
                      <td className="num">{qty(Math.round(base))}</td>
                      <td className="num"><strong>{qty(Math.round(base * (1 + Number(sc.change_pct) / 100)))}</strong></td>
                      <td><button type="button" className="small" disabled={busy} onClick={() => removeScenario(sc.id)}>Delete</button></td>
                    </tr>
                  );
                })}</tbody>
              </table></div>
            )}
          </div>
        ) : list.length === 0 ? (
          <div className="card"><EmptyState compact icon="search" title={view === 'alerts' ? 'No demand alerts' : view === 'bias' ? 'No biased forecasts' : 'No items'} line={view === 'items' ? 'Add stock items and record sales to see forecasts.' : 'Everything is selling roughly as forecast.'} /></div>
        ) : (
          <div className={`card table-wrap ${ops.clickRow}`}>
            <table>
              <thead><tr><th>Item</th><th>Best method</th><th className="num">Avg miss</th>
                {months.slice(0, 3).map((m, i) => <th key={m} className={`num ${i ? styles.hideSm : ''}`}>{monthName(m)}</th>)}
                <th>Bias</th><th className={styles.hideMd}>Alert</th></tr></thead>
              <tbody>{list.map((item) => (
                <tr key={item.item_id} tabIndex={0} onClick={() => setOpenId(item.item_id)} onKeyDown={(e) => { if (e.key === 'Enter') setOpenId(item.item_id); }}>
                  <td className="wrap"><span className={ops.title}>{item.name}</span><span className={ops.sub}>{item.sku}</span></td>
                  <td>{item.best ? METHOD[item.best] : <span className="muted">Not enough sales</span>}</td>
                  <td className="num">{item.best ? `±${qty(item.best_mae)}` : ''}</td>
                  {[0, 1, 2].map((k) => <td key={k} className={`num ${k ? styles.hideSm : ''}`}>{item.forecast?.[k] != null ? qty(Math.round(item.forecast[k])) : ''}</td>)}
                  <td><span className={BIAS[item.bias]?.cls}>{BIAS[item.bias]?.label}</span></td>
                  <td className={`wrap ${styles.hideMd}`}>{item.alert ? <span className="small">{item.direction === 'up' ? 'Selling faster. ' : 'Selling slower. '}{item.alert}</span> : ''}</td>
                </tr>
              ))}</tbody>
            </table>
          </div>
        )}

      <div className={ops.callout}>
        <p><strong>How it works.</strong> Sales per month come from sent invoices, imported past sales and register sales. Each method predicts every one of the
          last six months using only the months before it. The method with the smallest average miss is used. Bias adds up the misses with their sign: if
          forecasts were mostly above what sold, they run too high. Alerts compare this month so far with the forecast, and the last two weeks with the eight weeks before.</p>
      </div>

      <Drawer open={!!open} title={open?.name} subtitle={open && `${open.sku || ''} · ${open.months_with_sales} of 24 months with sales`} onClose={() => setOpenId(null)} width={640}>
        {open && (
          <>
            <DrawerSection title="Why this method"><p>{open.why}</p>
              {open.bias_pct != null && <p className="small">Bias over those months: {Number(open.bias_pct) > 0 ? '+' : ''}{qty(open.bias_pct)}% (tracking signal {qty(open.tracking_signal)}; beyond ±4 means the misses keep going the same way).</p>}
              {open.alert && <p className="small"><strong>Alert:</strong> {open.alert}</p>}
            </DrawerSection>
            <DrawerSection title="Every method compared">
              <div className="table-wrap"><table>
                <thead><tr><th>Method</th><th className="num">Avg miss</th><th className="num">Next 3 months</th></tr></thead>
                <tbody>{(open.methods || []).map((m: any) => (
                  <tr key={m.method}>
                    <td className="wrap"><strong>{METHOD[m.method]}</strong>{m.method === open.best && <span className="badge paid"> Best</span>}<br /><span className="muted small">{METHOD_LINE[m.method]}</span></td>
                    <td className="num">±{qty(m.mae)}</td>
                    <td className="num">{(m.next || []).slice(0, 3).map((v: number) => qty(Math.round(v))).join(' / ')}</td>
                  </tr>
                ))}</tbody>
              </table></div>
            </DrawerSection>
            <DrawerSection title="Last 24 months sold"><p className="small" style={{ fontFamily: 'var(--font-mono)' }}>{(open.history || []).map((v: number) => qty(v)).join(' · ')}</p></DrawerSection>
          </>
        )}
      </Drawer>

      {scenarioOpen && <ScenarioForm items={items} onClose={() => setScenarioOpen(false)} onDone={() => { setScenarioOpen(false); reload(); toast.success('Scenario added'); }} />}
      {settingsOpen && data && <SettingsForm settings={data.settings} onClose={() => setSettingsOpen(false)} onDone={() => { setSettingsOpen(false); reload(); toast.success('Alert levels saved'); }} />}
    </div>
  );
}

function Saved({ rows }: { rows: any[] }) {
  if (rows.length === 0) {
    return <div className="card"><EmptyState compact icon="chart" title="No saved forecasts checked yet" line="Press “Save next month's forecast”. When that month ends, it is compared with what really sold here." /></div>;
  }
  return (
    <div className="card table-wrap"><table>
      <thead><tr><th>Month</th><th>Item</th><th>Method</th><th className="num">Forecast</th><th className="num">Sold</th><th className="num">Miss</th></tr></thead>
      <tbody>{rows.map((r) => (
        <tr key={`${r.item_id}-${r.month}`}>
          <td>{monthName(r.month)}</td><td>{r.name}</td><td>{METHOD[r.method] || r.method}</td>
          <td className="num">{qty(r.forecast)}</td><td className="num">{qty(r.actual)}</td>
          <td className="num">{r.error_pct == null ? '' : `${Number(r.error_pct) > 0 ? '+' : ''}${qty(r.error_pct)}%`}</td>
        </tr>
      ))}</tbody>
    </table></div>
  );
}

function ScenarioForm({ items, onClose, onDone }: { items: any[]; onClose: () => void; onDone: () => void }) {
  const [name, setName] = useState('');
  const [item, setItem] = useState('');
  const [change, setChange] = useState('10');
  const [months, setMonths] = useState('3');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await call('df_save_scenario', { p_name: name, p_item: item || null, p_change_pct: Number(change), p_months: Number(months), p_note: note });
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="New scenario" onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required maxLength={120} value={name} onChange={(e) => setName(e.target.value)} placeholder="Summer promotion" /></label>
        <label>Applies to<select value={item} onChange={(e) => setItem(e.target.value)}>
          <option value="">All items</option>
          {items.map((i) => <option key={i.item_id} value={i.item_id}>{i.name}</option>)}
        </select></label>
        <label>Change in sales (%)<input type="number" min={-100} max={500} step="0.5" required value={change} onChange={(e) => setChange(e.target.value)} /></label>
        <label>For how many months<input type="number" min={1} max={12} required value={months} onChange={(e) => setMonths(e.target.value)} /></label>
        <label>Note<textarea rows={3} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !name.trim()} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Add scenario'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function SettingsForm({ settings, onClose, onDone }: { settings: any; onClose: () => void; onDone: () => void }) {
  const [alertPct, setAlertPct] = useState(String(settings.alert_pct));
  const [biasPct, setBiasPct] = useState(String(settings.bias_pct));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await call('df_save_settings', { p_alert_pct: Number(alertPct), p_bias_pct: Number(biasPct) });
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Alert levels" onClose={onClose}>
      <form onSubmit={submit}>
        <label>Alert when sales are this far off forecast (%)<input type="number" min={5} max={200} required value={alertPct} onChange={(e) => setAlertPct(e.target.value)} /></label>
        <label>Call a forecast biased when it misses one way by (%)<input type="number" min={5} max={100} required value={biasPct} onChange={(e) => setBiasPct(e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
