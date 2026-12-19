// Plan Selection: users MUST choose a plan before entering onboarding.
// No payment yet—just capture plan intent. After selection, they proceed to /onboarding
// with the plan choice saved to sysadmin.tenant_plans.
import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { api, rememberCompany } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/onboarding.module.css';

type Plan = {
  id: 'free' | 'starter' | 'pro' | 'enterprise';
  name: string;
  price: string;
  description: string;
  features: { label: string; value: string | number }[];
  cta: string;
  color: 'blue' | 'purple' | 'teal' | 'amber';
};

const PLANS: Plan[] = [
  {
    id: 'free',
    name: 'Free',
    price: '$0',
    description: 'Get started with ErpJoy',
    features: [
      { label: 'Users', value: '1' },
      { label: 'Trades', value: '1' },
      { label: 'Modules', value: '3' },
      { label: 'Countries', value: '1' }
    ],
    cta: 'Start Free',
    color: 'blue'
  },
  {
    id: 'starter',
    name: 'Starter',
    price: '$29/mo',
    description: 'Scale your business',
    features: [
      { label: 'Users', value: 'Unlimited' },
      { label: 'Trades', value: 'Unlimited' },
      { label: 'Modules', value: 'Unlimited' },
      { label: 'Countries', value: 'Unlimited' }
    ],
    cta: 'Choose Starter',
    color: 'purple'
  },
  {
    id: 'pro',
    name: 'Pro',
    price: '$99/mo',
    description: 'Everything + Priority',
    features: [
      { label: 'All Starter features', value: '✓' },
      { label: 'Priority support', value: '✓' },
      { label: 'Custom branding', value: '✓' },
      { label: 'API access', value: '✓' }
    ],
    cta: 'Choose Pro',
    color: 'teal'
  },
  {
    id: 'enterprise',
    name: 'Enterprise',
    price: 'Custom',
    description: 'Everything + Custom setup',
    features: [
      { label: 'All Pro features', value: '✓' },
      { label: 'Dedicated support', value: '✓' },
      { label: 'On-prem deployment', value: '✓' },
      { label: 'Custom integrations', value: '✓' }
    ],
    cta: 'Contact sales',
    color: 'amber'
  }
];

const colorMap = {
  blue: { bg: 'bg-blue-50', border: 'border-blue-300', button: 'bg-blue-600 hover:bg-blue-700' },
  purple: { bg: 'bg-purple-50', border: 'border-purple-300', button: 'bg-purple-600 hover:bg-purple-700' },
  teal: { bg: 'bg-teal-50', border: 'border-teal-300', button: 'bg-teal-600 hover:bg-teal-700' },
  amber: { bg: 'bg-amber-50', border: 'border-amber-300', button: 'bg-amber-600 hover:bg-amber-700' }
};

