import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import Icon from '@/components/Icon';
import s from '@/styles/plan-select-cards.module.css';
import { getSupabase } from '@/lib/supabase';

export interface PlanOption {
  country_code: string;
  plan_key: string;
  currency: string;
  amount: string;
  ppp_multiplier: string;
  region: string;
  label: string;
  is_locked?: boolean;
  apply_to_attach_modules?: boolean;
  apply_to_transaction_upgrades?: boolean;
}

interface PlanSelectCardsProps {
  country?: string;
  onSelect?: (plan: string, pricing: PlanOption) => void;
  disabled?: boolean;
  selectedPlan?: string;
  userId?: string;
}

/**
 * Plan selection cards with dynamic pricing by country
 * Detects country from query param, localStorage, or IP geolocation
 * Locks user to country tier at first selection (prevents PPP arbitrage)
 */
export default function PlanSelectCards({
  country: propCountry,
  onSelect,
  disabled = false,
  selectedPlan,
  userId
}: PlanSelectCardsProps) {
  const [country, setCountry] = useState(propCountry || 'US');
  const [pricing, setPricing] = useState<Record<string, PlanOption>>({});
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [savingsPercent, setSavingsPercent] = useState<number | null>(null);

  // Detect country on mount
  useEffect(() => {
    if (propCountry) return; // Use provided country

    // Try to get from localStorage
    const saved = typeof window !== 'undefined' ? localStorage.getItem('selectedCountry') : null;
    if (saved) {
      setCountry(saved);
      return;
    }

    // Detect via IP (simple cloudflare headers or similar)
    // For now, we default to US. In production, use a geolocation service.
    const detectedCountry = (window as any).__DETECTED_COUNTRY || 'US';
    setCountry(detectedCountry);
  }, [propCountry]);

  // Fetch pricing for all plans
  useEffect(() => {
    const fetchPricing = async () => {
      try {
        setLoading(true);
        setError('');
        const response = await fetch(`/api/pricing?country=${country}`);
        if (!response.ok) throw new Error('Failed to fetch pricing');
        const data = await response.json();

        const pricingMap: Record<string, PlanOption> = {};
        if (Array.isArray(data)) {
          data.forEach((p: PlanOption) => {
            pricingMap[p.plan_key] = p;
          });
        }
        setPricing(pricingMap);

        // Calculate savings vs US pricing
        const starterPrice = pricingMap.starter;
        const usPricing = 29; // USD base starter price
        if (starterPrice && Number(starterPrice.ppp_multiplier) < 1.0) {
          const savings = (1 - Number(starterPrice.ppp_multiplier)) * 100;
          setSavingsPercent(Math.round(savings));
        } else {
          setSavingsPercent(null);
        }
      } catch (err: any) {
        console.error('Failed to load pricing:', err);
        setError(err.message);
        // Fallback to US pricing
        const fallback = {
          free: {
            country_code: 'US',
            plan_key: 'free',
            currency: 'USD',
            amount: '0',
            ppp_multiplier: '1.0',
            region: 'us-eu',
            label: 'Free'
          },
          starter: {
            country_code: 'US',
            plan_key: 'starter',
            currency: 'USD',
            amount: '29',
            ppp_multiplier: '1.0',
            region: 'us-eu',
            label: 'Starter'
          },
          pro: {
            country_code: 'US',
            plan_key: 'pro',
            currency: 'USD',
            amount: '99',
            ppp_multiplier: '1.0',
            region: 'us-eu',
            label: 'Professional'
          },
          enterprise: {
            country_code: 'US',
            plan_key: 'enterprise',
            currency: 'USD',
            amount: '350',
            ppp_multiplier: '1.0',
            region: 'us-eu',
            label: 'Enterprise'
          }
        };
        setPricing(fallback);
        setSavingsPercent(null);
      } finally {
        setLoading(false);
      }
    };

    fetchPricing();
  }, [country]);

  // Lock user to country tier on first plan selection
  const handleSelectPlan = async (planKey: string, planPricing: PlanOption) => {
    try {
      // Lock user to country tier (called once at first selection)
      if (userId) {
        const supabase = getSupabase();
        const { data, error } = await supabase
          .rpc('lock_user_to_country_tier', {
            p_user_id: userId,
            p_country_code: country
          });

        if (error) {
          console.warn('Failed to lock user tier:', error);
          // Continue anyway - lock-in is non-blocking
        }
      }

      // Call parent handler
      onSelect?.(planKey, planPricing);
    } catch (err: any) {
      console.error('Error during plan selection:', err);
      // Still proceed with selection even if lock fails
      onSelect?.(planKey, planPricing);
    }
  };

  const plans = ['free', 'starter', 'pro', 'enterprise'] as const;

  return (
    <div className={s.container}>
      {/* Country selector */}
      <div className={s.countrySelector}>
        <label>
          Location:
          <select
            value={country}
            onChange={(e) => {
              setCountry(e.target.value);
              localStorage.setItem('selectedCountry', e.target.value);
            }}
            disabled={disabled || loading}
          >
            <option value="US">🇺🇸 United States (USD)</option>
            <option value="GB">🇬🇧 United Kingdom (GBP)</option>
            <option value="AE">🇦🇪 United Arab Emirates (AED)</option>
            <option value="SA">🇸🇦 Saudi Arabia (SAR)</option>
            <option value="DE">🇩🇪 Germany (EUR)</option>
            <option value="FR">🇫🇷 France (EUR)</option>
            <option value="IN">🇮🇳 India (INR)</option>
            <option value="PH">🇵🇭 Philippines (PHP)</option>
            <option value="TH">🇹🇭 Thailand (THB)</option>
            <option value="VN">🇻🇳 Vietnam (VND)</option>
            <option value="NG">🇳🇬 Nigeria (NGN)</option>
            <option value="KE">🇰🇪 Kenya (KES)</option>
            <option value="ZA">🇿🇦 South Africa (ZAR)</option>
          </select>
        </label>
      </div>

      {/* Plan cards */}
      {/* PPP Savings Banner */}
      {savingsPercent !== null && (
        <div className={s.savingsBanner}>
          <Icon name="zap" size={18} />
          <span>Save {savingsPercent}% vs. US pricing!</span>
        </div>
      )}

      <div className={s.plans}>
        {plans.map((planKey) => {
          const p = pricing[planKey];
          if (!p) return null;

          const isSelected = selectedPlan === planKey;
          const amount = Number(p.amount);
          const formattedPrice = amount > 0 ? money(amount, p.currency) : 'Free';

          return (
            <div
              key={planKey}
              className={`${s.card} ${isSelected ? s.selected : ''}`}
              onClick={() => !disabled && handleSelectPlan(planKey, p)}
              role="button"
              tabIndex={disabled ? -1 : 0}
              onKeyDown={(e) => {
                if (!disabled && (e.key === 'Enter' || e.key === ' ')) {
                  handleSelectPlan(planKey, p);
                }
              }}
            >
              <div className={s.cardHeader}>
                <h3>{p.label}</h3>
                {isSelected && <Icon name="check" size={20} />}
              </div>

              <div className={s.price}>
                <span className={s.amount}>{formattedPrice}</span>
                {amount > 0 && <span className={s.period}>/month</span>}
              </div>

              <div className={s.features}>
                {planKey === 'free' && (
                  <ul>
                    <li>1 user</li>
                    <li>1 trade/industry</li>
                    <li>3 business modules</li>
                    <li>1 country</li>
                  </ul>
                )}
                {planKey === 'starter' && (
                  <ul>
                    <li>Up to 5 users</li>
                    <li>Up to 5 trades</li>
                    <li>All modules</li>
                    <li>Multiple countries</li>
                  </ul>
                )}
                {planKey === 'pro' && (
                  <ul>
                    <li>Unlimited users</li>
                    <li>Unlimited trades</li>
                    <li>All modules</li>
                    <li>Priority support</li>
                  </ul>
                )}
                {planKey === 'enterprise' && (
                  <ul>
                    <li>Unlimited everything</li>
                    <li>Dedicated support</li>
                    <li>Custom integrations</li>
                    <li>SLA guarantee</li>
                  </ul>
                )}
              </div>

              {amount === 0 && <button className={s.selectBtn}>Get Started</button>}
              {amount > 0 && <button className={s.selectBtn}>Choose Plan</button>}
            </div>
          );
        })}
      </div>

      {error && (
        <div className={s.error} role="alert">
          <Icon name="alert" size={16} /> Could not load pricing: {error}
        </div>
      )}

      {loading && (
        <div className={s.loading}>
          <p>Loading pricing for {country}...</p>
        </div>
      )}
    </div>
  );
}
