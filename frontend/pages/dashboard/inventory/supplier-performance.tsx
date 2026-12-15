import Link from 'next/link';
import { useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import InventoryNav, { Attention } from '@/components/InventoryNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Drawer from '@/components/Drawer';
import { SkeletonTable } from '@/components/Skeleton';
import SupplierDelayImpact from '@/components/SupplierDelayImpact';
import SupplierBackups from '@/components/SupplierBackups';
import SupplierDependencyMap from '@/components/SupplierDependencyMap';
import SupplierLeadTimeDrift from '@/components/SupplierLeadTimeDrift';
import SupplierRejectRate from '@/components/SupplierRejectRate';
import { pct, qty } from '@/components/OpsKit';
import { money } from '@/lib/api';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import styles from '@/styles/inventory.module.css';

// procure.supplier_scorecard (migration 1633): every measure is null when the company's records don't show it
interface SupplierPerformance {
  vendor_id: string;
  name: string;
  vendor_name?: string;
  score: number | null;
  on_time_pct: number | null;
  quality_score: number | null;
  return_pct?: number | null;
  price_variance_pct: number | null;
  lead_days: number | null;
  observed_lead_days: number | null;
  deliveries: number;
  timed_deliveries?: number;
  orders: number;
  spend: number;
  rejected: number;
  received: number;
  quality_from?: 'receipts' | 'bills' | null;
  price_lines?: number;
  quotes_won: number;
  quotes: number;
  quotes_invited?: number;
  quote_response_pct?: number | null;
  risk_level: string | null;
  last_delivery: string | null;
  score_basis?: string | null;
  not_enough_data?: string | null;
}

const nameOf = (s: SupplierPerformance) => s.name || s.vendor_name || 'Supplier';
const has = (v: unknown) => v !== null && v !== undefined;
const NO_DATA = 'Not enough data';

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

  const atRisk = suppliers.filter(s => (has(s.score) && Number(s.score) < 70) || (has(s.on_time_pct) && Number(s.on_time_pct) < 85));
  const excellent = suppliers.filter(s => has(s.score) && Number(s.score) >= 85 && (!has(s.on_time_pct) || Number(s.on_time_pct) >= 95));
  const scored = suppliers.filter(s => has(s.score));

  const filtered = suppliers.filter(s => {
    if (filter === 'at-risk') return atRisk.includes(s);
    if (filter === 'excellent') return excellent.includes(s);
    return true;
  });

  const avgScore = scored.length > 0
    ? (scored.reduce((sum, s) => sum + Number(s.score), 0) / scored.length).toFixed(0)
    : '—';

  return (
    <div className={`stack ${styles.screen}`}>
      <InventoryNav />
      <PageHead
        title="Supplier Performance"
        line="How each supplier did over the last 12 months, worked out from your own orders, goods received, returns and quotes."
      />
      <p className="muted small">
        On time: deliveries on or before the promised or expected date. Quality: units accepted after rejections at goods-in and returns
        to the supplier. Price: order prices against what the same supplier charged for the same item before. The score uses only the
        measures that have data; where there is nothing to go on it says so instead of guessing.
      </p>

      <SupplierLeadTimeDrift />
      <SupplierRejectRate />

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
              <span className="muted small">{scored.length} of {suppliers.length} suppliers have enough data</span>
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
                  aria-label={`Open ${nameOf(supplier)}`}
                  tabIndex={0}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault();
                      setViewing(supplier);
                    }
                  }}
                >
                  <td>
                    <span className={styles.title}>{nameOf(supplier)}</span>
                    <span className={styles.sub}>
                      {money(supplier.spend)} spent, {supplier.orders} orders
                    </span>
                  </td>
                  <td className="num">
                    <ScoreBadge score={supplier.score} />
                  </td>
                  <td className="num">
                    {has(supplier.on_time_pct) ? pct(supplier.on_time_pct) : <span className="muted">{NO_DATA}</span>}
                    <span className={styles.sub}>{supplier.deliveries} deliveries</span>
                  </td>
                  <td className="num">
                    {has(supplier.quality_score) ? `${pct(supplier.quality_score)} accepted` : <span className="muted">{NO_DATA}</span>}
                    {Number(supplier.received) > 0 && <span className={styles.sub}>{supplier.rejected} of {supplier.received} units rejected or returned</span>}
                  </td>
                  <td className="num">
                    {!has(supplier.price_variance_pct)
                      ? <span className="muted">{NO_DATA}</span>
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

      <SupplierDependencyMap />

      {viewing && (
        <SupplierDetailDrawer
          supplier={viewing}
          onClose={() => setViewing(null)}
        />
      )}
      <SupplierBackups />
    </div>
  );
}

