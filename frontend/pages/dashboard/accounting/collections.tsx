import Link from 'next/link';
import { useState, useEffect } from 'react';
import { Amount, NameWithAvatar, PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import BrokenPayPromises from '@/components/BrokenPayPromises';
import BouncedContacts from '@/components/BouncedContacts';
import CreditReviewDue from '@/components/CreditReviewDue';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { rpc } from '@/lib/db';
import CreditTermsAdvisor from '@/components/CreditTermsAdvisor';
import PaymentPlans from '@/components/PaymentPlans';
import CustomerPaymentHabit from '@/components/CustomerPaymentHabit';
import CreditLimitAdvisor from '@/components/CreditLimitAdvisor';
import BadDebtProvision from '@/components/BadDebtProvision';
import PaymentHabitShift from '@/components/PaymentHabitShift';
import StatementGaps from '@/components/StatementGaps';

export default function Collections() {
  return <AppShell><CollectionsApp /></AppShell>;
}

function CollectionsApp() {
  const [tab, setTab] = useState<'chase' | 'promises' | 'results' | 'credit'>('chase');
  const [chaseData, setChaseData] = useState<any>(null);
  const [customerData, setCustomerData] = useState<any>(null);
  const [resultsData, setResultsData] = useState<any>(null);
  const [selectedCustomerId, setSelectedCustomerId] = useState('');
  const [error, setError] = useState('');
  const [company, setCompany] = useState('');
  const [tenantId, setTenantId] = useState('');
  const [showModal, setShowModal] = useState('');
  const [attempt, setAttempt] = useState(0);

  const load = async () => {
    try {
      const chase = await rpc<any>('accounting', 'coll_chase_list');
      setChaseData(chase);

      const results = await rpc<any>('accounting', 'coll_results');
      setResultsData(results);

      const me = await api.get('/api/me');
      setCompany(me.tenant.name);
      setTenantId(me.tenant.id || '');

      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [attempt]);

  useEffect(() => {
    if (!selectedCustomerId) {
      setCustomerData(null);
      return;
    }
    let current = true;
    rpc<any>('accounting', 'coll_customer', { p_customer: selectedCustomerId })
      .then((data) => {
        if (current) {
          setCustomerData(data);
          setError('');
        }
      })
      .catch((err) => current && setError(err.message));
    return () => {
      current = false;
    };
  }, [selectedCustomerId, attempt]);

  if (!chaseData) {
    return (
      <div className="stack">
        <AccountingNav />
        {error ? <ErrorNotice message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></>}
      </div>
    );
  }

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Collections" line="Manage credit limits, follow up on overdue invoices, track payment promises, and monitor collection performance.">
        <button onClick={() => setShowModal('settings')}>Settings</button>
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={() => setAttempt(a => a + 1)} />}

      {tenantId && <BadDebtProvision tenant={tenantId} />}
      <StatementGaps onPick={setSelectedCustomerId} />
      {company && <BouncedContacts tenant={company} />}
      <CreditReviewDue />

      <div className={k.tabsHeader}>
        <button
          className={tab === 'chase' ? k.tabActive : k.tabInactive}
          onClick={() => setTab('chase')}
        >
          Chase today
        </button>
        <button
          className={tab === 'promises' ? k.tabActive : k.tabInactive}
          onClick={() => setTab('promises')}
        >
          Promises
        </button>
        <button
          className={tab === 'results' ? k.tabActive : k.tabInactive}
          onClick={() => setTab('results')}
        >
          Results
        </button>
        <button
          className={tab === 'credit' ? k.tabActive : k.tabInactive}
          onClick={() => setTab('credit')}
        >
          Credit control
        </button>
      </div>

      {tab === 'chase' && <PaymentHabitShift />}

      {tab === 'chase' && (
        <ChaseToday
          data={chaseData}
          selectedCustomerId={selectedCustomerId}
          setSelectedCustomerId={setSelectedCustomerId}
          customerData={customerData}
          setShowModal={setShowModal}
          onRefresh={() => setAttempt(a => a + 1)}
        />
      )}

      {tab === 'chase' && <PaymentPlans rows={chaseData.rows || []} />}
      {tab === 'chase' && <CustomerPaymentHabit />}

      {tab === 'promises' && (
        <PromisesTab
          data={chaseData}
          onRefresh={() => setAttempt(a => a + 1)}
        />
      )}

      {tab === 'promises' && company && <BrokenPayPromises tenant={company} />}

      {tab === 'results' && (
        <ResultsTab data={resultsData} />
      )}

      {tab === 'credit' && (
        <>
          <CreditTab data={chaseData} onRefresh={() => setAttempt(a => a + 1)} />
          <CreditTermsAdvisor onApplied={() => setAttempt(a => a + 1)} />
        </>
      )}
      {tab === 'credit' && <CreditLimitAdvisor onApplied={() => setAttempt(a => a + 1)} />}

      {showModal === 'settings' && (
        <SettingsModal
          settings={chaseData.settings}
          onClose={() => setShowModal('')}
          onSave={() => { setAttempt(a => a + 1); setShowModal(''); }}
        />
      )}
    </div>
  );
}

