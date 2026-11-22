import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import CardConnector from '@/components/CardConnector';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ShopNav, { Attention } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

export default function ShopSettings() {
  return <AppShell><SettingsApp /></AppShell>;
}

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));

const toForm = (data: any) => {
  const v = data.settings;
  return {
    shop_name: blank(v.shop_name), slug: blank(v.slug || data.suggested_slug), enabled: !!v.enabled, currency: blank(v.currency || data.base_currency),
    shipping_fee: blank(v.shipping_fee ?? 0), free_shipping_over: blank(v.free_shipping_over), tax_rate_id: blank(v.tax_rate_id),
    about: blank(v.about), contact_email: blank(v.contact_email), pay_on_delivery: v.pay_on_delivery !== false, bank_transfer: !!v.bank_transfer,
    bank_details: blank(v.bank_details), cash_account_id: blank(v.cash_account_id), card_account_id: blank(v.card_account_id),
    bank_account_id: blank(v.bank_account_id), points_per_unit: blank(v.points_per_unit ?? 0), point_value: blank(v.point_value ?? 0.01)
  };
};

function SettingsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [form, setForm] = useState<any>(null);
  const [error, setError] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((current: any) => ({ ...current, [key]: value }));

  const load = useCallback(async () => {
    try {
      const result = await rpc('commerce', 'get_settings');
      setData(result);
      setForm(toForm(result));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        const result = await rpc('commerce', 'save_settings', { p_data: form });
        setData(result);
        setForm(toForm(result));
        toast.success('Shop settings saved', { detail: form.enabled ? 'Your shop is open for orders' : 'Your online shop is switched off' });
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Shop settings</h1>
        <p className="muted">Your shop’s web address, shipping, payments and loyalty points.</p>
      </div>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Settings didn’t load" message={error} onRetry={load} /></div>;
  if (!data || !form) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={6} columns={2} /></div>;

  const origin = typeof window === 'undefined' ? '' : window.location.origin;
  const accountOptions = (
    <>
      <option value="">1000 Cash (default)</option>
      {data.accounts.filter((a: any) => a.code !== '1000').map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
    </>
  );

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="Your online shop is open and takes card payments." items={[
        !form.enabled && { label: 'The online shop is switched off, so shoppers can’t order', tone: 'warn' },
        !data.online_payments && !data.demo && { label: 'Card payments online aren’t connected; shoppers can only pay by transfer or on delivery', href: '#card-payments', cta: 'Connect', tone: 'warn' }
      ]} />
      {data.demo && <p className="notice">This is the demo company, so the shop never takes card payments or sends email. Orders, stock and the books all work as they would for you.</p>}

      <form onSubmit={submit} className="stack">
        <fieldset disabled={!canEdit} style={{ border: 0, padding: 0, margin: 0 }} className="stack">
          <section className="card">
            <h3 className={s.title}>Online shop</h3>
            <div className="form-grid">
              <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}>
                <input type="checkbox" checked={form.enabled} onChange={(e) => set('enabled', e.target.checked)} /> Shop is open for orders
              </label>
              <label>Shop name<input required maxLength={120} value={form.shop_name} onChange={(e) => set('shop_name', e.target.value)} /></label>
              <label>Web address
                <input required minLength={3} maxLength={40} pattern="[a-z0-9][a-z0-9\-]{1,38}[a-z0-9]" value={form.slug}
                  onChange={(e) => set('slug', e.target.value.toLowerCase().replace(/[^a-z0-9-]/g, '-'))} />
                <span className="muted small">{origin}/shop/{form.slug || 'your-shop'}</span>
              </label>
              <label>Currency<input required maxLength={3} value={form.currency} onChange={(e) => set('currency', e.target.value.toUpperCase())} />
                <span className="muted small">Your books are in {data.base_currency}</span>
              </label>
              <label>Contact email<input type="email" maxLength={254} value={form.contact_email} onChange={(e) => set('contact_email', e.target.value)} placeholder="Shown to shoppers" /></label>
              <label style={{ gridColumn: '1 / -1' }}>About your shop<textarea rows={2} maxLength={500} value={form.about} onChange={(e) => set('about', e.target.value)} placeholder="One or two lines at the top of your shop" /></label>
            </div>
          </section>

          <section className="card">
            <h3 className={s.title}>Shipping and tax</h3>
            <div className="form-grid">
              <label>Shipping fee<input type="number" min="0" max="99999" step="0.01" value={form.shipping_fee} onChange={(e) => set('shipping_fee', e.target.value)} /></label>
              <label>Free shipping from<input type="number" min="0.01" step="0.01" value={form.free_shipping_over} onChange={(e) => set('free_shipping_over', e.target.value)} placeholder="Never free" /></label>
              <label>Tax on products
                <select value={form.tax_rate_id} onChange={(e) => set('tax_rate_id', e.target.value)}>
                  <option value="">No tax</option>
                  {data.tax_rates.map((t: any) => <option key={t.id} value={t.id}>{t.name} ({Number(t.rate)}%)</option>)}
                </select>
                <span className="muted small">Used online and at the register. Change it per product under Products. Rates come from <Link href="/saas/accounting/taxes">Accounting, Taxes</Link>.</span>
              </label>
            </div>
          </section>

          <section className="card">
            <h3 className={s.title}>Payments</h3>
            <div className="form-grid">
              <div style={{ gridColumn: '1 / -1' }} className="muted small">
                {data.online_payments && !data.demo
                  ? 'Card payments online are on. Shoppers can pay by card through your secure pay link.'
                  : data.demo ? 'Card payments online are off in the demo.' : <>Card payments online are off. Set up card payments from any invoice’s pay link in <Link href="/saas/accounting">Accounting</Link> to offer them here.</>}
              </div>
              <label className={s.inlineCheck}><input type="checkbox" checked={form.pay_on_delivery} onChange={(e) => set('pay_on_delivery', e.target.checked)} /> Pay on delivery</label>
              <label className={s.inlineCheck}><input type="checkbox" checked={form.bank_transfer} onChange={(e) => set('bank_transfer', e.target.checked)} /> Bank transfer</label>
              {form.bank_transfer && (
                <label style={{ gridColumn: '1 / -1' }}>Bank details for shoppers<textarea rows={3} maxLength={500} required value={form.bank_details} onChange={(e) => set('bank_details', e.target.value)} placeholder="Account name, bank, account number. Ask them to use the order number as the reference." /></label>
              )}
              <label>Cash goes into<select value={form.cash_account_id} onChange={(e) => set('cash_account_id', e.target.value)}>{accountOptions}</select></label>
              <label>Card payments go into<select value={form.card_account_id} onChange={(e) => set('card_account_id', e.target.value)}>{accountOptions}</select></label>
              <label>Bank transfers go into<select value={form.bank_account_id} onChange={(e) => set('bank_account_id', e.target.value)}>{accountOptions}</select></label>
              <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Card payments at the till are set up below. Without a provider they are recorded by hand after the customer pays on your own terminal.</p>
            </div>
          </section>

          <section className="card">
            <h3 className={s.title}>Loyalty points</h3>
            <div className="form-grid">
              <label>Points for each {form.currency || 'unit'} spent<input type="number" min="0" max="100" step="0.01" value={form.points_per_unit} onChange={(e) => set('points_per_unit', e.target.value)} />
                <span className="muted small">0 turns points off</span>
              </label>
              <label>Each point is worth<input type="number" min="0.0001" max="100" step="0.0001" value={form.point_value} onChange={(e) => set('point_value', e.target.value)} /></label>
              {Number(form.points_per_unit) > 0 && Number(form.point_value) > 0 && (
                <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>
                  Spending 100 {form.currency} earns {Math.floor(100 * Number(form.points_per_unit))} points, worth {(Math.floor(100 * Number(form.points_per_unit)) * Number(form.point_value)).toFixed(2)} {form.currency} off a later visit.
                </p>
              )}
            </div>
          </section>
        </fieldset>

        <ErrorNotice message={problem} />
        {canEdit && <div className="form-actions"><button className="primary" disabled={busy}>Save settings</button></div>}
      </form>
      <StoreLook canEdit={canEdit} />
      <div id="card-payments"><CardConnector canManage={!!account?.isManager} /></div>
    </div>
  );
}

// Logo, colour and delivery or pickup for the online shop (migration 806)
function StoreLook({ canEdit }: { canEdit: boolean }) {
  const [form, setForm] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    rpc('commerce', 'storefront_brand').then((d) => setForm({ ...d, logo_url: d.logo_url || '', brand_color: d.brand_color || '', pickup_note: d.pickup_note || '' }))
      .catch((err: any) => setProblem(err.message));
  }, []);
  if (!form) return problem ? <ErrorNotice message={problem} /> : null;
  const set = (key: string, value: any) => setForm((current: any) => ({ ...current, [key]: value }));
  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        const d = await rpc('commerce', 'save_storefront_brand', { p_data: form });
        setForm({ ...d, logo_url: d.logo_url || '', brand_color: d.brand_color || '', pickup_note: d.pickup_note || '' });
        toast.success('Shop look and pickup saved');
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <form onSubmit={save} className="stack">
      <fieldset disabled={!canEdit || !form.saved} style={{ border: 0, padding: 0, margin: 0 }}>
        <section className="card">
          <h3 className={s.title}>Look and pickup</h3>
          {!form.saved && <p className="muted small">Save your shop name and web address above first.</p>}
          <div className="form-grid">
            <label>Logo link<input type="url" maxLength={500} placeholder="https://..." value={form.logo_url} onChange={(e) => set('logo_url', e.target.value)} />
              <span className="muted small">A web link to a square image. Leave empty to show your first letter.</span>
            </label>
            <label>Brand colour
              <span style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
                <input type="color" value={form.brand_color || '#1f6feb'} onChange={(e) => set('brand_color', e.target.value)} style={{ width: 48, padding: 2 }} aria-label="Pick brand colour" />
                <input maxLength={7} placeholder="#1f6feb" value={form.brand_color} onChange={(e) => set('brand_color', e.target.value)} />
              </span>
              <span className="muted small">Used for the buttons and logo on your shop page.</span>
            </label>
            <label className={s.inlineCheck}><input type="checkbox" checked={form.delivery_enabled} onChange={(e) => set('delivery_enabled', e.target.checked)} /> Deliver to the shopper&rsquo;s address</label>
            <label className={s.inlineCheck}><input type="checkbox" checked={form.pickup_enabled} onChange={(e) => set('pickup_enabled', e.target.checked)} /> Let shoppers collect from the shop (no delivery charge)</label>
            {form.pickup_enabled && (
              <label style={{ gridColumn: '1 / -1' }}>Pickup details<textarea rows={2} maxLength={300} placeholder="e.g. 12 Market Road, open 9am to 6pm" value={form.pickup_note} onChange={(e) => set('pickup_note', e.target.value)} /></label>
            )}
            <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Pickup orders show in Orders with &ldquo;PICKUP&rdquo; at the start of the note. Delivery fees are set under Shipping.</p>
          </div>
        </section>
      </fieldset>
      <ErrorNotice message={problem} />
      {canEdit && form.saved && <div className="form-actions"><button className="primary" disabled={busy}>Save look and pickup</button></div>}
    </form>
  );
}