export default function PlanSelect() {
  const router = useRouter();
  const companyId = typeof router.query.companyId === 'string' ? router.query.companyId : '';
  const [selectedPlan, setSelectedPlan] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [ready, setReady] = useState(false);

  // Verify user is signed in
  useEffect(() => {
    getSupabase().auth.getSession().then(async ({ data }) => {
      if (!data.session) return router.replace('/login');
      setReady(true);
    });
  }, [router]);

  const handlePlanSelect = async (planId: string) => {
    if (!companyId) {
      setError('Company ID missing. Please create a company first.');
      return;
    }

    setSelectedPlan(planId);
    setLoading(true);
    setError('');

    try {
      // Update the tenant plan via RPC
      const db = getSupabase();
      const { data, error: err } = await db
        .schema('sysadmin')
        .rpc('create_tenant_plans', { p_tenant_id: companyId, p_plan: planId });

      if (err) throw new Error(err.message);
      if (!data) throw new Error('Failed to set plan');

      // Remember company and proceed to dashboard
      rememberCompany(companyId);
      // User can access full onboarding wizard from dashboard if needed
      router.push(`/dashboard/today?newCompany=true&plan=${planId}`);
    } catch (err: any) {
      setError(err?.message || 'Failed to select plan. Please try again.');
      setSelectedPlan(null);
    } finally {
      setLoading(false);
    }
  };

  if (!ready) {
    return (
      <div className={s.boot} aria-busy="true" aria-label="Loading ErpJoy">
        <div className={s.logo}>E</div>
        <div className={s.bootBar}>
          <div className={s.bootFill} />
        </div>
      </div>
    );
  }

  return (
    <>
      <Head>
        <title>Choose Your Plan — ErpJoy</title>
      </Head>
      <div
        style={{
          minHeight: '100vh',
          background: 'linear-gradient(135deg, #667eea 0%, #764ba2 100%)',
          display: 'flex',
          flexDirection: 'column',
          alignItems: 'center',
          justifyContent: 'center',
          padding: '20px'
        }}
      >
        <div style={{ maxWidth: 1200, width: '100%' }}>
          {/* Header */}
          <div style={{ textAlign: 'center', marginBottom: 60, color: 'white' }}>
            <h1 style={{ fontSize: 42, fontWeight: 700, marginBottom: 12 }}>Choose Your Plan</h1>
            <p style={{ fontSize: 18, opacity: 0.9, maxWidth: 500, margin: '0 auto' }}>
              Pick a plan that matches your business. You can upgrade or downgrade anytime.
            </p>
          </div>

          {/* Plan Cards Grid */}
          <div
            style={{
              display: 'grid',
              gridTemplateColumns: 'repeat(auto-fit, minmax(280px, 1fr))',
              gap: 24,
              marginBottom: 40
            }}
          >
            {PLANS.map((plan) => {
              const colors = colorMap[plan.color];
              const isSelected = selectedPlan === plan.id;

              return (
                <div
                  key={plan.id}
                  style={{
                    background: 'white',
                    borderRadius: 12,
                    border: `2px solid ${isSelected ? colors.border : '#e5e7eb'}`,
                    padding: 32,
                    boxShadow: isSelected ? '0 20px 25px rgba(0,0,0,0.15)' : '0 4px 6px rgba(0,0,0,0.1)',
                    transition: 'all 0.3s ease',
                    transform: isSelected ? 'scale(1.05)' : 'scale(1)',
                    cursor: 'pointer'
                  }}
                >
                  {/* Plan Name & Price */}
                  <div style={{ marginBottom: 20 }}>
                    <h2 style={{ fontSize: 24, fontWeight: 700, marginBottom: 4, color: '#1f2937' }}>
                      {plan.name}
                    </h2>
                    <p style={{ fontSize: 32, fontWeight: 700, color: '#667eea', marginBottom: 8 }}>
                      {plan.price}
                    </p>
                    <p style={{ fontSize: 14, color: '#6b7280' }}>{plan.description}</p>
                  </div>

                  {/* Divider */}
                  <div style={{ height: 1, background: '#e5e7eb', marginBottom: 20 }} />

                  {/* Features List */}
                  <ul
                    style={{
                      listStyle: 'none',
                      padding: 0,
                      margin: '0 0 24px 0',
                      display: 'grid',
                      gap: 12
                    }}
                  >
                    {plan.features.map((feature) => (
                      <li
                        key={feature.label}
                        style={{
                          display: 'flex',
                          justifyContent: 'space-between',
                          alignItems: 'center',
                          fontSize: 14,
                          color: '#374151'
                        }}
                      >
                        <span style={{ fontWeight: 500 }}>{feature.label}</span>
                        <span
                          style={{
                            fontWeight: 600,
                            color: feature.value === '✓' ? '#10b981' : '#667eea'
                          }}
                        >
                          {feature.value}
                        </span>
                      </li>
                    ))}
                  </ul>

                  {/* CTA Button */}
                  <button
                    onClick={() => handlePlanSelect(plan.id)}
                    disabled={loading && selectedPlan !== plan.id}
                    style={{
                      width: '100%',
                      padding: '12px 20px',
                      background: colors.button,
                      color: 'white',
                      border: 'none',
                      borderRadius: 8,
                      fontSize: 15,
                      fontWeight: 600,
                      cursor: loading && selectedPlan !== plan.id ? 'not-allowed' : 'pointer',
                      opacity: loading && selectedPlan !== plan.id ? 0.6 : 1,
                      transition: 'all 0.2s ease'
                    }}
                  >
                    {selectedPlan === plan.id && loading ? (
                      <>
                        <span style={{ marginRight: 8 }}>⏳</span>
                        Selecting...
                      </>
                    ) : (
                      plan.cta
                    )}
                  </button>
                </div>
              );
            })}
          </div>

          {/* Error Message */}
          {error && (
            <div
              role="alert"
              style={{
                background: 'rgba(255,255,255,0.95)',
                color: '#dc2626',
                padding: 16,
                borderRadius: 8,
                marginBottom: 20,
                fontSize: 14,
                fontWeight: 500,
                maxWidth: 600,
                margin: '0 auto 20px'
              }}
            >
              {error}
            </div>
          )}

          {/* Info Note */}
          <div
            style={{
              textAlign: 'center',
              color: 'rgba(255,255,255,0.9)',
              fontSize: 14,
              maxWidth: 600,
              margin: '0 auto'
            }}
          >
            <p>
              🎁 Free plan includes 1 user, 1 trade, 3 modules, 1 country. No credit card required.
            </p>
            <p style={{ marginTop: 8, opacity: 0.8 }}>
              Questions?{' '}
              <Link href="/help" style={{ color: 'white', textDecoration: 'underline' }}>
                Contact support
              </Link>
            </p>
          </div>
        </div>
      </div>
    </>
  );
}