function ChaseToday({ data, selectedCustomerId, setSelectedCustomerId, customerData, setShowModal, onRefresh }: any) {
  if (!data.rows || data.rows.length === 0) {
    return <EmptyState title="All caught up!" line="No customers with overdue amounts that need chasing." />;
  }

  const chasing = data.rows.filter((r: any) => !r.waiting);

  return (
    <div className="stack">
      <div className="stats">
        <div className="card">
          <div className="stat-label">To chase</div>
          <div className="stat-value">{data.totals.to_chase}</div>
        </div>
        <div className="card">
          <div className="stat-label">Overdue amount</div>
          <div className="stat-value"><Amount value={data.totals.to_chase_amount} currency={data.currency} /></div>
        </div>
        <div className="card">
          <div className="stat-label">Over 60 days</div>
          <div className="stat-value"><Amount value={data.totals.over_60} currency={data.currency} /></div>
        </div>
        <div className="card">
          <div className="stat-label">Promised open</div>
          <div className="stat-value"><Amount value={data.totals.promised_open} currency={data.currency} /></div>
        </div>
      </div>

      <table className={k.table}>
        <thead>
          <tr>
            <th>Customer</th>
            <th>Overdue</th>
            <th>Days</th>
            <th>Score</th>
            <th>Last</th>
            <th>Action</th>
          </tr>
        </thead>
        <tbody>
          {chasing.map((row: any) => (
            <tr key={row.customer_id} className={selectedCustomerId === row.customer_id ? 'selected' : ''}>
              <td><button className="ghost" onClick={() => setSelectedCustomerId(row.customer_id)}>{row.name}</button></td>
              <td><Amount value={row.overdue} currency={data.currency} /></td>
              <td>{row.oldest_days}</td>
              <td>{row.score.toFixed(0)}</td>
              <td>{row.last_at ? formatDate(row.last_at) : '—'}</td>
              <td>{row.suggested}</td>
            </tr>
          ))}
        </tbody>
      </table>

      {selectedCustomerId && customerData && (
        <CustomerDetails
          data={customerData}
          onLog={() => setShowModal('log')}
          onPromise={() => setShowModal('promise')}
          onSend={() => setShowModal('send')}
          onRefresh={onRefresh}
        />
      )}
    </div>
  );
}

function PromisesTab({ data, onRefresh }: any) {
  const promises = data.rows
    .filter((r: any) => r.open_promise)
    .map((r: any) => ({ ...r, promise: r.open_promise }));

  if (promises.length === 0) {
    return <EmptyState title="No open promises" line="When customers promise to pay, they will appear here." />;
  }

  return (
    <table className={k.table}>
      <thead>
        <tr>
          <th>Customer</th>
          <th>Promised</th>
          <th>By date</th>
          <th>Days until</th>
          <th>Status</th>
        </tr>
      </thead>
      <tbody>
        {promises.map((p: any) => {
          const promiseDate = new Date(p.promise.date);
          const today_date = new Date(today());
          const daysUntil = Math.ceil((promiseDate.getTime() - today_date.getTime()) / (1000 * 60 * 60 * 24));
          return (
            <tr key={p.customer_id}>
              <td><NameWithAvatar name={p.name} /></td>
              <td><Amount value={p.promise.amount} currency={data.currency} /></td>
              <td>{formatDate(p.promise.date)}</td>
              <td>{daysUntil}</td>
              <td>{daysUntil < 0 ? 'OVERDUE' : daysUntil === 0 ? 'TODAY' : `${daysUntil} days`}</td>
            </tr>
          );
        })}
      </tbody>
    </table>
  );
}

