import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// The company's public pricing page (migration 6971): pick up to 6 plans, share one link. Customers sign up there and
// save their card on the company's own payment provider.
export default function PricingPageSettings() {
  return <AppShell><PricingApp /></AppShell>;
}

const MAX_PLANS = 6;

function PricingApp() {
  const canEdit = !!useAccount()?.isManager;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [title, setTitle] = useState('');
  const [intro, setIntro] = useState('');
  const [currency, setCurrency] = useState('');
  const [ids, setIds] = useState<string[]>([]);
  const [busy, setBusy] = useState(false);
  const [promo, setPromo] = useState(false);

  const fill = (d: any) => {
    setData(d);
    setTitle(d.table?.title || 'Choose your plan');
    setIntro(d.table?.intro || '');
    setCurrency(d.table?.currency || d.base_currency);
    setIds(d.table?.plan_ids || []);
    setPromo(!!d.table?.allow_promo);
  };
  const load = async () => {
    try { fill(await rpc<any>('billing', 'pricing_table_get')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const save = async (active: boolean) => {
    setBusy(true);
    try {
      fill(await rpc<any>('billing', 'pricing_table_save', { p_data: { title, intro, currency, plan_ids: ids, is_active: active, allow_promo: promo } }));
      toast.success(active ? 'Pricing page is live' : 'Pricing page saved', { detail: active ? 'Copy the link and put it on your website.' : undefined });
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); } finally { setBusy(false); }
  };

  const link = data?.table?.token && typeof window !== 'undefined' ? `${window.location.origin}/billing/plans/${data.table.token}` : '';
  const plans: any[] = data?.plans || [];
  const priced = plans.filter((p) => p.prices && p.prices[currency] != null);
  const currencies = Array.from(new Set(plans.flatMap((p) => Object.keys(p.prices || {}))));
  const toggle = (id: string) => setIds(ids.includes(id) ? ids.filter((x) => x !== id) : ids.length < MAX_PLANS ? [...ids, id] : ids);

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Pricing page</h1>
          <p className="muted">One link where customers choose a plan, sign up and save their card. Payments go to your own payment provider.</p>
        </div>
      </div>
      <ErrorNotice title="Could not load the pricing page" message={error} onRetry={load} />
      {!data ? (error ? null : <SkeletonStats count={2} />) : (
        <>
          {!data.gateway_ok && (
            <div className="card" role="status"><p style={{ margin: 0 }}>Connect Stripe, Adyen, Tap or Mollie in Shop settings first, so customers can save a card after signing up.</p></div>
          )}
          {data.table?.is_active && link && (
            <div className="card stack">
              <p style={{ margin: 0 }}><strong>Live</strong> · {data.table.signups} sign-up{data.table.signups === 1 ? '' : 's'} so far
                {Number(data.table.waiting) > 0 ? ` · ${data.table.waiting} waiting to confirm their email` : ''}</p>
              <p className="muted small" style={{ margin: 0 }}>Each sign-up gets an email with a link. The subscription starts only when they open it, so nobody can sign up someone else.</p>
              <p className="small" style={{ margin: 0, wordBreak: 'break-all' }}><a href={link} target="_blank" rel="noreferrer">{link}</a></p>
              <div><button type="button" className="small" onClick={() => navigator.clipboard?.writeText(link).then(() => toast.success('Link copied'))}>Copy link</button></div>
            </div>
          )}
          <div className="card stack">
            <label>Heading<input maxLength={120} value={title} onChange={(e) => setTitle(e.target.value)} disabled={!canEdit} /></label>
            <label>Short introduction (optional)<textarea rows={2} maxLength={600} value={intro} onChange={(e) => setIntro(e.target.value)} disabled={!canEdit} /></label>
            <label>Currency
              <select value={currency} onChange={(e) => { setCurrency(e.target.value); setIds([]); }} disabled={!canEdit}>
                {(currencies.length ? currencies : [currency]).map((c) => <option key={c} value={c}>{c}</option>)}
              </select>
            </label>
            <fieldset>
              <legend>Plans to show (up to {MAX_PLANS})</legend>
              {priced.length === 0 ? <p className="muted small">No active plan has a price in {currency}. Add one under Plans.</p> : priced.map((p) => (
                <label key={p.id} className="check">
                  <input type="checkbox" checked={ids.includes(p.id)} onChange={() => toggle(p.id)} disabled={!canEdit || (!ids.includes(p.id) && ids.length >= MAX_PLANS)} />
                  {' '}{p.name} · {money(p.prices[currency], currency)}
                </label>
              ))}
            </fieldset>
            <label className="check"><input type="checkbox" checked={promo} onChange={(e) => setPromo(e.target.checked)} disabled={!canEdit} /> Let customers type a promo code (your coupons under Coupons)</label>
            {canEdit && (
              <div className="form-actions">
                <button type="button" className="primary" disabled={busy || ids.length === 0} onClick={() => save(true)}>{data.table?.is_active ? 'Save' : 'Save and go live'}</button>
                {data.table?.is_active
                  ? <button type="button" disabled={busy} onClick={() => save(false)}>Take the page down</button>
                  : <button type="button" disabled={busy} onClick={() => save(false)}>Save without going live</button>}
              </div>
            )}
          </div>
        </>
      )}
    </div>
  );
}
