import { useState, useEffect } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import Link from 'next/link';

export default function PricingManagement() {
  return <AppShell><PricingManagementApp /></AppShell>;
}

type PricingTier = {
  id: string;
  country_code: string;
  plan_key: string;
  local_currency: string;
  local_price: number;
  ppp_multiplier: number;
  region: string;
  apply_to_attach_modules: boolean;
  apply_to_transaction_upgrades: boolean;
  created_at: string;
  updated_at: string;
};

type PricingChange = {
  id: string;
  country_code: string;
  plan_key: string;
  old_price: number;
  old_currency: string;
  new_price: number;
  new_currency: string;
  old_ppp_multiplier: number;
  new_ppp_multiplier: number;
  changed_by: string;
  change_reason: string;
  impact_percent: number;
  created_at: string;
};

type ConversionMetric = {
  region: string;
  ppp_multiplier: number;
  total_signups: number;
  paid_subscribers: number;
  conversion_rate: number;
};

type LtvMetric = {
  region: string;
  ppp_multiplier: number;
  total_subscribers: number;
  avg_lifetime_value_usd: number;
  avg_mrr_local_currency: number;
  currency_code: string;
};

type RevenueMetric = {
  region: string;
  ppp_multiplier: number;
  total_mrrlocal: number;
  total_mrr_usd: number;
  total_arr_usd: number;
};

type AdminUser = {
  user_id: string;
  email: string;
  display_name?: string;
};

const REGIONS = ['middle-east', 'us-eu', 'asia-pacific', 'africa'];
const PLANS = ['free', 'starter', 'pro', 'enterprise'];
const CHANGE_REASONS = [
  'Economic downturn',
  'Competitive pressure',
  'Cost increase',
  'Local market test',
  'Currency adjustment',
  'Custom'
];

const TIER_LABELS: Record<string, string> = {
  free: 'Free',
  starter: 'Starter',
  pro: 'Professional',
  enterprise: 'Enterprise'
};

function formatCurrency(amount: number, currency: string): string {
  if (currency === 'USD') return `$${amount.toFixed(2)}`;
  if (currency === 'AED') return `${amount.toFixed(2)} AED`;
  if (currency === 'INR') return `₹${amount.toFixed(0)}`;
  if (currency === 'GBP') return `£${amount.toFixed(2)}`;
  if (currency === 'EUR') return `€${amount.toFixed(2)}`;
  return `${amount.toFixed(2)} ${currency}`;
}

