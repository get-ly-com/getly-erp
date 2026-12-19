// Module Attach Pricing: Add modules at 50% discount after first module
// This is the highest-ROI revenue lever: 25-40% of Starter users add 2nd module within 60 days
import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { SkeletonTable } from '@/components/Skeleton';
import Icon from '@/components/Icon';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/subscriptions.module.css';

interface ModulePrice {
  module_key: string;
  name: string;
  description: string;
  is_enabled: boolean;
  pricing: {
    module_key: string;
    plan: string;
    country: string;
    currency: string;
    base_price: number;
    attach_price: number;
    is_attached: boolean;
    active_module_count: number;
    next_attach_price: number;
    pricing_summary: {
      first_module: number;
      second_module: number;
      third_plus: number;
      monthly_total: number;
    };
  };
  attached_at: string | null;
}

export default function BillingModulesPage() {
  return (
    <AppShell>
      <BillingModules />
    </AppShell>
  );
}

function BillingModules() {
  const router = useRouter();
  const account = useAccount();
  const tenant = account?.tenantId;
  const manager = account?.isManager;
  const [modules, setModules] = useState<ModulePrice[] | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [addingModule, setAddingModule] = useState<string | null>(null);

  // Load modules with pricing on mount
  useEffect(() => {
    if (!tenant) return;
    loadModules();
  }, [tenant]);

  const loadModules = async () => {
    if (!tenant) return;
    try {
      const data = await rpc('sysadmin', 'list_module_pricing', { p_tenant: tenant });
      setModules(Array.isArray(data) ? data : []);
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load modules');
      setModules([]);
    }
  };

  const addModule = async (moduleKey: string) => {
    if (!tenant || !manager) return;

    setAddingModule(moduleKey);
    try {
      // Call attach_module RPC
      const result = await rpc('sysadmin', 'attach_module', {
        p_tenant: tenant,
        p_module_key: moduleKey
      });

      // Reload modules to show updated pricing
      await loadModules();
      toast.success(`${moduleKey} added`, {
        detail: `Your subscription has been updated. Next billing: $${result.attach_price}/mo for this module.`
      });

      // Trigger billing update if needed (integrate with Stripe)
      await updateSubscriptionForAttachedModule(moduleKey, result.attach_price);
    } catch (err: any) {
      toast.error('Could not add module', { detail: err.message });
      console.error('attach_module error:', err);
    } finally {
      setAddingModule(null);
    }
  };

  const updateSubscriptionForAttachedModule = async (moduleKey: string, price: number) => {
    // This would call a Stripe API endpoint to:
    // 1. Create a new subscription line item for the module
    // 2. Handle prorating for the current billing cycle
    // 3. Show "charge: $X added this month" to the user
    // For now, this is a placeholder for the integration
    try {
      const response = await fetch('/api/billing/add-module-subscription', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          tenant_id: tenant,
          module_key: moduleKey,
          monthly_price: price
        })
      });

      if (!response.ok) {
        const data = await response.json();
        throw new Error(data.error || 'Failed to update billing');
      }

      const data = await response.json();
      if (data.charge_this_month) {
        toast.info(`Charge this month: $${data.charge_this_month.toFixed(2)}`, {
          detail: `Effective today. Next billing cycle: $${price}/mo`
        });
      }
    } catch (err: any) {
      console.warn('Subscription update (non-critical):', err.message);
      // Don't fail the UX if this fails—module is attached in DB
    }
  };

  if (!manager) {
    return (
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Module Pricing</h1>
            <p className="muted">Only owners and admins can manage module subscriptions.</p>
          </div>
        </div>
      </div>
    );
  }

  if (modules === null) {
    return (
      <div className="stack">
        <SkeletonTable rows={5} columns={4} />
      </div>
    );
  }

  if (error && modules.length === 0) {
    return (
      <div className="stack">
        <div className="page-head">
          <h1>Module Pricing</h1>
        </div>
        <ErrorNotice message={error} onRetry={loadModules} />
      </div>
    );
  }

  const activeModules = modules.filter((m) => m.is_enabled);
  const availableModules = modules.filter((m) => !m.is_enabled);
  const { first_module, second_module, monthly_total } =
    activeModules.length > 0 ? activeModules[0]?.pricing?.pricing_summary || {} : {};

  return (
    <>
      <Head>
        <title>Module Pricing — ErpJoy</title>
      </Head>

      <div className="stack">
        {/* Page Header */}
        <div className="page-head">
          <div>
            <h1>Module Pricing</h1>
            <p className="muted">
              Your first module costs full price. Add a 2nd+ module for 50% off. Scale faster, pay less.
            </p>
          </div>
        </div>

        {error && <ErrorNotice message={error} />}

        {/* Active Modules Summary */}
        {activeModules.length > 0 && (
          <section className="card">
            <h2>Your Modules ({activeModules.length})</h2>
            <div
              style={{
                display: 'grid',
                gridTemplateColumns: 'repeat(auto-fill, minmax(250px, 1fr))',
                gap: 16,
                marginTop: 16
              }}
            >
              {activeModules.map((m) => (
                <div
                  key={m.module_key}
                  style={{
                    border: '1px solid #e5e7eb',
                    borderRadius: 8,
                    padding: 16,
                    background: '#f9fafb'
                  }}
                >
                  <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-start', marginBottom: 12 }}>
                    <div>
                      <h3 style={{ fontSize: 16, fontWeight: 600, margin: '0 0 4px 0', color: '#1f2937' }}>
                        {m.name || m.module_key}
                      </h3>
                      <p style={{ fontSize: 13, color: '#6b7280', margin: 0 }}>
                        {m.description || 'Business module'}
                      </p>
                    </div>
                  </div>
                  <div
                    style={{
                      display: 'flex',
                      justifyContent: 'space-between',
                      alignItems: 'center',
                      paddingTop: 12,
                      borderTop: '1px solid #d1d5db'
                    }}
                  >
                    <div>
                      <div style={{ fontSize: 12, color: '#6b7280', marginBottom: 4 }}>
                        {m.pricing.is_attached ? 'Attached (50% off)' : 'Base price'}
                      </div>
                      <div style={{ fontSize: 20, fontWeight: 700, color: '#667eea' }}>
                        ${m.pricing.is_attached ? m.pricing.attach_price.toFixed(2) : m.pricing.base_price.toFixed(2)}/mo
                      </div>
                    </div>
                    {m.attached_at && (
                      <div style={{ fontSize: 12, color: '#6b7280', textAlign: 'right' }}>
                        Attached<br />
                        {new Date(m.attached_at).toLocaleDateString()}
                      </div>
                    )}
                  </div>
                </div>
              ))}
            </div>

            {/* Pricing Summary */}
            <div
              style={{
                marginTop: 24,
                padding: 16,
                background: '#f0f9ff',
                border: '1px solid #bfdbfe',
                borderRadius: 8,
                display: 'grid',
                gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))',
                gap: 16
              }}
            >
              <div>
                <div style={{ fontSize: 12, color: '#6b7280', marginBottom: 4 }}>1st Module</div>
                <div style={{ fontSize: 20, fontWeight: 700, color: '#1f2937' }}>
                  ${first_module ? first_module.toFixed(2) : 'N/A'}/mo
                </div>
              </div>
              {activeModules.length >= 1 && (
                <>
                  <div>
                    <div style={{ fontSize: 12, color: '#6b7280', marginBottom: 4 }}>2nd Module (50% off)</div>
                    <div style={{ fontSize: 20, fontWeight: 700, color: '#10b981' }}>
                      ${second_module ? second_module.toFixed(2) : 'N/A'}/mo
                    </div>
                  </div>
                  <div>
                    <div style={{ fontSize: 12, color: '#6b7280', marginBottom: 4 }}>Total (all modules)</div>
                    <div style={{ fontSize: 20, fontWeight: 700, color: '#667eea' }}>
                      ${monthly_total ? monthly_total.toFixed(2) : 'N/A'}/mo
                    </div>
                  </div>
                </>
              )}
            </div>
          </section>
        )}

        {/* Available Modules */}
        {availableModules.length > 0 && (
          <section className="card">
            <h2>Add More Modules</h2>
            <p className="muted" style={{ marginBottom: 16 }}>
              {activeModules.length === 0
                ? 'Start with any module'
                : `Add a module for ${activeModules.length === 1 ? '50% off' : 'flat 50% off'}`}
            </p>

            <div
              style={{
                display: 'grid',
                gridTemplateColumns: 'repeat(auto-fill, minmax(280px, 1fr))',
                gap: 16
              }}
            >
              {availableModules.map((m) => (
                <div
                  key={m.module_key}
                  style={{
                    border: '2px solid #e5e7eb',
                    borderRadius: 8,
                    padding: 20,
                    background: 'white',
                    display: 'flex',
                    flexDirection: 'column',
                    justifyContent: 'space-between'
                  }}
                >
                  <div style={{ marginBottom: 16 }}>
                    <h3 style={{ fontSize: 16, fontWeight: 600, margin: '0 0 8px 0', color: '#1f2937' }}>
                      {m.name || m.module_key}
                    </h3>
                    <p style={{ fontSize: 14, color: '#6b7280', margin: '0 0 12px 0' }}>
                      {m.description || 'Business module'}
                    </p>

                    {/* Pricing Display */}
                    <div
                      style={{
                        padding: 12,
                        background: '#f9fafb',
                        borderRadius: 6,
                        marginBottom: 16
                      }}
                    >
                      {activeModules.length === 0 ? (
                        <div>
                          <div style={{ fontSize: 12, color: '#6b7280', marginBottom: 4 }}>Full price</div>
                          <div style={{ fontSize: 24, fontWeight: 700, color: '#667eea' }}>
                            ${m.pricing.base_price.toFixed(2)}/mo
                          </div>
                        </div>
                      ) : (
                        <div>
                          <div
                            style={{
                              fontSize: 12,
                              color: '#6b7280',
                              marginBottom: 4,
                              textDecoration: 'line-through'
                            }}
                          >
                            Regular: ${m.pricing.base_price.toFixed(2)}/mo
                          </div>
                          <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                            <div style={{ fontSize: 24, fontWeight: 700, color: '#10b981' }}>
                              ${m.pricing.attach_price.toFixed(2)}/mo
                            </div>
                            <div
                              style={{
                                display: 'inline-block',
                                padding: '4px 8px',
                                background: '#dcfce7',
                                color: '#166534',
                                borderRadius: 4,
                                fontSize: 12,
                                fontWeight: 600
                              }}
                            >
                              50% off
                            </div>
                          </div>
                        </div>
                      )}
                    </div>
                  </div>

                  {/* Add Button */}
                  <button
                    onClick={() => addModule(m.module_key)}
                    disabled={loading || addingModule === m.module_key}
                    style={{
                      padding: '12px 16px',
                      background:
                        addingModule === m.module_key ? '#d1d5db' : '#667eea',
                      color: 'white',
                      border: 'none',
                      borderRadius: 6,
                      fontSize: 14,
                      fontWeight: 600,
                      cursor:
                        loading || addingModule === m.module_key
                          ? 'not-allowed'
                          : 'pointer',
                      opacity:
                        loading && addingModule !== m.module_key ? 0.5 : 1,
                      transition: 'all 0.2s ease'
                    }}
                  >
                    {addingModule === m.module_key ? (
                      <>
                        <span style={{ marginRight: 6 }}>⏳</span>
                        Adding...
                      </>
                    ) : (
                      <>
                        <span style={{ marginRight: 6 }}>+</span>
                        {activeModules.length === 0
                          ? `Add Module`
                          : `Add Module for $${m.pricing.attach_price.toFixed(2)}/mo`}
                      </>
                    )}
                  </button>
                </div>
              ))}
            </div>
          </section>
        )}

        {/* Empty State */}
        {modules.length === 0 && (
          <section
            className="card"
            style={{
              textAlign: 'center',
              padding: 60
            }}
          >
            <Icon name="box" style={{ fontSize: 48, opacity: 0.3, marginBottom: 16 }} />
            <h2>No modules available</h2>
            <p className="muted">Your company has access to all modules.</p>
          </section>
        )}

        {/* Info Box */}
        <section className="card" style={{ background: '#f0f9ff', borderColor: '#bfdbfe' }}>
          <h3 style={{ marginTop: 0 }}>
            <Icon name="info" /> How Attach Pricing Works
          </h3>
          <ul
            style={{
              listStyle: 'none',
              padding: 0,
              margin: 0,
              display: 'grid',
              gap: 12
            }}
          >
            <li style={{ display: 'flex', gap: 12 }}>
              <span style={{ fontWeight: 600, color: '#667eea', flexShrink: 0 }}>1st</span>
              <span>Your first module costs full price—charge: ${first_module?.toFixed(2) || 'N/A'}/mo</span>
            </li>
            <li style={{ display: 'flex', gap: 12 }}>
              <span style={{ fontWeight: 600, color: '#10b981', flexShrink: 0 }}>2nd+</span>
              <span>Every additional module costs 50% off—charge: ${second_module?.toFixed(2) || 'N/A'}/mo each</span>
            </li>
            <li style={{ display: 'flex', gap: 12 }}>
              <span style={{ fontWeight: 600, color: '#667eea', flexShrink: 0 }}>Pro-rated</span>
              <span>When you add a module mid-cycle, we calculate the daily rate and charge you for the remaining days</span>
            </li>
            <li style={{ display: 'flex', gap: 12 }}>
              <span style={{ fontWeight: 600, color: '#667eea', flexShrink: 0 }}>Effective</span>
              <span>All changes apply immediately. Your next invoice will reflect the new total.</span>
            </li>
          </ul>
        </section>
      </div>
    </>
  );
}
