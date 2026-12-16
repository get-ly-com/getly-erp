import Link from 'next/link';
import { useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { pct, monthName, useProcure } from '@/components/OpsKit';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import styles from '@/styles/inventory.module.css';

// Where the buying money goes: suppliers, categories, months, small suppliers, and how much was ordered properly
export default function SpendAnalysis() {
  return <AppShell><SpendApp /></AppShell>;
}

type Months = '3' | '6' | '12' | '24';
type View = 'suppliers' | 'categories' | 'months';

type Finding = { tone: 'warn' | 'good' | 'info'; title: string; why: string };

function SpendApp() {
  const [months, setMonths] = useState<Months>('12');
  const [view, setView] = useState<View>('suppliers');
  const { data, error, reload } = useProcure<any>('spend_analysis', { p_months: Number(months) });
  const cur = data?.currency;
  const m = (v: any) => money(v, cur);

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Spend analysis" line="Where your buying money goes: by supplier, by category and by month, compared with the period before. Every finding says why." />
      <InventoryNav />
      <ErrorNotice title="Could not load spend" message={error} onRetry={reload} />

      <div className={styles.toolbar}>
        <Segmented<Months> label="Period" value={months} onChange={setMonths} options={[
          { value: '3', label: '3 months' }, { value: '6', label: '6 months' },
          { value: '12', label: '12 months' }, { value: '24', label: '24 months' }
        ]} />
      </div>

      {!data ? <SkeletonTable rows={5} columns={4} /> : Number(data.total) === 0 ? (
        <div className="card">
          <EmptyState icon="chart" title="No spending in this period"
            line="Spend is read from supplier bills. Enter or approve bills and they show up here."
            action={{ label: 'Open bills', href: '/dashboard/accounting/bills' }} />
        </div>
      ) : (
        <>
          <p className="muted">{formatDate(data.from)} to {formatDate(data.to)}</p>
          <div className={styles.statRow}>
            <Stat label="Spent" value={m(data.total)}
              tone={data.change_pct > 15 ? 'warn' : undefined}
              note={data.change_pct === null ? 'Nothing in the period before' : `${data.change_pct > 0 ? 'Up' : 'Down'} ${pct(Math.abs(data.change_pct))} on the period before`} />
            <Stat label="Through a purchase order" value={pct(data.on_po_pct) ?? '—'}
              tone={Number(data.on_po_pct) < 60 ? 'warn' : 'good'} note="Approved before the money was committed" />
            <Stat label="Covered by a contract" value={pct(data.on_contract_pct) ?? '—'}
              note={<Link href="/dashboard/inventory/contracts">See contracts</Link>} />
            <Stat label="Days to approve an order" value={data.po_decision_days ?? '—'} note="Average, order made to decision" />
            <Stat label="Small suppliers" value={data.tail.suppliers}
              note={`of ${data.tail.of_suppliers}, together ${m(data.tail.amount)}`} />
          </div>

          <Findings rows={data.findings || []} />

          <div className={styles.toolbar}>
            <Segmented<View> label="Show by" value={view} onChange={setView} options={[
              { value: 'suppliers', label: `Supplier ${data.suppliers.length}` },
              { value: 'categories', label: `Category ${data.categories.length}` },
              { value: 'months', label: 'Month' }
            ]} />
          </div>
          {view === 'suppliers' && <SupplierTable rows={data.suppliers} m={m} />}
          {view === 'categories' && <CategoryTable rows={data.categories} m={m} />}
          {view === 'months' && <MonthBars rows={data.by_month} m={m} />}
        </>
      )}
    </div>
  );
}

function Findings({ rows }: { rows: Finding[] }) {
  if (!rows.length) {
    return <div className="card"><p className="muted">Nothing stands out: spending is steady, spread across suppliers and mostly ordered properly.</p></div>;
  }
  return (
    <div className="card stack" style={{ gap: 10 }}>
      <h2 style={{ margin: 0 }}>What stands out</h2>
      {rows.map((f, i) => (
        <div key={i}>
          <span className={`badge ${f.tone === 'warn' ? 'pending' : f.tone === 'good' ? 'approved' : 'draft'}`}>{f.tone === 'warn' ? 'Look at this' : f.tone === 'good' ? 'Good' : 'Idea'}</span>{' '}
          <strong>{f.title}</strong>
          <p className="muted" style={{ margin: '4px 0 0' }}>Why? {f.why}</p>
        </div>
      ))}
    </div>
  );
}

function SupplierTable({ rows, m }: { rows: any[]; m: (v: any) => string }) {
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Supplier</th><th className="num">Spent</th><th className="num">Share</th><th className="num">Bills</th><th className="num">Period before</th><th className="num">Change</th></tr></thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.vendor_id}>
              <td>{r.name}</td>
              <td className="num">{m(r.amount)}</td>
              <td className="num">{pct(r.share) ?? '—'}</td>
              <td className="num">{r.bills}</td>
              <td className="num">{m(r.previous)}</td>
              <td className="num">{r.change_pct === null ? 'New' : `${r.change_pct > 0 ? '+' : ''}${pct(r.change_pct)}`}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function CategoryTable({ rows, m }: { rows: any[]; m: (v: any) => string }) {
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>Category</th><th className="num">Spent</th><th className="num">Share</th><th className="num">Suppliers</th></tr></thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.account_id || 'none'}>
              <td>{r.name}</td>
              <td className="num">{m(r.amount)}</td>
              <td className="num">{pct(r.share) ?? '—'}</td>
              <td className="num">{r.suppliers}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <p className="muted">Category is the expense account on each bill line. Bills with no account show as Not categorised.</p>
    </div>
  );
}

function MonthBars({ rows, m }: { rows: any[]; m: (v: any) => string }) {
  const top = Math.max(...rows.map((r) => Number(r.amount)), 1);
  return (
    <div className="card stack" style={{ gap: 6 }} role="list" aria-label="Spend by month">
      {rows.map((r) => (
        <div key={r.month} role="listitem" style={{ display: 'grid', gridTemplateColumns: '90px 1fr 120px', gap: 10, alignItems: 'center' }}>
          <span>{monthName(r.month, true)}</span>
          <div style={{ background: 'var(--surface-2, #eef)', borderRadius: 4, height: 12 }}>
            <div style={{ width: `${(100 * Number(r.amount)) / top}%`, background: 'var(--accent, #4f6bed)', height: 12, borderRadius: 4 }} />
          </div>
          <span className="num">{m(r.amount)}</span>
        </div>
      ))}
    </div>
  );
}
