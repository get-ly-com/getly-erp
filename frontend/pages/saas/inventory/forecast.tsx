import Link from 'next/link';
import { FormEvent, useState } from 'react';
import { DrawerSection, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import InventoryNav from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { call, monthName, ops, qty, useProcure } from '@/components/OpsKit';
import { DemandChart, ForecastMaths, SeasonBars, Sparkline, StockMaths } from '@/components/PlanMaths';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';

export default function Forecast() {
  return <AppShell><ForecastApp /></AppShell>;
}

function ForecastApp() {
  const { data, error, reload } = useProcure<any>('planning_overview');
  const [openId, setOpenId] = useState<string | null>(null);
  const [importing, setImporting] = useState(false);
  const items: any[] = data?.items || [];
  const open = items.find((item) => item.item_id === openId);
  const months = items[0]?.forecast?.slice(0, 3) || [];

  return (
    <div className="stack">
      <PageHead title="Demand forecast" line="What each item is likely to sell in the coming months, learned from what it sold before.">
        <button onClick={() => setImporting(true)}>Import past sales</button>
        <Link className="button primary" href="/saas/inventory/replenishment">Replenishment plan</Link>
      </PageHead>
      <InventoryNav />
      <ErrorNotice message={error} />
      <p className="sr-only" role="status" aria-live="polite">{items.length} {items.length === 1 ? 'item' : 'items'} shown</p>

      <div className={ops.callout}>
        <p><strong>How it works.</strong> Monthly sales come from your sent invoices, plus any past sales you imported. With two full years, each calendar month gets a
          seasonal index: its average divided by the average month (1.20 means 20% busier than usual). The level is the last three months with the season taken
          out. The forecast for a month is the level times that month's index. With less than two years it is a plain three-month moving average.
          Open an item to see its numbers worked through.</p>
      </div>

      {!data ? <SkeletonTable rows={6} columns={6} /> : items.length === 0 ? (
        <div className="card"><EmptyState icon="item" title="No items yet" line="Add stock items and send invoices for them, and forecasts appear here." action={{ label: 'Add an item', href: '/saas/inventory?new=1' }} /></div>
      ) : (
        <div className={`card table-wrap ${ops.clickRow}`}>
          <table>
            <thead>
              <tr>
                <th>Item</th><th>Last 12 months, then next 3</th>
                {months.map((m: any) => <th key={m.month} className="num">{monthName(m.month)}</th>)}
                <th>Method</th><th className="num">Variability</th>
              </tr>
            </thead>
            <tbody>
              {items.map((item) => (
                <tr key={item.item_id} tabIndex={0} onClick={() => setOpenId(item.item_id)} onKeyDown={(e) => e.key === 'Enter' && setOpenId(item.item_id)}>
                  <td className="wrap"><span className={ops.title}>{item.name}</span><span className={ops.sub}>{item.sku}</span></td>
                  <td><Sparkline plan={item} /></td>
                  {months.map((_: any, i: number) => <td key={i} className="num">{item.forecast[i] ? qty(Math.round(Number(item.forecast[i].quantity))) : ''} <span className="muted small">{i === 0 ? item.unit : ''}</span></td>)}
                  <td>
                    {item.status === 'no_history' ? <span className="badge inactive">No sales yet</span>
                      : item.seasonal ? <span className="badge new">Seasonal</span> : <span className="badge draft">Moving average</span>}
                  </td>
                  <td className="num">±{qty(Math.round(Number(item.sigma) * 10) / 10)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {data && <p className="muted small">{data.imported_months ? `${data.imported_months} months of past sales imported.` : 'No past sales imported.'} Forecasts count units, rounded to whole units here.</p>}

      <Drawer open={!!open} title={open?.name} subtitle={open && `${open.sku} · ${open.months_of_history} months of sales`} onClose={() => setOpenId(null)} width={640}
        footer={open && <Link className="button primary" href={`/saas/inventory/replenishment?item=${open.item_id}`}>Plan stock for this item</Link>}>
        {open && (
          <>
            <DemandChart plan={open} />
            <p className="muted small">Solid bars: sold. Faded bars: forecast. Dashed: reorder point ({qty(open.reorder_point)}).</p>
            <DrawerSection title="Next six months">
              <div className={ops.grid3}>
                {open.forecast.map((f: any) => (
                  <div key={f.month} className="card" style={{ padding: 'var(--s-3)' }}>
                    <div className="stat-label">{monthName(f.month, true)}</div>
                    <div className="stat-value" style={{ fontSize: 'var(--text-xl)' }}>{qty(f.quantity)}</div>
                  </div>
                ))}
              </div>
            </DrawerSection>
            {open.seasonal && <DrawerSection title="Season, by calendar month"><SeasonBars plan={open} /></DrawerSection>}
            <DrawerSection title="The forecast, worked through"><ForecastMaths plan={open} /></DrawerSection>
            <DrawerSection title="Safety stock and reorder point">
              <StockMaths plan={open} orderCost={Number(data.settings.order_cost)} holdingRate={Number(data.settings.holding_rate_pct)} reviewDays={data.settings.review_days} />
            </DrawerSection>
          </>
        )}
      </Drawer>

      {importing && <ImportForm onClose={() => setImporting(false)} onDone={async (result) => {
        setImporting(false);
        await reload();
        toast.success(`${result.saved} months imported`, { detail: result.unknown.length ? `Skipped unknown SKUs: ${result.unknown.join(', ')}` : 'Forecasts now include them' });
      }} />}
    </div>
  );
}

function ImportForm({ onClose, onDone }: { onClose: () => void; onDone: (result: any) => void }) {
  const [text, setText] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const rows = text.split(/\r?\n/).map((line) => line.trim()).filter(Boolean)
    .map((line) => line.split(/[,;\t]/).map((cell) => cell.trim().replace(/^"|"$/g, '')))
    .filter((cells) => cells.length >= 3 && /^\d{4}-\d{2}$/.test(cells[1]))
    .map(([sku, month, quantity]) => ({ sku, month, quantity }));
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        onDone(await call('import_sales_history', { p_rows: rows }));
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Import past sales" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">For months before you used Get-ly. Paste one row per item and month: SKU, month as YYYY-MM, units sold. A spreadsheet copy works. The same item and month again replaces what was there.</p>
        <textarea rows={8} placeholder={'COF-1KG, 2025-01, 51\nCOF-1KG, 2025-02, 44'} value={text} onChange={(e) => setText(e.target.value)} style={{ fontFamily: 'var(--font-mono)' }} />
        <p className="small">{rows.length} {rows.length === 1 ? 'row' : 'rows'} ready</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || rows.length === 0}>Import</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
