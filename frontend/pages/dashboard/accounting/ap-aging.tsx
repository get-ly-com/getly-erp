import Link from 'next/link';
import { useEffect, useState } from 'react';
import { NameWithAvatar, PageHead, FilterPills, SortTh, useSort } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import SupplierCreditChaser from '@/components/SupplierCreditChaser';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { rpc } from '@/lib/db';
import Drawer from '@/components/Drawer';
import AgedDetail from '@/components/AgedDetail';
import PayablesAgeingShift from '@/components/PayablesAgeingShift';
import k from '@/styles/accounting.module.css';

interface AgingBucket {
  current: number;
  days_30: number;
  days_60: number;
  days_90: number;
  days_over_90: number;
}

interface SupplierAging {
  vendor_id: string;
  vendor_name: string;
  current: number;
  days_30: number;
  days_60: number;
  days_90: number;
  days_over_90: number;
  total_owed: number;
  overdue_amount: number;
  invoice_count: number;
}

type AgingView = 'all' | 'overdue' | 'current';

export default function APAging() {
  return <AppShell><APAgingApp /></AppShell>;
}

function APAgingApp() {
  const [data, setData] = useState<SupplierAging[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [selectedSupplier, setSelectedSupplier] = useState<SupplierAging | null>(null);
  const [view, setView] = useState<AgingView>('all');
  const [currency, setCurrency] = useState('USD');
  const { busy } = useSubmit();
  const account = useAccount();

  useEffect(() => {
    loadData();
  }, []);

  const loadData = async () => {
    try {
      setLoading(true);
      const result = await rpc<any>('accounting', 'get_ap_aging_by_supplier', {});
      setData(result || []);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  const totals = data.reduce((acc, row) => ({
    current: acc.current + Number(row.current || 0),
    days_30: acc.days_30 + Number(row.days_30 || 0),
    days_60: acc.days_60 + Number(row.days_60 || 0),
    days_90: acc.days_90 + Number(row.days_90 || 0),
    days_over_90: acc.days_over_90 + Number(row.days_over_90 || 0),
    total_owed: acc.total_owed + Number(row.total_owed || 0),
    overdue_amount: acc.overdue_amount + Number(row.overdue_amount || 0),
    invoice_count: acc.invoice_count + Number(row.invoice_count || 0)
  }), {
    current: 0,
    days_30: 0,
    days_60: 0,
    days_90: 0,
    days_over_90: 0,
    total_owed: 0,
    overdue_amount: 0,
    invoice_count: 0
  });

  const filtered = data.filter(row => {
    if (view === 'overdue') return Number(row.overdue_amount) > 0;
    if (view === 'current') return Number(row.current) > 0 && Number(row.overdue_amount) === 0;
    return true;
  });

  const hasOverdue = data.some(row => Number(row.overdue_amount) > 0);
  const agingSortValue = (row: SupplierAging, key: string): any => {
    if (key === 'vendor_name') return row.vendor_name || '';
    if (key === 'current') return Number(row.current);
    if (key === 'days_30') return Number(row.days_30);
    if (key === 'days_60') return Number(row.days_60);
    if (key === 'days_90') return Number(row.days_90);
    if (key === 'days_over_90') return Number(row.days_over_90);
    if (key === 'total_owed') return Number(row.total_owed);
    return null;
  };
  const { sorted: filteredSorted, sort: agingSort, toggle: toggleAgingSort } = useSort(filtered, agingSortValue);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead
        title="AP Aging"
        line="See what you owe each vendor, broken down by how long they've been waiting."
      />

      {error && <ErrorNotice message={error} onRetry={loadData} />}

      {account?.tenantId && <SupplierCreditChaser tenant={account.tenantId} />}

      {!loading && data.length > 0 && hasOverdue && (
        <div className={`card ${k.attention}`} role="note">
          <strong>Payment attention needed</strong>
          <p>{money(totals.overdue_amount)} is overdue across {data.filter(r => Number(r.overdue_amount) > 0).length} suppliers.</p>
          <button type="button" className="link" onClick={() => setView('overdue')}>Show overdue</button>
        </div>
      )}

      {!loading && data.length > 0 && (
        <>
          <div className={k.statRow}>
            <div className={k.stat}>
              <span className="muted small">Total owed</span>
              <span className={k.amount}>{money(totals.total_owed)}</span>
              <span className="muted small">{totals.invoice_count} invoices</span>
            </div>
            <div className={k.stat}>
              <span className="muted small">Not yet due</span>
              <span className={k.amount} style={{ color: 'var(--accent)' }}>{money(totals.current)}</span>
            </div>
            <div className={k.stat}>
              <span className="muted small">Overdue</span>
              <span className={k.amount} style={{ color: totals.overdue_amount > 0 ? 'var(--danger)' : 'var(--accent)' }}>
                {money(totals.overdue_amount)}
              </span>
            </div>
          </div>

          {filtered.length > 0 && (
            <FilterPills<AgingView>
              label="Show"
              value={view}
              onChange={setView}
              options={[
                { id: 'all', label: 'All', count: data.length },
                { id: 'overdue', label: 'Overdue', count: data.filter(r => Number(r.overdue_amount) > 0).length },
                { id: 'current', label: 'Current', count: data.filter(r => Number(r.current) > 0 && Number(r.overdue_amount) === 0).length }
              ]}
            />
          )}
        </>
      )}

      <PayablesAgeingShift />

      {loading ? (
        <SkeletonTable rows={8} columns={7} />
      ) : filtered.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="accounting"
            title={data.length === 0 ? 'No bills to age' : 'No suppliers match'}
            line={data.length === 0 ? 'Once you create bills, they’ll show here broken down by supplier and payment age.' : 'Try another filter.'}
            action={data.length === 0 ? { label: 'Create a bill', href: '/dashboard/accounting/bills?new=1' } : { label: 'Show all', onClick: () => setView('all') }}
          />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <SortTh sortKey="vendor_name" sort={agingSort} onSort={toggleAgingSort}>Supplier</SortTh>
                <SortTh sortKey="current" sort={agingSort} onSort={toggleAgingSort} numeric>Current</SortTh>
                <SortTh sortKey="days_30" sort={agingSort} onSort={toggleAgingSort} numeric>1-30 days</SortTh>
                <SortTh sortKey="days_60" sort={agingSort} onSort={toggleAgingSort} numeric>31-60 days</SortTh>
                <SortTh sortKey="days_90" sort={agingSort} onSort={toggleAgingSort} numeric>61-90 days</SortTh>
                <SortTh sortKey="days_over_90" sort={agingSort} onSort={toggleAgingSort} numeric>Over 90 days</SortTh>
                <SortTh sortKey="total_owed" sort={agingSort} onSort={toggleAgingSort} numeric>Total owed</SortTh>
              </tr>
            </thead>
            <tbody>
              {filteredSorted.map((row) => (
                <tr
                  key={row.vendor_id}
                  style={{ cursor: 'pointer' }}
                  onClick={() => setSelectedSupplier(row)}
                  tabIndex={0}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault();
                      setSelectedSupplier(row);
                    }
                  }}
                  aria-label={`Open ${row.vendor_name}`}
                >
                  <td>
                    <NameWithAvatar name={row.vendor_name} />
                    <span className="muted small">{row.invoice_count} invoices</span>
                  </td>
                  <td className="num" style={{ color: 'var(--accent)' }}>{money(row.current)}</td>
                  <td className="num">{money(row.days_30)}</td>
                  <td className="num" style={{ color: Number(row.days_60) > 0 ? 'var(--warning)' : 'inherit' }}>
                    {money(row.days_60)}
                  </td>
                  <td className="num" style={{ color: Number(row.days_90) > 0 ? 'var(--danger)' : 'inherit' }}>
                    {money(row.days_90)}
                  </td>
                  <td className="num" style={{ color: Number(row.days_over_90) > 0 ? 'var(--danger)' : 'inherit' }}>
                    {money(row.days_over_90)}
                  </td>
                  <td className="num">
                    <strong>{money(row.total_owed)}</strong>
                  </td>
                </tr>
              ))}
              {filtered.length > 1 && (
                <tr className={k.total}>
                  <td><strong>Total</strong></td>
                  <td className="num"><strong style={{ color: 'var(--accent)' }}>{money(totals.current)}</strong></td>
                  <td className="num"><strong>{money(totals.days_30)}</strong></td>
                  <td className="num"><strong>{money(totals.days_60)}</strong></td>
                  <td className="num"><strong>{money(totals.days_90)}</strong></td>
                  <td className="num"><strong>{money(totals.days_over_90)}</strong></td>
                  <td className="num"><strong>{money(totals.total_owed)}</strong></td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
      )}

      {selectedSupplier && (
        <Drawer
          open={!!selectedSupplier}
          title={selectedSupplier.vendor_name}
          onClose={() => setSelectedSupplier(null)}
          footer={
            <Link href={`/dashboard/accounting/vendors?search=${encodeURIComponent(selectedSupplier.vendor_name)}`}>
              <button className="primary">View vendor</button>
            </Link>
          }
        >
          <dl className="stack">
            <div>
              <dt className="muted small">Total owed</dt>
              <dd className={k.amount}>{money(selectedSupplier.total_owed)}</dd>
            </div>
            <div>
              <dt className="muted small">Not yet due (Current)</dt>
              <dd>{money(selectedSupplier.current)}</dd>
            </div>
            <div>
              <dt className="muted small">1-30 days old</dt>
              <dd>{money(selectedSupplier.days_30)}</dd>
            </div>
            <div>
              <dt className="muted small">31-60 days old</dt>
              <dd>{money(selectedSupplier.days_60)}</dd>
            </div>
            <div>
              <dt className="muted small">61-90 days old</dt>
              <dd>{money(selectedSupplier.days_90)}</dd>
            </div>
            <div>
              <dt className="muted small">Over 90 days old</dt>
              <dd className={Number(selectedSupplier.days_over_90) > 0 ? 'danger' : ''}>
                {money(selectedSupplier.days_over_90)}
              </dd>
            </div>
            {selectedSupplier.overdue_amount > 0 && (
              <div>
                <dt className="muted small">Overdue amount</dt>
                <dd className="danger">{money(selectedSupplier.overdue_amount)}</dd>
              </div>
            )}
            <div>
              <dt className="muted small">Number of invoices</dt>
              <dd>{selectedSupplier.invoice_count}</dd>
            </div>
          </dl>
          <h3>Unpaid bills</h3>
          <AgedDetail key={selectedSupplier.vendor_id} payable party={selectedSupplier.vendor_id} compact />
        </Drawer>
      )}
    </div>
  );
}
