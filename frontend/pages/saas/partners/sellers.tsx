import { FormEvent, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Badge, Failed, Loading, PartnersPage, Stat, StripeNote, cash, pct, useData } from '@/components/PartnersKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { count } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';

export default function Sellers() {
  return <AppShell><SellersApp /></AppShell>;
}

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));
const METHODS: Record<string, string> = { bank_transfer: 'Bank transfer', paypal: 'PayPal', cheque: 'Cheque', other: 'Other' };

function SellersApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const { data, error, load } = useData<any>('market', 'seller_data');
  const [seller, setSeller] = useState<any | null>(null);
  const [listing, setListing] = useState<any | null>(null);

  const line = 'The businesses selling through your marketplace: onboarding, fees, listings and what you owe them.';
  const add = <button className="primary" onClick={() => setSeller({})}><Icon name="plus" size={16} /> Add seller</button>;
  if (error) return <PartnersPage title="Sellers" line={line}><Failed what="Sellers" error={error} retry={load} /></PartnersPage>;
  if (!data) return <PartnersPage title="Sellers" line={line} actions={add}><Loading stats={3} columns={7} /></PartnersPage>;
  const cur = data.currency;
  const sellers: any[] = data.sellers;
  const active = sellers.filter((x) => x.status === 'active');

  return (
    <PartnersPage title="Sellers" line={line} actions={add}>
      <div className="stats">
        <Stat label="Active sellers" value={count(active.length)} note={`${count(sellers.filter((x) => x.status === 'onboarding').length)} still onboarding`} />
        <Stat label="Live listings" value={count(data.listings.filter((l: any) => l.status === 'live').length)} note={`${count(data.listings.length)} in all`} />
        <Stat label="Owed to sellers" value={cash(sellers.reduce((sum, x) => sum + Number(x.balance), 0), cur)} note="Sold and not paid out yet" href="/saas/partners/orders" />
      </div>

      <StripeNote />

      {sellers.length === 0 ? (
        <div className="card">
          <EmptyState icon="inventory" title="No sellers yet" line="Add the first business that sells through your marketplace. They can list products once onboarding is done."
            action={canEdit ? { label: 'Add seller', onClick: () => setSeller({}) } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Seller</th><th>Onboarding</th><th className="num">Fee</th><th className="num">Listings</th><th className="num">Sales</th><th className="num">Balance</th><th className="num">Paid out</th><th /></tr></thead>
            <tbody>
              {sellers.map((x) => {
                const steps = [x.details_done, x.agreement_signed, x.payout_ready];
                return (
                  <tr key={x.id}>
                    <td><strong>{x.name}</strong><div className={s.sub}>{[x.contact_name, x.email].filter(Boolean).join(' · ') || 'No contact yet'}</div></td>
                    <td>
                      <Badge status={x.status} />
                      {x.status === 'onboarding' && (
                        <div className={s.sub} title="Details checked, agreement signed, payout details on file">
                          <span className={s.steps}>{steps.map((done, i) => <span key={i} className={`${s.step} ${done ? s.stepDone : ''}`} />)}</span> {steps.filter(Boolean).length} of 3 done
                        </div>
                      )}
                      {x.status !== 'onboarding' && x.payout_method && <div className={s.sub}>{METHODS[x.payout_method]}{x.payout_note ? `: ${x.payout_note}` : ''}</div>}
                    </td>
                    <td className="num">{pct(x.fee_pct)}</td>
                    <td className="num">{x.live_listings} live<div className={s.sub}>{x.listings} in all</div></td>
                    <td className="num">{cash(x.gmv, cur)}<div className={s.sub}>{cash(x.fees, cur)} fees</div></td>
                    <td className="num"><strong>{cash(x.balance, cur)}</strong></td>
                    <td className="num">{cash(x.paid_out, cur)}</td>
                    <td>
                      {canEdit && (
                        <div className="row-actions">
                          {x.status === 'active' && <button className="small" onClick={() => setListing({ seller_id: x.id })}>Add listing</button>}
                          <button className="small" onClick={() => setSeller(x)}>Edit</button>
                        </div>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {sellers.length > 0 && (
        <div className="card">
          <div className={s.cardHead}><h2>Listings</h2>{canEdit && active.length > 0 && <button className="small" onClick={() => setListing({ seller_id: active[0].id })}><Icon name="plus" size={14} /> Add listing</button>}</div>
          {data.listings.length === 0 ? <EmptyState compact icon="item" title="No listings yet" line="Add what each active seller sells, with a price and how many are in stock." /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Listing</th><th>Seller</th><th className="num">Price</th><th className="num">In stock</th><th>Status</th><th /></tr></thead>
                <tbody>
                  {data.listings.map((l: any) => (
                    <tr key={l.id}>
                      <td><strong>{l.title}</strong>{l.sku && <div className={s.sub}>{l.sku}</div>}</td>
                      <td>{l.seller}</td>
                      <td className="num">{cash(l.price, cur)}</td>
                      <td className="num">{l.stock === null ? 'No limit' : count(l.stock)}</td>
                      <td><Badge status={l.status} /></td>
                      <td>{canEdit && <button className="small" onClick={() => setListing(l)}>Edit</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      {seller && <SellerForm seller={seller.id ? seller : null} defaultFee={data.default_fee_pct} onClose={() => setSeller(null)} onSaved={load} />}
      {listing && <ListingForm listing={listing} sellers={sellers.filter((x) => x.status !== 'removed')} onClose={() => setListing(null)} onSaved={load} />}
    </PartnersPage>
  );
}

function SellerForm({ seller, defaultFee, onClose, onSaved }: { seller: any | null; defaultFee: number; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: blank(seller?.name), contact_name: blank(seller?.contact_name), email: blank(seller?.email), phone: blank(seller?.phone),
    status: seller?.status || 'onboarding', fee_pct: blank(seller?.fee_pct ?? defaultFee),
    details_done: !!seller?.details_done, agreement_signed: !!seller?.agreement_signed, payout_ready: !!seller?.payout_ready,
    payout_method: blank(seller?.payout_method), payout_note: blank(seller?.payout_note), notes: blank(seller?.notes)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const ready = form.details_done && form.agreement_signed && form.payout_ready && !!form.payout_method;
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('market', 'save_seller', { p_seller: seller?.id || null, p_data: form });
        toast.success(seller ? 'Seller saved' : 'Seller added', { detail: form.status === 'active' ? `${form.name} can sell now` : `${form.name} is onboarding` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={seller ? 'Edit seller' : 'Add seller'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Business name<input required maxLength={160} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Contact name<input maxLength={160} value={form.contact_name} onChange={(e) => set('contact_name', e.target.value)} /></label>
          <label>Email<input type="email" maxLength={254} value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
          <label>Phone<input type="tel" maxLength={40} value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
          <label>Marketplace fee %<input required type="number" min="0" max="100" step="0.01" value={form.fee_pct} onChange={(e) => set('fee_pct', e.target.value)} /></label>
          <div className={s.checks}>
            <strong>Onboarding</strong>
            <label className={s.inlineCheck}><input type="checkbox" checked={form.details_done} onChange={(e) => set('details_done', e.target.checked)} /> Business details checked</label>
            <label className={s.inlineCheck}><input type="checkbox" checked={form.agreement_signed} onChange={(e) => set('agreement_signed', e.target.checked)} /> Seller agreement signed</label>
            <label className={s.inlineCheck}><input type="checkbox" checked={form.payout_ready} onChange={(e) => set('payout_ready', e.target.checked)} /> Payout details on file</label>
          </div>
          <label>Paid by
            <select value={form.payout_method} onChange={(e) => set('payout_method', e.target.value)}>
              <option value="">Not chosen yet</option>
              {Object.entries(METHODS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label>Payout note<input maxLength={200} value={form.payout_note} onChange={(e) => set('payout_note', e.target.value)} placeholder="For example: Barclays, account ending 4821" /></label>
          <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Keep full bank and card numbers in your bank or Stripe, not here. A short note is enough to find the right account.</p>
          <label>Status
            <select value={form.status} onChange={(e) => set('status', e.target.value)}>
              <option value="onboarding">Onboarding</option>
              <option value="active" disabled={!ready}>Active{ready ? '' : ' (finish onboarding first)'}</option>
              <option value="paused">Paused</option>
              <option value="removed">Removed</option>
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        </div>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>{seller ? 'Save' : 'Add seller'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ListingForm({ listing, sellers, onClose, onSaved }: { listing: any; sellers: any[]; onClose: () => void; onSaved: () => void }) {
  const editing = !!listing.id;
  const [form, setForm] = useState({
    seller_id: blank(listing.seller_id), title: blank(listing.title), sku: blank(listing.sku), price: blank(listing.price),
    stock: blank(listing.stock), status: listing.status || 'live'
  });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('market', 'save_listing', { p_listing: listing.id || null, p_data: form });
        toast.success(editing ? 'Listing saved' : 'Listing added', { detail: form.title });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={editing ? 'Edit listing' : 'Add listing'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Seller
            <select required value={form.seller_id} onChange={(e) => set('seller_id', e.target.value)}>
              {sellers.map((x) => <option key={x.id} value={x.id}>{x.name}{x.status !== 'active' ? ' (not active)' : ''}</option>)}
            </select>
          </label>
          <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>SKU<input maxLength={60} value={form.sku} onChange={(e) => set('sku', e.target.value)} /></label>
          <label>Price<input required type="number" min="0" step="0.01" value={form.price} onChange={(e) => set('price', e.target.value)} /></label>
          <label>In stock<input type="number" min="0" step="1" value={form.stock} onChange={(e) => set('stock', e.target.value)} placeholder="No limit" /></label>
          <label>Status
            <select value={form.status} onChange={(e) => set('status', e.target.value)}>
              <option value="live">Live</option>
              <option value="draft">Draft</option>
              <option value="paused">Paused</option>
            </select>
          </label>
        </div>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>{editing ? 'Save' : 'Add listing'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