function ScoreBadge({ score }: { score: number | null }) {
  if (!has(score)) return <span className="muted small">{NO_DATA}</span>;
  const n = Number(score);
  const tone = n >= 85 ? 'accent' : n >= 65 ? 'warning' : 'danger';
  return (
    <span className={`badge ${tone}`} title={`Score ${n} out of 100`}>
      {Math.round(n)}
    </span>
  );
}

function RiskBadge({ risk }: { risk: string | null }) {
  if (!risk) return <span className="muted small">{NO_DATA}</span>;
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
  const name = nameOf(supplier);
  return (
    <Drawer
      open={!!supplier}
      title={name}
      onClose={onClose}
      footer={
        <Link href={`/dashboard/accounting/vendors?search=${encodeURIComponent(name)}`}>
          <button className="primary">View vendor</button>
        </Link>
      }
    >
      <dl className="stack">
        <div>
          <dt className="muted small">Overall score</dt>
          <dd>
            <ScoreBadge score={supplier.score} />
            <span className={styles.sub}>
              {supplier.score_basis ? `From ${supplier.score_basis} (weights on time 50%, returns 30%, price 20%, spread over what has data).` : 'On time 50%, returns 30%, price 20%, using only measures that have data.'}
              {supplier.not_enough_data ? ` Not enough data yet for: ${supplier.not_enough_data}.` : ''}
            </span>
          </dd>
        </div>

        <div>
          <dt className="muted small">On-time delivery</dt>
          <dd>
            {has(supplier.on_time_pct) ? pct(supplier.on_time_pct) : NO_DATA}
            <span className={styles.sub}>
              {has(supplier.timed_deliveries) ? `${supplier.timed_deliveries} of ${supplier.deliveries} deliveries had a promised or expected date` : `${supplier.deliveries} deliveries`}
            </span>
          </dd>
        </div>

        <div>
          <dt className="muted small">Quality</dt>
          <dd>
            {has(supplier.quality_score) ? `${pct(supplier.quality_score)} of units accepted` : NO_DATA}
            {Number(supplier.received) > 0 && (
              <span className={styles.sub}>
                {supplier.rejected} rejected or returned of {supplier.received} {supplier.quality_from === 'bills' ? 'billed (no goods receipts recorded)' : 'received'}
              </span>
            )}
          </dd>
        </div>

        <div>
          <dt className="muted small">Price vs earlier orders</dt>
          <dd>
            {!has(supplier.price_variance_pct)
              ? `${NO_DATA}: no item bought from this supplier more than once`
              : <span className={Number(supplier.price_variance_pct) > 0 ? 'danger' : 'accent'}>
                  {Number(supplier.price_variance_pct) > 0 ? '+' : ''}{pct(supplier.price_variance_pct, 2)}
                </span>
            }
            {Number(supplier.price_lines) > 0 && <span className={styles.sub}>{supplier.price_lines} order lines compared</span>}
          </dd>
        </div>

        <div>
          <dt className="muted small">Lead time</dt>
          <dd>
            {has(supplier.lead_days) ? `${supplier.lead_days} days (agreed)` : 'Not set'}
            {has(supplier.observed_lead_days) && (
              <span className={styles.sub}>
                {supplier.observed_lead_days} days in practice
                {has(supplier.lead_days) && Number(supplier.observed_lead_days) > Number(supplier.lead_days) && (
                  <span className="warning"> {qty(Number(supplier.observed_lead_days) - Number(supplier.lead_days))} days slower</span>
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
          <dt className="muted small">Quotes</dt>
          <dd>
            {supplier.quotes ? `${supplier.quotes_won} of ${supplier.quotes} quotes won` : 'No quotes in the last 12 months'}
            {has(supplier.quote_response_pct) && (
              <span className={styles.sub}>Answered {pct(supplier.quote_response_pct)} of {supplier.quotes_invited} requests for quotes</span>
            )}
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
      <SupplierDelayImpact vendorId={supplier.vendor_id} />
    </Drawer>
  );
}