function ResultsTab({ data }: any) {
  if (!data) {
    return <div className="card">Loading...</div>;
  }

  return (
    <div className="stack">
      <div className="card">
        <h3>Key metrics (90 days)</h3>
        <table className={k.table}>
          <tbody>
            <tr>
              <td>Promises kept</td>
              <td>{data.promise_rate?.kept || 0}</td>
            </tr>
            <tr>
              <td>Promises broken</td>
              <td>{data.promise_rate?.broken || 0}</td>
            </tr>
            <tr>
              <td>Early payment discounts taken</td>
              <td>{data.discounts?.count || 0}</td>
            </tr>
            <tr>
              <td>Discount amount</td>
              <td><Amount value={data.discounts?.amount || 0} currency={data.currency} /></td>
            </tr>
          </tbody>
        </table>
      </div>

      {data.dso && (
        <div className="card">
          <h3>Days Sales Outstanding (DSO) trend</h3>
          <table className={k.table}>
            <thead>
              <tr>
                <th>Week</th>
                <th>DSO</th>
                <th>Owed</th>
                <th>Sales (90d)</th>
              </tr>
            </thead>
            <tbody>
              {data.dso.map((w: any, i: number) => (
                <tr key={i}>
                  <td>{formatDate(w.week)}</td>
                  <td>{w.dso || '—'}</td>
                  <td><Amount value={w.owed} currency={data.currency} /></td>
                  <td><Amount value={w.sales_90} currency={data.currency} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {data.payers && (
        <div className="card">
          <h3>Customer payment behavior (last 12 months)</h3>
          <table className={k.table}>
            <thead>
              <tr>
                <th>Customer</th>
                <th>Invoices paid</th>
                <th>Avg days late</th>
                <th>Paid amount</th>
                <th>Overdue now</th>
              </tr>
            </thead>
            <tbody>
              {data.payers.map((p: any) => (
                <tr key={p.id}>
                  <td><NameWithAvatar name={p.name} /></td>
                  <td>{p.paid}</td>
                  <td>{p.avg_late}</td>
                  <td><Amount value={p.paid_amount} currency={data.currency} /></td>
                  <td><Amount value={p.overdue_now} currency={data.currency} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function CreditTab({ data, onRefresh }: any) {
  return (
    <div className="card">
      <h3>Credit control settings</h3>
      {!data.settings.block_over_limit && (
        <p className="warning" role="status">
          Credit limits are only shown as warnings. Turn on "Block orders and invoices over credit limit" so a customer
          over their limit can't be sent a new invoice or order until they pay or you release the hold.
        </p>
      )}
      <table className={k.table}>
        <tbody>
          <tr>
            <td>Credit hold enabled</td>
            <td>{data.settings.hold_enabled ? 'Yes' : 'No'}</td>
          </tr>
          <tr>
            <td>Hold after (days)</td>
            <td>{data.settings.hold_days}</td>
          </tr>
          <tr>
            <td>Block orders and invoices over limit</td>
            <td>{data.settings.block_over_limit ? 'Yes' : 'No'}</td>
          </tr>
          <tr>
            <td>Default terms (days)</td>
            <td>{data.settings.default_terms_days || '—'}</td>
          </tr>
          <tr>
            <td>Early payment discount (%)</td>
            <td>{data.settings.discount_pct || '—'}</td>
          </tr>
          <tr>
            <td>Discount window (days)</td>
            <td>{data.settings.discount_days || '—'}</td>
          </tr>
          <tr>
            <td>Promise grace period (days)</td>
            <td>{data.settings.promise_grace_days}</td>
          </tr>
          <tr>
            <td>Email on broken promise</td>
            <td>{data.settings.promise_email ? 'Yes' : 'No'}</td>
          </tr>
        </tbody>
      </table>
    </div>
  );
}

function CustomerDetails({ data, onLog, onPromise, onSend, onRefresh }: any) {
  return (
    <div className="card">
      <h3>{data.customer.name}</h3>
      <div style={{ marginBottom: '1rem' }}>
        <button onClick={onLog} style={{ marginRight: '0.5rem' }}>Log call/visit/note</button>
        <button onClick={onPromise} style={{ marginRight: '0.5rem' }}>Record promise</button>
        <button onClick={onSend}>Send statement or reminder</button>
      </div>

      <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '1rem' }}>
        <div>
          <h4>Open invoices</h4>
          {data.invoices?.length > 0 ? (
            <table className={k.table} style={{ fontSize: '0.875rem' }}>
              <tbody>
                {data.invoices.map((inv: any) => (
                  <tr key={inv.id}>
                    <td>{inv.invoice_number}</td>
                    <td><Amount value={inv.balance} currency={inv.currency} /></td>
                    <td>{inv.days}d</td>
                  </tr>
                ))}
              </tbody>
            </table>
          ) : (
            <p>No open invoices</p>
          )}
        </div>

        <div>
          <h4>Open promises</h4>
          {data.promises?.length > 0 ? (
            <table className={k.table} style={{ fontSize: '0.875rem' }}>
              <tbody>
                {data.promises.map((p: any) => (
                  <tr key={p.id}>
                    <td>{p.status}</td>
                    <td><Amount value={p.amount} currency={data.currency} /></td>
                    <td>{formatDate(p.promised_date)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          ) : (
            <p>No promises</p>
          )}
        </div>
      </div>

      {data.history && (
        <div style={{ marginTop: '1rem' }}>
          <h4>Recent history</h4>
          {data.history.length > 0 ? (
            <ul style={{ fontSize: '0.875rem' }}>
              {data.history.slice(0, 5).map((h: any) => (
                <li key={h.id}>{formatDate(h.created_at)}: {h.level_name}</li>
              ))}
            </ul>
          ) : (
            <p>No history</p>
          )}
        </div>
      )}
    </div>
  );
}

function SettingsModal({ settings, onClose, onSave }: any) {
  const [formData, setFormData] = useState(settings || {});
  const { run } = useSubmit();

  const handleSave = async () => {
    try {
      await run(() => rpc('accounting', 'coll_save_settings', { p_data: formData }));
      toast.success('Settings saved');
      onSave();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  return (
    <Modal title="Collection settings" onClose={onClose}>
      <div className="form-group">
        <label>
          <input
            type="checkbox"
            checked={formData.hold_enabled || false}
            onChange={(e) => setFormData({ ...formData, hold_enabled: e.target.checked })}
          />
          Credit hold enabled
        </label>
      </div>

      <div className="form-group">
        <label>Hold after (days)</label>
        <input
          type="number"
          value={formData.hold_days || 60}
          onChange={(e) => setFormData({ ...formData, hold_days: parseInt(e.target.value) })}
        />
      </div>

      <div className="form-group">
        <label>
          <input
            type="checkbox"
            checked={formData.block_over_limit || false}
            onChange={(e) => setFormData({ ...formData, block_over_limit: e.target.checked })}
          />
          Block orders and invoices over credit limit
        </label>
      </div>

      <div className="form-group">
        <label>Default payment terms (days)</label>
        <input
          type="number"
          value={formData.default_terms_days || ''}
          onChange={(e) => setFormData({ ...formData, default_terms_days: e.target.value ? parseInt(e.target.value) : null })}
        />
      </div>

      <div className="form-group">
        <label>Early payment discount (%)</label>
        <input
          type="number"
          step="0.1"
          value={formData.discount_pct || ''}
          onChange={(e) => setFormData({ ...formData, discount_pct: e.target.value ? parseFloat(e.target.value) : null })}
        />
      </div>

      <div className="form-group">
        <label>Discount window (days)</label>
        <input
          type="number"
          value={formData.discount_days || ''}
          onChange={(e) => setFormData({ ...formData, discount_days: e.target.value ? parseInt(e.target.value) : null })}
        />
      </div>

      <div className="form-group">
        <label>Promise grace period (days)</label>
        <input
          type="number"
          value={formData.promise_grace_days || 1}
          onChange={(e) => setFormData({ ...formData, promise_grace_days: parseInt(e.target.value) })}
        />
      </div>

      <div className="form-group">
        <label>
          <input
            type="checkbox"
            checked={formData.promise_email || false}
            onChange={(e) => setFormData({ ...formData, promise_email: e.target.checked })}
          />
          Email customer when promise is broken
        </label>
      </div>

      <div style={{ display: 'flex', gap: '0.5rem', marginTop: '1.5rem' }}>
        <button onClick={handleSave}>Save</button>
        <button onClick={onClose} className="secondary">Cancel</button>
      </div>
    </Modal>
  );
}