function PricingManagementApp() {
  const account = useAccount();
  const { busy, run } = useSubmit();
  const [pricingTiers, setPricingTiers] = useState<PricingTier[] | null>(null);
  const [auditLog, setAuditLog] = useState<PricingChange[]>([]);
  const [conversionMetrics, setConversionMetrics] = useState<ConversionMetric[] | null>(null);
  const [ltvMetrics, setLtvMetrics] = useState<LtvMetric[] | null>(null);
  const [revenueMetrics, setRevenueMetrics] = useState<RevenueMetric[] | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'pricing' | 'changes' | 'analytics'>('pricing');
  const [filterCountry, setFilterCountry] = useState('');
  const [filterRegion, setFilterRegion] = useState('');
  const [sortBy, setSortBy] = useState<'country' | 'ppp' | 'price'>('country');
  const [sortDesc, setSortDesc] = useState(false);

  // Form state for new pricing change
  const [formCountry, setFormCountry] = useState('');
  const [formPlan, setFormPlan] = useState('starter');
  const [formNewPrice, setFormNewPrice] = useState('');
  const [formNewPpp, setFormNewPpp] = useState('1.0');
  const [formReason, setFormReason] = useState('');
  const [formReasonCustom, setFormReasonCustom] = useState('');
  const [formImpactPercent, setFormImpactPercent] = useState('');

  const canManage = !!account?.isManager;

  const loadData = async () => {
    try {
      setError('');
      // Load pricing tiers
      const tiers = await rpc<PricingTier[]>('sysadmin', 'read_pricing_tiers') || [];
      setPricingTiers(tiers);

      // Load audit log
      const changes = await rpc<PricingChange[]>('sysadmin', 'read_pricing_audit_log', {
        p_limit: 100,
        p_offset: 0
      }) || [];
      setAuditLog(changes);

      // Load analytics
      const conversions = await rpc<ConversionMetric[]>('sysadmin', 'get_conversion_by_tier') || [];
      setConversionMetrics(conversions);

      const ltv = await rpc<LtvMetric[]>('sysadmin', 'get_ltv_by_tier') || [];
      setLtvMetrics(ltv);

      const revenue = await rpc<RevenueMetric[]>('sysadmin', 'get_revenue_by_tier') || [];
      setRevenueMetrics(revenue);
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    loadData();
  }, []);

  const filteredTiers = (pricingTiers || [])
    .filter(t => !filterCountry || t.country_code === filterCountry)
    .filter(t => !filterRegion || t.region === filterRegion)
    .sort((a, b) => {
      let cmp = 0;
      if (sortBy === 'country') cmp = a.country_code.localeCompare(b.country_code);
      else if (sortBy === 'ppp') cmp = a.ppp_multiplier - b.ppp_multiplier;
      else if (sortBy === 'price') cmp = a.local_price - b.local_price;
      return sortDesc ? -cmp : cmp;
    });

  const countriesInTiers = Array.from(new Set(pricingTiers?.map(t => t.country_code) || [])).sort();
  const regions = Array.from(new Set(pricingTiers?.map(t => t.region) || []));

  const handleUpdatePrice = (tier: PricingTier, newPrice: number) => run(async () => {
    if (tier.plan_key === 'free') {
      toast.error('Cannot change free plan pricing');
      return;
    }

    const confirmed = await confirmDialog({
      title: `Update ${tier.country_code} ${TIER_LABELS[tier.plan_key]} pricing`,
      detail: `Change from ${formatCurrency(tier.local_price, tier.local_currency)} to ${formatCurrency(newPrice, tier.local_currency)}?`,
      action: 'Update',
      danger: false
    });

    if (!confirmed) return;

    try {
      const result = await rpc<{ audit_id: string }>(
        'sysadmin',
        'record_pricing_change',
        {
          p_country_code: tier.country_code,
          p_plan_key: tier.plan_key,
          p_new_price: newPrice,
          p_new_currency: tier.local_currency,
          p_new_ppp_multiplier: tier.ppp_multiplier,
          p_change_reason: 'Admin inline edit',
          p_impact_percent: null
        }
      );
      toast.success(`Price updated for ${tier.country_code} ${TIER_LABELS[tier.plan_key]}`, {
        detail: `Audit ID: ${result?.audit_id}`
      });
      await loadData();
    } catch (err: any) {
      toast.error('Could not update price', { detail: err.message });
    }
  });

  const handleUpdatePpp = (tier: PricingTier, newPpp: number) => run(async () => {
    if (newPpp < 0.05 || newPpp > 1.0) {
      toast.error('PPP multiplier must be between 0.05 and 1.0');
      return;
    }

    const confirmed = await confirmDialog({
      title: `Update ${tier.country_code} ${TIER_LABELS[tier.plan_key]} PPP multiplier`,
      detail: `Change from ${tier.ppp_multiplier.toFixed(2)}x to ${newPpp.toFixed(2)}x?`,
      action: 'Update',
      danger: false
    });

    if (!confirmed) return;

    try {
      const result = await rpc<{ audit_id: string }>(
        'sysadmin',
        'record_pricing_change',
        {
          p_country_code: tier.country_code,
          p_plan_key: tier.plan_key,
          p_new_price: tier.local_price,
          p_new_currency: tier.local_currency,
          p_new_ppp_multiplier: newPpp,
          p_change_reason: 'Admin PPP adjustment',
          p_impact_percent: null
        }
      );
      toast.success(`PPP updated for ${tier.country_code}`, {
        detail: `Audit ID: ${result?.audit_id}`
      });
      await loadData();
    } catch (err: any) {
      toast.error('Could not update PPP', { detail: err.message });
    }
  });

  const handleRecordPriceChange = run(async () => {
    if (!formCountry || !formNewPrice || !formReason) {
      toast.error('Please fill in all required fields');
      return;
    }

    const finalReason = formReason === 'Custom' ? formReasonCustom : formReason;
    if (!finalReason) {
      toast.error('Please provide a change reason');
      return;
    }

    const newPpp = parseFloat(formNewPpp);
    if (newPpp < 0.05 || newPpp > 1.0) {
      toast.error('PPP multiplier must be between 0.05 and 1.0');
      return;
    }

    const newPrice = parseFloat(formNewPrice);
    if (newPrice < 0) {
      toast.error('Price cannot be negative');
      return;
    }

    const affectedSubs = pricingTiers?.filter(
      t => t.country_code === formCountry && t.plan_key === formPlan
    ).length || 0;

    const confirmed = await confirmDialog({
      title: 'Record pricing change',
      detail: `This will affect pricing for ${formCountry} ${TIER_LABELS[formPlan]} tier (${affectedSubs} affected). Reason: "${finalReason}". Proceed?`,
      action: 'Record change',
      danger: false
    });

    if (!confirmed) return;

    try {
      const result = await rpc<{ audit_id: string }>(
        'sysadmin',
        'record_pricing_change',
        {
          p_country_code: formCountry,
          p_plan_key: formPlan,
          p_new_price: newPrice,
          p_new_currency: pricingTiers?.find(t => t.country_code === formCountry && t.plan_key === formPlan)?.local_currency || 'USD',
          p_new_ppp_multiplier: newPpp,
          p_change_reason: finalReason,
          p_impact_percent: formImpactPercent ? parseFloat(formImpactPercent) : null
        }
      );

      toast.success('Pricing change recorded', {
        detail: `Audit ID: ${result?.audit_id}`
      });

      // Reset form
      setFormCountry('');
      setFormPlan('starter');
      setFormNewPrice('');
      setFormNewPpp('1.0');
      setFormReason('');
      setFormReasonCustom('');
      setFormImpactPercent('');

      await loadData();
    } catch (err: any) {
      toast.error('Could not record pricing change', { detail: err.message });
    }
  });

  const handleExportAudit = () => {
    const csv = [
      ['Country', 'Plan', 'Old Price', 'Old Currency', 'New Price', 'New Currency', 'Old PPP', 'New PPP', 'Reason', 'Impact %', 'Changed At'].join(','),
      ...auditLog.map(change =>
        [
          change.country_code,
          change.plan_key,
          change.old_price,
          change.old_currency,
          change.new_price,
          change.new_currency,
          change.old_ppp_multiplier,
          change.new_ppp_multiplier,
          `"${change.change_reason}"`,
          change.impact_percent,
          formatDate(change.created_at)
        ].join(',')
      )
    ].join('\n');

    const blob = new Blob([csv], { type: 'text/csv' });
    const url = window.URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `pricing-audit-${new Date().toISOString().split('T')[0]}.csv`;
    a.click();
    window.URL.revokeObjectURL(url);
  };

  if (!canManage) {
    return (
      <div className="stack">
        <ErrorNotice
          title="Access denied"
          message="Only managers can access pricing management"
        />
      </div>
    );
  }

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>PPP Pricing Management</h1>
          <p className="muted">Manage Purchasing Power Parity pricing across regions. All changes are audited and lock users to their initial tier.</p>
        </div>
      </div>

      {error && <ErrorNotice title="Load error" message={error} onRetry={loadData} />}

      {/* Stats Cards */}
      {!pricingTiers || !conversionMetrics || !ltvMetrics || !revenueMetrics ? (
        <SkeletonStats count={3} />
      ) : (
        <div className="stats">
          <div className="card">
            <span className="stat-label">Total Countries</span>
            <span className="stat-value">{countriesInTiers.length}</span>
            <span className="muted">{pricingTiers.length} pricing tiers</span>
          </div>
          <div className="card">
            <span className="stat-label">Recent Changes</span>
            <span className="stat-value">{auditLog.slice(0, 7).length}</span>
            <span className="muted">Last 7 days</span>
          </div>
          <div className="card">
            <span className="stat-label">Avg Conversion</span>
            <span className="stat-value">
              {conversionMetrics.length > 0
                ? (conversionMetrics.reduce((sum, m) => sum + m.conversion_rate, 0) / conversionMetrics.length).toFixed(1)
                : '0'}%
            </span>
            <span className="muted">Across all tiers</span>
          </div>
        </div>
      )}

      {/* Tab navigation */}
      <div className={styles.filters} style={{ gap: '0.5rem' }}>
        <div style={{ display: 'flex', gap: '0.25rem' }}>
          {(['pricing', 'changes', 'analytics'] as const).map(tabId => (
            <button
              key={tabId}
              type="button"
              className={`small ${tab === tabId ? 'primary' : 'ghost'}`}
              aria-pressed={tab === tabId}
              onClick={() => setTab(tabId)}
            >
              {tabId === 'pricing' && 'Pricing Table'}
              {tabId === 'changes' && 'Audit Log'}
              {tabId === 'analytics' && 'Analytics'}
            </button>
          ))}
        </div>
      </div>

      {/* TAB: PRICING TABLE */}
      {tab === 'pricing' && (
        <div className="stack">
          {/* Price Change Form */}
          <div className="card">
            <div className={styles.head}>
              <div>
                <h2>Record Pricing Change</h2>
                <p className="muted small">Update pricing and PPP multiplier. All changes are logged with audit trail.</p>
              </div>
            </div>
            <form
              onSubmit={(e) => {
                e.preventDefault();
                handleRecordPriceChange();
              }}
              style={{
                display: 'grid',
                gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))',
                gap: '1rem'
              }}
            >
              <div>
                <label htmlFor="form-country">Country *</label>
                <select
                  id="form-country"
                  value={formCountry}
                  onChange={(e) => setFormCountry(e.target.value)}
                  required
                >
                  <option value="">Select country</option>
                  {countriesInTiers.map(country => (
                    <optgroup key={`group-${regions.find(r => pricingTiers?.find(t => t.country_code === country && t.region === r))}`}
                      label={regions.find(r => pricingTiers?.find(t => t.country_code === country && t.region === r)) || 'Other'}>
                      <option value={country}>{country}</option>
                    </optgroup>
                  ))}
                </select>
              </div>

              <div>
                <label htmlFor="form-plan">Plan *</label>
                <select
                  id="form-plan"
                  value={formPlan}
                  onChange={(e) => setFormPlan(e.target.value)}
                  required
                  disabled={formCountry === ''}
                >
                  {PLANS.map(plan => (
                    <option key={plan} value={plan}>
                      {TIER_LABELS[plan]}
                    </option>
                  ))}
                </select>
              </div>

              <div>
                <label htmlFor="form-new-price">New Price *</label>
                <input
                  id="form-new-price"
                  type="number"
                  step="0.01"
                  min="0"
                  value={formNewPrice}
                  onChange={(e) => setFormNewPrice(e.target.value)}
                  placeholder="0.00"
                  required
                />
              </div>

              <div>
                <label htmlFor="form-new-ppp">PPP Multiplier (0.05-1.0) *</label>
                <input
                  id="form-new-ppp"
                  type="number"
                  step="0.01"
                  min="0.05"
                  max="1.0"
                  value={formNewPpp}
                  onChange={(e) => setFormNewPpp(e.target.value)}
                  required
                />
              </div>

              <div>
                <label htmlFor="form-reason">Reason for Change *</label>
                <select
                  id="form-reason"
                  value={formReason}
                  onChange={(e) => setFormReason(e.target.value)}
                  required
                >
                  <option value="">Select reason</option>
                  {CHANGE_REASONS.map(reason => (
                    <option key={reason} value={reason}>{reason}</option>
                  ))}
                </select>
              </div>

              {formReason === 'Custom' && (
                <div>
                  <label htmlFor="form-reason-custom">Custom Reason *</label>
                  <input
                    id="form-reason-custom"
                    type="text"
                    value={formReasonCustom}
                    onChange={(e) => setFormReasonCustom(e.target.value)}
                    placeholder="Explain the reason"
                    required
                  />
                </div>
              )}

              <div>
                <label htmlFor="form-impact">Estimated Impact (%)</label>
                <input
                  id="form-impact"
                  type="number"
                  step="0.1"
                  value={formImpactPercent}
                  onChange={(e) => setFormImpactPercent(e.target.value)}
                  placeholder="e.g., -5 for 5% signup loss"
                />
              </div>

              <div style={{ gridColumn: '1 / -1' }}>
                <button type="submit" className="primary" disabled={busy || !formCountry || !formNewPrice || !formReason}>
                  {busy ? 'Recording...' : 'Record Change'}
                </button>
              </div>
            </form>
          </div>

          {/* Pricing Table */}
          <div className="card">
            <div className={styles.head}>
              <div>
                <h2>Pricing Tiers</h2>
                <p className="muted small">Sortable and filterable by country, region, and PPP multiplier.</p>
              </div>
              <div style={{ display: 'flex', gap: '0.5rem', alignItems: 'flex-start' }}>
                <select
                  value={filterCountry}
                  onChange={(e) => setFilterCountry(e.target.value)}
                  style={{ padding: '0.5rem' }}
                >
                  <option value="">All countries</option>
                  {countriesInTiers.map(country => (
                    <option key={country} value={country}>{country}</option>
                  ))}
                </select>
                <select
                  value={filterRegion}
                  onChange={(e) => setFilterRegion(e.target.value)}
                  style={{ padding: '0.5rem' }}
                >
                  <option value="">All regions</option>
                  {regions.sort().map(region => (
                    <option key={region} value={region}>{region}</option>
                  ))}
                </select>
              </div>
            </div>

            <div style={{ overflowX: 'auto' }}>
              <table style={{ width: '100%', borderCollapse: 'collapse', fontSize: '0.875rem' }}>
                <thead>
                  <tr style={{ borderBottom: '1px solid #e5e7eb' }}>
                    <th style={{ padding: '0.75rem', textAlign: 'left' }}>
                      <button
                        onClick={() => { setSortBy('country'); setSortDesc(sortBy === 'country' ? !sortDesc : false); }}
                        style={{ border: 'none', background: 'none', cursor: 'pointer', textDecoration: sortBy === 'country' ? 'underline' : 'none' }}
                      >
                        Country {sortBy === 'country' && (sortDesc ? '↓' : '↑')}
                      </button>
                    </th>
                    <th style={{ padding: '0.75rem', textAlign: 'left' }}>Plan</th>
                    <th style={{ padding: '0.75rem', textAlign: 'left' }}>Region</th>
                    <th style={{ padding: '0.75rem', textAlign: 'left' }}>Price</th>
                    <th style={{ padding: '0.75rem', textAlign: 'left' }}>
                      <button
                        onClick={() => { setSortBy('ppp'); setSortDesc(sortBy === 'ppp' ? !sortDesc : false); }}
                        style={{ border: 'none', background: 'none', cursor: 'pointer', textDecoration: sortBy === 'ppp' ? 'underline' : 'none' }}
                      >
                        PPP {sortBy === 'ppp' && (sortDesc ? '↓' : '↑')}
                      </button>
                    </th>
                    <th style={{ padding: '0.75rem', textAlign: 'left' }}>Apply To</th>
                    <th style={{ padding: '0.75rem', textAlign: 'left' }}>Actions</th>
                  </tr>
                </thead>
                <tbody>
                  {filteredTiers.map((tier) => (
                    <tr key={tier.id} style={{ borderBottom: '1px solid #f3f4f6' }}>
                      <td style={{ padding: '0.75rem' }}><strong>{tier.country_code}</strong></td>
                      <td style={{ padding: '0.75rem' }}>{TIER_LABELS[tier.plan_key]}</td>
                      <td style={{ padding: '0.75rem' }}><span className="badge">{tier.region}</span></td>
                      <td style={{ padding: '0.75rem' }}>
                        {tier.plan_key === 'free' ? (
                          <span>Free</span>
                        ) : (
                          <span
                            onClick={() => {
                              const newPrice = prompt(
                                `New price (${tier.local_currency}):`,
                                tier.local_price.toString()
                              );
                              if (newPrice !== null) {
                                handleUpdatePrice(tier, parseFloat(newPrice));
                              }
                            }}
                            style={{ cursor: 'pointer', textDecoration: 'underline' }}
                          >
                            {formatCurrency(tier.local_price, tier.local_currency)}
                          </span>
                        )}
                      </td>
                      <td style={{ padding: '0.75rem' }}>
                        <span
                          onClick={() => {
                            const newPpp = prompt('New PPP multiplier (0.05-1.0):', tier.ppp_multiplier.toFixed(2));
                            if (newPpp !== null) {
                              handleUpdatePpp(tier, parseFloat(newPpp));
                            }
                          }}
                          style={{ cursor: 'pointer', textDecoration: 'underline', fontWeight: 'bold' }}
                        >
                          {tier.ppp_multiplier.toFixed(2)}x
                        </span>
                      </td>
                      <td style={{ padding: '0.75rem' }}>
                        <div style={{ display: 'flex', gap: '0.25rem', flexWrap: 'wrap' }}>
                          {tier.apply_to_attach_modules && <span className="badge small">Modules</span>}
                          {tier.apply_to_transaction_upgrades && <span className="badge small">Transactions</span>}
                          {!tier.apply_to_attach_modules && !tier.apply_to_transaction_upgrades && (
                            <span className="muted small">Base only</span>
                          )}
                        </div>
                      </td>
                      <td style={{ padding: '0.75rem' }}>
                        <Link href={`/saas/platform/pricing-management?edit=${tier.id}`}>
                          <button className="ghost small" aria-label={`Edit ${tier.country_code} ${TIER_LABELS[tier.plan_key]}`}>
                            Edit
                          </button>
                        </Link>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>

            {filteredTiers.length === 0 && (
              <EmptyState icon="chart" title="No pricing tiers match" line="Adjust your filters to see pricing data" />
            )}
          </div>
        </div>
      )}

      {/* TAB: AUDIT LOG */}
      {tab === 'changes' && (
        <div className="stack">
          <div className="card">
            <div className={styles.head}>
              <div>
                <h2>Pricing Audit Log</h2>
                <p className="muted small">All pricing changes with admin, reason, and impact estimates.</p>
              </div>
              <button className="secondary small" onClick={handleExportAudit}>
                Export CSV
              </button>
            </div>

            {auditLog.length === 0 ? (
              <EmptyState icon="audit" title="No pricing changes yet" line="Changes will appear here as pricing is updated" />
            ) : (
              <div style={{ overflowX: 'auto' }}>
                <table style={{ width: '100%', borderCollapse: 'collapse', fontSize: '0.875rem' }}>
                  <thead>
                    <tr style={{ borderBottom: '1px solid #e5e7eb' }}>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Date</th>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Country</th>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Plan</th>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Old → New Price</th>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Old → New PPP</th>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Reason</th>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Impact</th>
                    </tr>
                  </thead>
                  <tbody>
                    {auditLog.map((change) => (
                      <tr key={change.id} style={{ borderBottom: '1px solid #f3f4f6' }}>
                        <td style={{ padding: '0.75rem' }}>{formatDate(change.created_at)}</td>
                        <td style={{ padding: '0.75rem' }}><strong>{change.country_code}</strong></td>
                        <td style={{ padding: '0.75rem' }}>{TIER_LABELS[change.plan_key]}</td>
                        <td style={{ padding: '0.75rem' }}>
                          {change.old_price ? formatCurrency(change.old_price, change.old_currency) : 'N/A'} →{' '}
                          {formatCurrency(change.new_price, change.new_currency)}
                        </td>
                        <td style={{ padding: '0.75rem' }}>
                          {change.old_ppp_multiplier ? change.old_ppp_multiplier.toFixed(2) : 'N/A'}x →{' '}
                          {change.new_ppp_multiplier.toFixed(2)}x
                        </td>
                        <td style={{ padding: '0.75rem' }}>
                          <span title={change.change_reason} style={{ cursor: 'help' }}>
                            {change.change_reason?.substring(0, 20)}
                            {(change.change_reason?.length || 0) > 20 ? '...' : ''}
                          </span>
                        </td>
                        <td style={{ padding: '0.75rem' }}>
                          {change.impact_percent ? (
                            <span className={change.impact_percent < 0 ? 'muted' : ''}>
                              {change.impact_percent > 0 ? '+' : ''}{change.impact_percent.toFixed(1)}%
                            </span>
                          ) : (
                            'N/A'
                          )}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        </div>
      )}

      {/* TAB: ANALYTICS */}
      {tab === 'analytics' && (
        <div className="stack">
          {/* Conversion Metrics */}
          {conversionMetrics ? (
            <div className="card">
              <h2>Conversion Rate by Tier</h2>
              <p className="muted small">Signup to paid conversion for each tier (last 90 days).</p>
              <div style={{
                display: 'grid',
                gridTemplateColumns: 'repeat(auto-fit, minmax(250px, 1fr))',
                gap: '1rem',
                marginTop: '1rem'
              }}>
                {conversionMetrics.map((metric) => (
                  <div key={`conv-${metric.ppp_multiplier}`} className="card" style={{ background: '#f9fafb' }}>
                    <div style={{ marginBottom: '0.5rem' }}>
                      <span className="badge">{metric.region}</span>
                      <span style={{ marginLeft: '0.5rem', fontWeight: 'bold' }}>{metric.ppp_multiplier.toFixed(2)}x</span>
                    </div>
                    <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#10b981', marginBottom: '0.5rem' }}>
                      {metric.conversion_rate.toFixed(1)}%
                    </div>
                    <div className="muted small">
                      {metric.paid_subscribers} / {metric.total_signups} signups
                    </div>
                  </div>
                ))}
              </div>
            </div>
          ) : (
            <SkeletonStats count={4} />
          )}

          {/* LTV Metrics */}
          {ltvMetrics ? (
            <div className="card">
              <h2>Average Lifetime Value by Tier</h2>
              <p className="muted small">12-month revenue average per subscriber.</p>
              <div style={{
                display: 'grid',
                gridTemplateColumns: 'repeat(auto-fit, minmax(250px, 1fr))',
                gap: '1rem',
                marginTop: '1rem'
              }}>
                {ltvMetrics.map((metric) => (
                  <div key={`ltv-${metric.ppp_multiplier}`} className="card" style={{ background: '#f9fafb' }}>
                    <div style={{ marginBottom: '0.5rem' }}>
                      <span className="badge">{metric.region}</span>
                      <span style={{ marginLeft: '0.5rem', fontWeight: 'bold' }}>{metric.ppp_multiplier.toFixed(2)}x</span>
                    </div>
                    <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#3b82f6', marginBottom: '0.5rem' }}>
                      ${metric.avg_lifetime_value_usd.toFixed(0)}
                    </div>
                    <div className="muted small">
                      {metric.total_subscribers} subscribers
                      <br />
                      {formatCurrency(metric.avg_mrr_local_currency, metric.currency_code)} MRR
                    </div>
                  </div>
                ))}
              </div>
            </div>
          ) : (
            <SkeletonStats count={4} />
          )}

          {/* Revenue Metrics */}
          {revenueMetrics ? (
            <div className="card">
              <h2>Total Revenue by Tier</h2>
              <p className="muted small">Monthly and annual revenue per tier.</p>
              <div style={{
                display: 'grid',
                gridTemplateColumns: 'repeat(auto-fit, minmax(250px, 1fr))',
                gap: '1rem',
                marginTop: '1rem'
              }}>
                {revenueMetrics.map((metric) => (
                  <div key={`rev-${metric.ppp_multiplier}`} className="card" style={{ background: '#f9fafb' }}>
                    <div style={{ marginBottom: '0.5rem' }}>
                      <span className="badge">{metric.region}</span>
                      <span style={{ marginLeft: '0.5rem', fontWeight: 'bold' }}>{metric.ppp_multiplier.toFixed(2)}x</span>
                    </div>
                    <div style={{ marginBottom: '0.5rem' }}>
                      <div className="muted small">ARR</div>
                      <div style={{ fontSize: '1.25rem', fontWeight: 'bold', color: '#8b5cf6' }}>
                        ${metric.total_arr_usd.toFixed(0)}
                      </div>
                    </div>
                    <div className="muted small">
                      MRR: ${metric.total_mrr_usd.toFixed(0)}
                    </div>
                  </div>
                ))}
              </div>
            </div>
          ) : (
            <SkeletonStats count={4} />
          )}
        </div>
      )}
    </div>
  );
}
