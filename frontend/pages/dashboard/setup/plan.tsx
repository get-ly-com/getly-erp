import { useRouter } from 'next/router';
import { useCallback, useEffect, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import PartnerSharing from '@/components/PartnerSharing';
import { DiscountCode, NextPaymentLines, PlanRefunds, type PlanExtras } from '@/components/plan/PlanMoney';
import { planCash } from '@/lib/planMoney';
import { loadModules, useModuleState } from '@/lib/installedModules';

// Plan & billing (migration 6828). Pricing is a custom quote: a free company asks for its price,
// ErpJoy sets it, and the company pays by card in the app. The card is saved on Stripe's own page
// and charged at once, then monthly; ErpJoy only ever sees the brand and last 4 digits.

export default function PlanPage() {
  return <AppShell><Plan /></AppShell>;
}

type Upgrade = PlanExtras & {
  plan: 'free' | 'paid' | string;
  status: 'requested' | 'quoted' | 'active' | 'past_due' | 'cancelled' | null;
  note: string | null;
  requested_at: string | null;
  amount_cents: number | null;
  currency: string | null;
  quoted_at: string | null;
  quote_note: string | null;
  card_brand: string | null;
  card_last4: string | null;
  paid_through: string | null;
  last_charged_at: string | null;
  last_invoice_url: string | null;
  last_error: string | null;
};

const PAID_GETS = [
  'Every module, for as long as you like',
  'Your whole team: invite as many people as you need',
  'More than one trade and more than one country',
  'Everything you entered on the free plan or trial stays, nothing to set up again'
];

function Plan() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const manager = !!account?.isManager;
  const router = useRouter();
  const modState = useModuleState(tenant);
  const [up, setUp] = useState<Upgrade | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState('');
  const confirming = useRef(false);

  const load = useCallback(async () => {
    setError('');
    try { setUp(await rpc<Upgrade>('public', 'my_upgrade')); } catch (e: any) { setError(e?.message || 'Your plan could not be loaded.'); }
  }, []);

  useEffect(() => { if (tenant && manager) load(); }, [tenant, manager, load]);

  // Back from Stripe's card page: record the card and take the first payment
  useEffect(() => {
    if (!tenant || !manager || router.query.card !== 'saved' || confirming.current) return;
    confirming.current = true;
    // Clear ?card=saved first, so a reload while this runs doesn't confirm a second time
    router.replace('/dashboard/setup/plan', undefined, { shallow: true });
    (async () => {
      setBusy(true);
      try {
        const next = await api.post('/api/integration/plan-billing/confirm', {});
        setUp(next as Upgrade);
        if ((next as Upgrade).status === 'active') {
          toast.success('You’re on the paid plan', { detail: 'Every module is unlocked. Thank you!' });
          await loadModules(tenant);
        }
      } catch (e: any) {
        setError(e?.message || 'Your card could not be confirmed.');
      }
      setBusy(false);
    })();
  }, [tenant, manager, router]);

  const requestPrice = async () => {
    setBusy(true);
    setError('');
    try {
      setUp(await rpc<Upgrade>('public', 'request_upgrade', { p_note: note.trim() || null }));
      toast.success('Request sent', { detail: 'You’ll see your price here, usually within one business day.' });
    } catch (e: any) { setError(e?.message || 'Your request could not be sent.'); }
    setBusy(false);
  };

  // Stripe's own page: add a card (first payment, or replacing a declined one) or manage billing
  const goStripe = async (path: 'card' | 'portal') => {
    setBusy(true);
    setError('');
    try {
      const { url } = await api.post(`/api/integration/plan-billing/${path}`, { origin: window.location.origin });
      window.location.href = url;
    } catch (e: any) {
      setError(e?.message || 'Stripe could not be opened.');
      setBusy(false);
    }
  };

  if (!manager) {
    return (
      <div className="stack">
        <div className="page-head"><div><h1>Plan &amp; billing</h1></div></div>
        <p className="notice" role="status">Only an owner or admin of your company can see or change its plan.</p>
      </div>
    );
  }
  if (!up) {
    return <div className="stack">{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={4} columns={2} />}</div>;
  }

  const trial = modState?.trial;
  const price = up.amount_cents && up.currency ? planCash(up.amount_cents, up.currency) : '';
  const status = up.status;
  // What is charged first: the price less discount and credit
  const first = up.next ? planCash(up.next.total_cents, up.next.currency) : price;
  const less = !!up.next && up.next.total_cents < up.next.price_cents;
  const freeStart = up.next?.total_cents === 0;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Plan &amp; billing</h1>
          <p className="muted">
            {up.plan === 'paid' ? 'Your company is on the paid plan.' : 'Your company is on the free plan: 1 person, 1 trade, 1 country and CRM, plus 2 modules of your choice free for 15 days.'}
            {up.plan !== 'paid' && trial?.active ? ` Your free trial has ${trial.days_left} day${trial.days_left === 1 ? '' : 's'} left.` : ''}
          </p>
        </div>
      </div>

      {error && <ErrorNotice message={error} />}
      {busy && <p className="notice" role="status">Working on it…</p>}

      {(status === 'active' || status === 'past_due') && (
        <section className="card">
          <h2>{price} a month</h2>
          {status === 'past_due' ? (
            <p className="notice" role="alert"><strong>Your last payment didn’t go through.</strong> {up.last_error || ''} Update your card to keep the paid plan; it moves back to free if it stays unpaid for 7 days after {formatDate(up.paid_through)}.</p>
          ) : (
            <p className="muted">Paid until {formatDate(up.paid_through)}. The next payment is taken that day.</p>
          )}
          <NextPaymentLines up={up} label="Next payment" />
          <DiscountCode up={up} tenant={tenant} onUsed={load} />
          <p className="muted"><Icon name="paid" size={14} /> {up.card_brand ? up.card_brand.toUpperCase() : 'Card'} ending {up.card_last4 || '????'}</p>
          <div className="actions">
            {status === 'past_due' && <button type="button" className="button primary always" disabled={busy} onClick={() => goStripe('card')}>Update card</button>}
            <button type="button" className="button always" disabled={busy} onClick={() => goStripe('portal')}>Manage card and invoices</button>
            {up.last_invoice_url && <a className="button ghost always" href={up.last_invoice_url} target="_blank" rel="noreferrer">Latest receipt</a>}
          </div>
          <p className="muted" style={{ fontSize: 13 }}>To change or cancel your plan, email <a href="mailto:support@erpjoy.com">support@erpjoy.com</a>.</p>
        </section>
      )}

      {status === 'quoted' && price && (
        <section className="card">
          <h2>Your price: {price} a month</h2>
          {up.quote_note && <p>{up.quote_note}</p>}
          <ul>{PAID_GETS.map((t) => <li key={t}>{t}</li>)}</ul>
          <NextPaymentLines up={up} label="First payment" />
          <DiscountCode up={up} tenant={tenant} onUsed={load} />
          {up.last_error && <p className="notice" role="alert"><strong>The payment didn’t go through:</strong> {up.last_error} Try another card.</p>}
          <div className="actions">
            <button type="button" className="button primary always" disabled={busy} onClick={() => goStripe('card')}>{up.last_error ? 'Try another card' : freeStart ? 'Add your card' : `Pay ${first} by card`}</button>
          </div>
          <p className="muted" style={{ fontSize: 13 }}>You add your card on Stripe’s secure page; ErpJoy never sees the card number. {freeStart ? 'Nothing is charged today.' : `You’re charged ${first} today.`} {less ? `Then it is ${price} every month, less any discount or credit you still have.` : 'The same is charged every month.'} Email <a href="mailto:support@erpjoy.com">support@erpjoy.com</a> any time to cancel.</p>
        </section>
      )}

      {status === 'requested' && (
        <section className="card">
          <h2>We’re preparing your price</h2>
          <p className="muted">You asked on {formatDate(up.requested_at)}. Your price appears on this page, usually within one business day, and you can pay by card right here.</p>
          {up.note && <p><strong>You told us:</strong> {up.note}</p>}
        </section>
      )}

      {up.plan !== 'paid' && (!status || status === 'cancelled') && (
        <section className="card">
          <h2>Upgrade to the paid plan</h2>
          <ul>{PAID_GETS.map((t) => <li key={t}>{t}</li>)}</ul>
          <p className="muted">Every company gets its own price, based on its team, countries and modules. Ask for yours: it appears here, and you pay by card in the app.</p>
          <label>What do you need? (optional)
            <textarea rows={3} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="For example: 8 people, Accounting, Stock and HR, in the UAE and Saudi Arabia" />
          </label>
          <div className="actions">
            <button type="button" className="button primary always" disabled={busy} onClick={requestPrice}>Ask for my price</button>
          </div>
        </section>
      )}

      <PlanRefunds rows={up.refunds} />
      <PartnerSharing tenant={tenant} />

      {up.plan === 'paid' && !status && (
        <section className="card">
          <h2>You’re on the paid plan</h2>
          <p className="muted">Questions about your plan or invoices? Email <a href="mailto:support@erpjoy.com">support@erpjoy.com</a>.</p>
        </section>
      )}
    </div>
  );
}
