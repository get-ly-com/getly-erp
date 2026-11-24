import { useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { rpc } from '@/lib/db';
import Drawer from '@/components/Drawer';
import k from '@/styles/accounting.module.css';

interface EarlyPayOpportunity {
  bill_id: string;
  bill_number: string;
  vendor_name: string;
  amount: number;
  due_date: string;
  discount_percent: number;
  discount_days: number;
  discount_amount: number;
  days_until_due: number;
  can_take_discount: boolean;
  annual_rate: number;
}

export default function EarlyPayDiscounts() {
  return <AppShell><EarlyPayDiscountsApp /></AppShell>;
}

function EarlyPayDiscountsApp() {
  const [opportunities, setOpportunities] = useState<EarlyPayOpportunity[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [selectedOpp, setSelectedOpp] = useState<EarlyPayOpportunity | null>(null);
  const [sortBy, setSortBy] = useState<'rate' | 'discount' | 'vendor'>('rate');

  useEffect(() => {
    loadData();
  }, []);

  const loadData = async () => {
    try {
      setLoading(true);
      const result = await rpc<EarlyPayOpportunity[]>('accounting', 'get_early_pay_opportunities', {});
      setOpportunities(result || []);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  const sorted = [...opportunities].sort((a, b) => {
    switch (sortBy) {
      case 'rate':
        return Number(b.annual_rate || 0) - Number(a.annual_rate || 0);
      case 'discount':
        return Number(b.discount_amount || 0) - Number(a.discount_amount || 0);
      case 'vendor':
        return a.vendor_name.localeCompare(b.vendor_name);
      default:
        return 0;
    }
  });

  const totalDiscounts = opportunities.reduce((sum, opp) => sum + Number(opp.discount_amount || 0), 0);
  const canTake = opportunities.filter(opp => opp.can_take_discount);
  const totalAvailable = canTake.reduce((sum, opp) => sum + Number(opp.discount_amount || 0), 0);
  const totalSpend = opportunities.reduce((sum, opp) => sum + Number(opp.amount || 0), 0);

  const stats = {
    totalBills: opportunities.length,
    withDiscounts: opportunities.filter(opp => opp.discount_percent > 0).length,
    activeOpportunities: canTake.length,
    totalDiscountValue: totalDiscounts,
    availableNow: totalAvailable,
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead
        title="Early Payment Discounts"
        line="Spot high-value early-pay opportunities. Know what it costs to miss them and what it earns to take them."
      />

      {error && <ErrorNotice message={error} onRetry={loadData} />}

      {!loading && opportunities.length > 0 && (
        <>
          <div className={k.statRow}>
            <div className={k.stat}>
              <span className="muted small">Total bill value</span>
              <span className={k.amount}>{money(totalSpend)}</span>
              <span className="muted small">{stats.totalBills} bills</span>
            </div>
            <div className={k.stat}>
              <span className="muted small">Bills with discounts</span>
              <span className={k.amount}>{stats.withDiscounts}</span>
              <span className="muted small">Total value {money(totalDiscounts)}</span>
            </div>
            <div className={k.stat}>
              <span className="muted small">Can take now</span>
              <span className={k.amount} style={{ color: 'var(--accent)' }}>{stats.activeOpportunities}</span>
              <span className="muted small">Worth {money(totalAvailable)}</span>
            </div>
          </div>

          {canTake.length > 0 && (
            <div className={`card ${k.attention}`} role="note">
              <strong>{canTake.length} discounts available today</strong>
              <p>You can capture {money(totalAvailable)} in discounts by paying early on {canTake.length} bills.</p>
            </div>
          )}

          <div className={k.toolbar}>
            <label>
              <span className="muted small">Sort by</span>
              <select value={sortBy} onChange={(e) => setSortBy(e.target.value as any)}>
                <option value="rate">Annual return %</option>
                <option value="discount">Discount amount</option>
                <option value="vendor">Vendor name</option>
              </select>
            </label>
          </div>
        </>
      )}

      {loading ? (
        <SkeletonTable rows={8} columns={7} />
      ) : opportunities.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="accounting"
            title="No early-pay opportunities yet"
            line="Create bills with early-pay discount terms to see opportunities here."
            action={{ label: 'Go to bills', href: '/dashboard/accounting/bills' }}
          />
        </div>
      ) : sorted.length === 0 ? (
        <EmptyState
          icon="search"
          title="No bills match"
          line="Try another sort option."
        />
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th>Bill & vendor</th>
                <th className="num">Amount</th>
                <th className="num">Discount</th>
                <th className="num">Due date</th>
                <th className="num">Annual rate %</th>
                <th style={{ width: '1%' }} />
              </tr>
            </thead>
            <tbody>
              {sorted.map((opp) => (
                <tr
                  key={opp.bill_id}
                  onClick={() => setSelectedOpp(opp)}
                  style={{ cursor: 'pointer' }}
                  aria-label={`Open ${opp.bill_number}`}
                  tabIndex={0}
                  onKeyDown={(e) => {
                    if (e.key === 'Enter' || e.key === ' ') {
                      e.preventDefault();
                      setSelectedOpp(opp);
                    }
                  }}
                >
                  <td>
                    <span className={k.title}>{opp.bill_number}</span>
                    <span className={k.sub}>{opp.vendor_name}</span>
                  </td>
                  <td className="num">{money(opp.amount)}</td>
                  <td className="num">
                    <strong className={opp.can_take_discount ? '' : 'muted'}>
                      {opp.discount_percent}% = {money(opp.discount_amount)}
                    </strong>
                    <span className={k.sub}>Pay in {opp.discount_days} days</span>
                  </td>
                  <td className="num">
                    <span className={opp.can_take_discount ? 'accent' : ''}>
                      {new Date(opp.due_date).toLocaleDateString()}
                    </span>
                  </td>
                  <td className="num">
                    <strong
                      className={
                        Number(opp.annual_rate) >= 20
                          ? 'danger'
                          : Number(opp.annual_rate) >= 10
                          ? 'warning'
                          : ''
                      }
                    >
                      {opp.annual_rate.toFixed(1)}%
                    </strong>
                  </td>
                  <td>
                    {opp.can_take_discount && (
                      <span className="badge accent">Act now</span>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {selectedOpp && (
        <EarlyPayDrawer
          opp={selectedOpp}
          onClose={() => setSelectedOpp(null)}
        />
      )}
    </div>
  );
}

function EarlyPayDrawer({ opp, onClose }: { opp: EarlyPayOpportunity; onClose: () => void }) {
  const [savings, setSavings] = useState<string>('');
  const daysToQualify = opp.discount_days;
  const standardPayDays = new Date(opp.due_date).getTime() - new Date(today()).getTime();
  const daysEarlyNeeded = Math.ceil(standardPayDays / (1000 * 60 * 60 * 24)) - daysToQualify;

  const earlyPayDate = new Date();
  earlyPayDate.setDate(earlyPayDate.getDate() + daysToQualify);

  return (
    <Drawer
      open={!!opp}
      title={opp.bill_number}
      subtitle={opp.vendor_name}
      onClose={onClose}
      footer={
        opp.can_take_discount && (
          <button className="primary" onClick={onClose}>
            Pay now for discount
          </button>
        )
      }
    >
      <dl className="stack">
        <div>
          <dt className="muted small">Amount</dt>
          <dd className={k.amount}>{money(opp.amount)}</dd>
        </div>

        <div>
          <dt className="muted small">Regular due date</dt>
          <dd>{new Date(opp.due_date).toLocaleDateString()}</dd>
        </div>

        <div>
          <dt className="muted small">Early payment discount</dt>
          <dd>
            <strong>{opp.discount_percent}%</strong>
            {' = '}
            <strong className={opp.can_take_discount ? 'accent' : ''}>{money(opp.discount_amount)}</strong>
          </dd>
        </div>

        <div>
          <dt className="muted small">Pay by this date</dt>
          <dd>
            {earlyPayDate.toLocaleDateString()}
            {' '}
            <span className={opp.can_take_discount ? 'accent' : 'muted'}>
              ({daysToQualify} days from today)
            </span>
          </dd>
        </div>

        <div>
          <dt className="muted small">Amount after discount</dt>
          <dd>
            <strong>{money(Number(opp.amount) - Number(opp.discount_amount))}</strong>
          </dd>
        </div>

        <div className={opp.can_take_discount ? 'accent' : 'muted'}>
          <dt className="muted small">Days early to pay</dt>
          <dd>
            {daysEarlyNeeded} days
            {opp.can_take_discount && (
              <span className={k.sub}>You have this many days to decide</span>
            )}
          </dd>
        </div>

        <div>
          <dt className="muted small">Annualized rate if taken</dt>
          <dd>
            <strong
              className={
                Number(opp.annual_rate) >= 20
                  ? 'danger'
                  : Number(opp.annual_rate) >= 10
                  ? 'warning'
                  : 'accent'
              }
            >
              {opp.annual_rate.toFixed(1)}% per year
            </strong>
            <span className={k.sub}>This is what you earn by paying early instead of on regular due date</span>
          </dd>
        </div>

        {opp.can_take_discount && (
          <div className="accent">
            <dt className="muted small">Status</dt>
            <dd>
              <span className="badge accent">Discount available now</span>
            </dd>
          </div>
        )}

        {!opp.can_take_discount && (
          <div className="muted">
            <dt className="muted small">Status</dt>
            <dd>
              <span className="badge">Discount expired</span>
            </dd>
          </div>
        )}
      </dl>
    </Drawer>
  );
}
