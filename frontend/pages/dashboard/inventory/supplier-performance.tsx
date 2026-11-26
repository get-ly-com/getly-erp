import Link from 'next/link';
import { useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import InventoryNav, { Attention } from '@/components/InventoryNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Drawer from '@/components/Drawer';
import { SkeletonTable } from '@/components/Skeleton';
import { pct, qty } from '@/components/OpsKit';
import { money } from '@/lib/api';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import styles from '@/styles/inventory.module.css';

interface SupplierPerformance {
  vendor_id: string;
  vendor_name: string;
  score: number;
  on_time_pct: number;
  quality_score: number;
  price_variance_pct: number;
  lead_days: number;
  observed_lead_days: number;
  deliveries: number;
  orders: number;
  spend: number;
  rejected: number;
  received: number;
  quotes_won: number;
  quotes: number;
  risk_level: string;
  last_delivery: string;
  rating: number;
}

export default function SupplierPerformance() {
  return <AppShell><SupplierPerformanceApp /></AppShell>;
}

function SupplierPerformanceApp() {
  const [suppliers, setSuppliers] = useState<SupplierPerformance[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [viewing, setViewing] = useState<SupplierPerformance | null>(null);
  const [filter, setFilter] = useState<'all' | 'at-risk' | 'excellent'>('all');

  useEffect(() => {
    loadData();
  }, []);

  const loadData = async () => {
    try {
      setLoading(true);
      const result = await rpc<SupplierPerformance[]>('procure', 'supplier_scorecard', {});
      setSuppliers(result || []);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  const atRisk = suppliers.filter(s => Number(s.score) < 70 || Number(s.on_time_pct) < 85);
  const excellent = suppliers.filter(s => Number(s.score) >= 85 && Number(s.on_time_pct) >= 95);

  const filtered = suppliers.filter(s => {
    if (filter === 'at-risk') return atRisk.includes(s);
    if (filter === 'excellent') return excellent.includes(s);
    return true;
  });

  const avgScore = suppliers.length > 0
    ? (suppliers.reduce((sum, s) => sum + Number(s.score || 0), 0) / suppliers.length).toFixed(0)
    : 0;

  return (
    <div className={`stack ${styles.screen}`}>
      <InventoryNav />
      <PageHead
        title="Supplier Performance"
        line="Complete performance scorecard for all suppliers: on-time delivery, quality, pricing, and risk assessment."
      />

      {error && <ErrorNotice title="Could not load suppliers" message={error} onRetry={loadData} />}

      {!loading && suppliers.length > 0 && (
        <>
          <Attention clear="All suppliers perform to expectations" points={[
            atRisk.length > 0 && {
              label: `${atRisk.length} ${atRisk.length === 1 ? 'supplier is' : 'suppliers are'} at risk. Score under 70 or delivery rate below 85%.`,
              action: 'Show',
              onClick: () => setFilter('at-risk')
            },
            excellent.length > 0 && {
              label: `${excellent.length} ${excellent.length === 1 ? 'supplier scores' : 'suppliers score'} 85+. Consider them for new products.`,
              action: 'Show',
              onClick: () => setFilter('excellent')
            }
          ]} />

          <div className={styles.statRow}>
            <div className={styles.stat}>
              <span className="muted small">Average score</span>
              <span className={styles.amount}>{avgScore}</span>
              <span className="muted small">{suppliers.length} suppliers</span>
            </div>
            <div className={styles.stat}>
              <span className="muted small">At risk</span>
              <span className={styles.amount} style={{ color: atRisk.length > 0 ? 'var(--danger)' : 'var(--accent)' }}>
                {atRisk.length}
              </span>
            </div>
            <div className={styles.stat}>
              <span className="muted small">Excellent (85+)</span>
              <span className={styles.amount} style={{ color: 'var(--accent)' }}>
                {excellent.length}
              </span>
            </div>
          </div>

          <div className={styles.toolbar}>
            <label>
              <span className="sr-only">Filter</span>
              <select value={filter} onChange={(e) => setFilter(e.target.value as any)}>
                <option value="all">All suppliers ({suppliers.length})</option>
                <option value="at-risk">At risk ({atRisk.length})</option>
                <option value="excellent">Excellent ({excellent.length})</option>
              </select>
            </label>
          </div>
        </>
      )}

      {loading ? (
        <SkeletonTable rows={8} columns={6} />
      ) : filtered.length === 0 ? (
        <div className="card">
          <EmptyState
            icon={suppliers.length === 0 ? 'inventory' : 'search'}
            title={suppliers.length === 0 ? 'No supplier performance data yet' : 'No suppliers match'}
            line={suppliers.length === 0
              ? 'Create purchase orders and receive goods to build performance scores.'
              : 'Try another filter.'}
            action={suppliers.length === 0 ? { label: 'Create purchase order', href: '/dashboard/accounting/purchase-orders?new=1' } : undefined}
          />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th>Supplier</th>
                <th className="num">Score</th>
                <th className="num">On time</th>
                <th className="num">Quality</th>
                <th className="num">Price vs order</th>
                <th className="num">Risk</th>
              </tr>
            </thead>
            <tbody>
              {filtered.map((supplier) => (
                <tr
                  key={supplier.vendor_id}
                  onClick={() => setViewing(supplier)}
                  style={{ cursor: 'pointer' }}
                  aria-label={`Open ${supplier.vendor_name}`}
                  tabIndex={0}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault();
                      setViewing(supplier);
                    }
                  }}
                >
                  <td>
                    <span className={styles.title}>{supplier.vendor_name}</span>
                    <span className={styles.sub}>
                      {money(supplier.spend)} spent, {supplier.orders} orders
                    </span>
                  </td>
                  <td className="num">
                    <ScoreBadge score={Number(supplier.score)} />
                  </td>
                  <td className="num">
                    {pct(supplier.on_time_pct)}
                    <span className={styles.sub}>{supplier.deliveries} deliveries</span>
                  </td>
                  <td className="num">
                    {pct(100 - Number(supplier.quality_score || 0))}
                    <span className={styles.sub}>{supplier.rejected} of {supplier.received} rejected</span>
                  </td>
                  <td className="num">
                    {supplier.price_variance_pct === null
                      ? <span className="muted">No bills</span>
                      : <span className={Number(supplier.price_variance_pct) > 0 ? 'danger' : 'accent'}>
                          {Number(supplier.price_variance_pct) > 0 ? '+' : ''}{pct(supplier.price_variance_pct, 2)}
                        </span>
                    }
                  </td>
                  <td className="num">
                    <RiskBadge risk={supplier.risk_level} />
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {viewing && (
        <SupplierDetailDrawer
          supplier={viewing}
          onClose={() => setViewing(null)}
        />
      )}
    </div>
  );
}

function ScoreBadge({ score }: { score: number }) {
  const tone = score >= 85 ? 'accent' : score >= 65 ? 'warning' : 'danger';
  return (
    <span className={`badge ${tone}`} title={`Score ${score} out of 100`}>
      {Math.round(score)}
    </span>
  );
}

function RiskBadge({ risk }: { risk: string }) {
  const toneMap: Record<string, string> = {
    green: 'accent',
    yellow: 'warning',
    red: 'danger',
  };
  return (
    <span className={`badge ${toneMap[risk] || 'muted'}`}>
      {risk === 'green' ? 'Low' : risk === 'yellow' ? 'Medium' : 'High'}
    </span>
  );
}

function SupplierDetailDrawer({ supplier, onClose }: { supplier: SupplierPerformance; onClose: () => void }) {
  return (
    <Drawer
      open={!!supplier}
      title={supplier.vendor_name}
      onClose={onClose}
      footer={
        <Link href={`/dashboard/accounting/vendors?search=${encodeURIComponent(supplier.vendor_name)}`}>
          <button className="primary">View vendor</button>
        </Link>
      }
    >
      <dl className="stack">
        <div>
          <dt className="muted small">Overall score</dt>
          <dd>
            <ScoreBadge score={Number(supplier.score)} />
            <span className={styles.sub}>Composite of on-time (50%), quality (30%), price (20%)</span>
          </dd>
        </div>

        <div>
          <dt className="muted small">On-time delivery</dt>
          <dd>
            {pct(supplier.on_time_pct)}
            <span className={styles.sub}>{supplier.deliveries} deliveries tracked</span>
          </dd>
        </div>

        <div>
          <dt className="muted small">Quality score</dt>
          <dd>
            {pct(100 - Number(supplier.quality_score || 0))} acceptable
            <span className={styles.sub}>{supplier.rejected} units rejected of {supplier.received} received</span>
          </dd>
        </div>

        <div>
          <dt className="muted small">Price vs order</dt>
          <dd>
            {supplier.price_variance_pct === null
              ? 'No bill data'
              : <span className={Number(supplier.price_variance_pct) > 0 ? 'danger' : 'accent'}>
                  {Number(supplier.price_variance_pct) > 0 ? '+' : ''}{pct(supplier.price_variance_pct, 2)}
                </span>
            }
          </dd>
        </div>

        <div>
          <dt className="muted small">Lead time</dt>
          <dd>
            {supplier.lead_days} days (target)
            {supplier.observed_lead_days && (
              <span className={styles.sub}>
                {supplier.observed_lead_days} days in practice
                {Number(supplier.observed_lead_days) > Number(supplier.lead_days) && (
                  <span className="warning"> {Number(supplier.observed_lead_days) - Number(supplier.lead_days)} days slower</span>
                )}
              </span>
            )}
          </dd>
        </div>

        <div>
          <dt className="muted small">12-month spend</dt>
          <dd>
            {money(supplier.spend)}
            <span className={styles.sub}>{supplier.orders} orders</span>
          </dd>
        </div>

        <div>
          <dt className="muted small">Quote performance</dt>
          <dd>
            {supplier.quotes ? `${supplier.quotes_won} of ${supplier.quotes} quotes won (${Math.round((Number(supplier.quotes_won) / Number(supplier.quotes)) * 100)}%)` : 'No quote history'}
          </dd>
        </div>

        <div>
          <dt className="muted small">Risk level</dt>
          <dd>
            <RiskBadge risk={supplier.risk_level} />
          </dd>
        </div>

        {supplier.last_delivery && (
          <div>
            <dt className="muted small">Last delivery</dt>
            <dd>{new Date(supplier.last_delivery).toLocaleDateString()}</dd>
          </div>
        )}
      </dl>
    </Drawer>
  );
}
