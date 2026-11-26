import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, Stat, Table, Meter, Gauge } from '@/components/FinanceKit';
import Button from '@/components/Button';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/treasury';
import s from '@/styles/supply-chain.module.css';

export default function SupplyChainFinancing() {
  return <AppShell><FinancingApp /></AppShell>;
}

const TITLE = 'Working Capital Financing';
const LINE = 'Manage financing pools, track payments cascading through supplier tiers, and unlock working capital.';

function FinancingApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [networks, setNetworks] = useState<any[]>([]);
  const [pools, setPools] = useState<any[]>([]);
  const [cascades, setCascades] = useState<any[]>([]);
  const [summary, setSummary] = useState<any>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [selectedNetwork, setSelectedNetwork] = useState<string>('');
  const [showNewPool, setShowNewPool] = useState(false);

  // Form state for new pool
  const [poolForm, setPoolForm] = useState({
    name: '',
    total_capacity: '',
    base_discount_rate: '1.5'
  });

  const load = useCallback(async () => {
    try {
      setLoading(true);
      const [nets, pls, cas, smry] = await Promise.all([
        rpc<any[]>('supply_chain', 'get_networks', { p_limit: 20 }).catch(() => []),
        rpc<any[]>('supply_chain', 'get_finance_pools', { p_limit: 20 }).catch(() => []),
        rpc<any[]>('supply_chain', 'get_payment_cascades', { p_limit: 20 }).catch(() => []),
        rpc<any>('supply_chain', 'get_working_capital_summary').catch(() => null)
      ]);

      setNetworks(nets || []);
      setPools(pls || []);
      setCascades(cas || []);
      setSummary(smry);

      if (nets && nets.length > 0) {
        setSelectedNetwork(nets[0].id);
      }
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load financing data');
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const handleCreatePool = async (e: React.FormEvent) => {
    e.preventDefault();

    if (!selectedNetwork || !poolForm.name || !poolForm.total_capacity) {
      toast.error('Please fill in required fields');
      return;
    }

    try {
      const result = await rpc('supply_chain', 'create_financing_pool', {
        p_network_id: selectedNetwork,
        p_name: poolForm.name,
        p_total_capacity: poolForm.total_capacity,
        p_base_discount_rate: poolForm.base_discount_rate
      });

      toast.success('Financing pool created successfully');
      setShowNewPool(false);
      setPoolForm({ name: '', total_capacity: '', base_discount_rate: '1.5' });
      load();
    } catch (err: any) {
      toast.error('Failed to create pool', { detail: err.message });
    }
  };

  const selectedNetworkObj = networks.find(n => n.id === selectedNetwork);
  const networkPools = pools.filter(p => p.network_id === selectedNetwork);
  const networkCascades = cascades.filter(c => c.network_id === selectedNetwork);

  // Calculate pool health metrics
  const poolMetrics = networkPools.map(pool => ({
    ...pool,
    utilizationRate: pool.total_capacity > 0 ? (pool.utilized_balance / pool.total_capacity) * 100 : 0,
    health: pool.default_rate > 5 ? 'critical' : pool.default_rate > 2 ? 'warning' : 'healthy'
  }));

  // Working capital impact
  const totalCapitalUnlocked = networkPools.reduce((sum, p) => sum + Number(p.total_financed || 0), 0);
  const totalTimesSaved = networkCascades.reduce((sum, c) => sum + (c.total_time_saved_days || 0), 0);
  const totalCashAccelerated = networkPools.reduce((sum, p) => sum + Number(p.total_paid_back || 0), 0);

  if (error) {
    return (
      <div className={s.page}>
        <div className={s.header}>
          <h1>{TITLE}</h1>
          <p className={s.line}>{LINE}</p>
        </div>
        <ErrorNotice title="Failed to load" message={error} onRetry={load} />
      </div>
    );
  }

  return (
    <div className={s.page}>
      <div className={s.header}>
        <div>
          <h1>{TITLE}</h1>
          <p className={s.line}>{LINE}</p>
        </div>
        {canEdit && (
          <Button
            onClick={() => setShowNewPool(true)}
            variant="primary"
          >
            + Create Pool
          </Button>
        )}
      </div>

      {/* Network selector */}
      {networks.length > 0 && (
        <div className={s.selector}>
          <label>Supply Chain Network</label>
          <select
            value={selectedNetwork}
            onChange={(e) => setSelectedNetwork(e.target.value)}
            disabled={!canEdit}
          >
            {networks.map(n => (
              <option key={n.id} value={n.id}>{n.name}</option>
            ))}
          </select>
        </div>
      )}

      {/* Key Working Capital Metrics */}
      <div className={s.stats}>
        <Stat
          label="Capital Unlocked"
          value={money(totalCapitalUnlocked, 'USD')}
          note={`via ${networkPools.length} financing pool${networkPools.length !== 1 ? 's' : ''}`}
        />
        <Stat
          label="Days Accelerated"
          value={`${totalTimesSaved} days`}
          note="time saved across all payment cascades"
        />
        <Stat
          label="Cash Circulating"
          value={money(totalCashAccelerated, 'USD')}
          note="paid back and recycled through pools"
        />
        <Stat
          label="Cascading Payments"
          value={networkCascades.filter(c => c.cascade_stage === 'in_progress').length}
          note="payment cascades currently flowing through tiers"
        />
      </div>

      {/* New pool form */}
      {showNewPool && canEdit && (
        <Card className={s.form}>
          <h3>Create New Financing Pool</h3>
          <form onSubmit={handleCreatePool}>
            <div className={s.formRow}>
              <label>
                Pool Name*
                <input
                  type="text"
                  value={poolForm.name}
                  onChange={(e) => setPoolForm({...poolForm, name: e.target.value})}
                  placeholder="e.g., Q1 2026 Working Capital"
                  required
                />
              </label>
            </div>

            <div className={s.formRow}>
              <label>
                Total Capacity*
                <input
                  type="number"
                  step="0.01"
                  value={poolForm.total_capacity}
                  onChange={(e) => setPoolForm({...poolForm, total_capacity: e.target.value})}
                  placeholder="e.g., 1000000"
                  required
                />
              </label>
              <label>
                Base Discount Rate (%)
                <input
                  type="number"
                  step="0.1"
                  min="0.5"
                  max="5"
                  value={poolForm.base_discount_rate}
                  onChange={(e) => setPoolForm({...poolForm, base_discount_rate: e.target.value})}
                />
              </label>
            </div>

            <div className={s.formActions}>
              <Button type="submit" variant="primary">Create Pool</Button>
              <Button
                type="button"
                variant="secondary"
                onClick={() => setShowNewPool(false)}
              >
                Cancel
              </Button>
            </div>
          </form>
        </Card>
      )}

      {/* Financing Pools */}
      {networkPools.length === 0 ? (
        <EmptyState
          title="No financing pools yet"
          message="Create a financing pool to unlock working capital and accelerate payments through your supply chain."
          action={canEdit ? { label: 'Create Your First Pool', onClick: () => setShowNewPool(true) } : undefined}
        />
      ) : (
        <Card>
          <h3>Financing Pools</h3>
          <div className={s.poolsGrid}>
            {poolMetrics.map(pool => (
              <div key={pool.id} className={s.poolCard}>
                <div className={s.poolHeader}>
                  <h4>{pool.name}</h4>
                  <span
                    className={s.badge}
                    style={{
                      backgroundColor: pool.health === 'critical' ? '#ef4444' : pool.health === 'warning' ? '#f59e0b' : '#10b981'
                    }}
                  >
                    {pool.health}
                  </span>
                </div>

                <div className={s.poolStats}>
                  <div>
                    <label>Capacity</label>
                    <div>{money(Number(pool.total_capacity), 'USD')}</div>
                  </div>
                  <div>
                    <label>Available</label>
                    <div>{money(Number(pool.available_balance), 'USD')}</div>
                  </div>
                  <div>
                    <label>Utilization</label>
                    <div>{pool.utilizationRate.toFixed(1)}%</div>
                  </div>
                  <div>
                    <label>Discount Rate</label>
                    <div>{pool.base_discount_rate}%</div>
                  </div>
                </div>

                <div className={s.meterContainer}>
                  <Meter
                    value={pool.utilizationRate}
                    label="Pool Utilization"
                    min={0}
                    max={100}
                  />
                </div>

                <div className={s.poolPerformance}>
                  <div>
                    <label>Total Financed</label>
                    <div>{money(Number(pool.total_financed || 0), 'USD')}</div>
                  </div>
                  <div>
                    <label>Paid Back</label>
                    <div>{money(Number(pool.total_paid_back || 0), 'USD')}</div>
                  </div>
                  <div>
                    <label>Defaults</label>
                    <div>{pool.default_count}</div>
                  </div>
                  <div>
                    <label>Default Rate</label>
                    <div>{pool.default_rate?.toFixed(2)}%</div>
                  </div>
                </div>
              </div>
            ))}
          </div>
        </Card>
      )}

      {/* Payment Cascades */}
      {networkCascades.length > 0 && (
        <Card>
          <h3>Payment Cascades</h3>
          <Table>
            <thead>
              <tr>
                <th>Cascade ID</th>
                <th>Total Amount</th>
                <th>Tiers</th>
                <th>Stage</th>
                <th>Days Saved</th>
                <th>ROI</th>
                <th>Success Rate</th>
              </tr>
            </thead>
            <tbody>
              {networkCascades.map(cascade => (
                <tr key={cascade.id}>
                  <td>{cascade.cascade_name}</td>
                  <td>{money(Number(cascade.total_cascade_amount), 'USD')}</td>
                  <td>{cascade.total_tiers}</td>
                  <td>
                    <span className={s.badge}>
                      {cascade.cascade_stage}
                    </span>
                  </td>
                  <td>{cascade.total_time_saved_days}</td>
                  <td>{cascade.roi_percentage ? `${cascade.roi_percentage.toFixed(2)}%` : '-'}</td>
                  <td>{cascade.success_rate?.toFixed(1)}%</td>
                </tr>
              ))}
            </tbody>
          </Table>
        </Card>
      )}

      {/* Working Capital Impact Summary */}
      {summary && (
        <Card>
          <h3>Working Capital Impact</h3>
          <div className={s.summary}>
            <div className={s.summaryItem}>
              <label>Total Invoices Financed</label>
              <div className={s.metric}>{summary.total_invoices || 0}</div>
            </div>
            <div className={s.summaryItem}>
              <label>Average Days Saved</label>
              <div className={s.metric}>{summary.avg_days_saved?.toFixed(1) || 0} days</div>
            </div>
            <div className={s.summaryItem}>
              <label>Estimated Working Capital Freed</label>
              <div className={s.metric}>{money(summary.working_capital_freed || 0, 'USD')}</div>
            </div>
            <div className={s.summaryItem}>
              <label>Portfolio Default Rate</label>
              <div className={s.metric}>{summary.default_rate?.toFixed(2) || 0}%</div>
            </div>
          </div>
        </Card>
      )}

      {/* Performance Legend */}
      <Card className={s.legend}>
        <h4>How It Works</h4>
        <ul>
          <li><strong>Instant Financing:</strong> Invoices approved within 24 hours for fast processing</li>
          <li><strong>2-Day Payment:</strong> Suppliers get paid in 2 days instead of standard 60-day terms</li>
          <li><strong>1-2% Discount:</strong> Finance discount incentivizes early invoice submission</li>
          <li><strong>Cascade Payments:</strong> Payment flows automatically through all supplier tiers</li>
          <li><strong>Working Capital Freed:</strong> Cash available for operations instead of tied up in payables</li>
        </ul>
      </Card>
    </div>
  );
}
