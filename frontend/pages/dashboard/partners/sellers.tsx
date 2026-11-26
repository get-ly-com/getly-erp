import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import { Facts, rowOpener } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Attention, Badge, Failed, FilterBar, Loading, PartnersPage, Stat, StripeNote, cash, matches, pct, useData, useQueryFilter } from '@/components/PartnersKit';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { partnerPost } from '@/lib/partnerApi';
import { useRouter } from 'next/router';
import { getSupabase } from '@/lib/supabase';
import { count } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';
import Skeleton from '@/components/Skeleton';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Sellers() {
  return <AppShell><SellersApp /></AppShell>;
}

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));
const KYC: Record<string, [string, string]> = {
  unverified: ['', 'Not verified'], pending: ['pending', 'Waiting for review'], verified: ['approved', 'Verified'], rejected: ['rejected', 'Rejected']
};
const DOC_KINDS: Record<string, string> = {
  registration: 'Company registration', id: 'ID of owner or director', address: 'Proof of address', bank: 'Bank statement', tax: 'Tax number', other: 'Other'
};
const METHODS: Record<string, string> = { bank_transfer: 'Bank transfer', paypal: 'PayPal', cheque: 'Cheque', other: 'Other', stripe_connect: 'Stripe Connect' };
const STRIPE: Record<string, [string, string]> = { none: ['', 'Not set up'], onboarding: ['pending', 'Waiting for the seller'], ready: ['active', 'Ready for payouts'], restricted: ['overdue', 'Stripe needs more details'] };

function SellersApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const { data, error, load } = useData<any>('market', 'seller_data');
  const [seller, setSeller] = useState<any | null>(null);
  const [listing, setListing] = useState<any | null>(null);
  const [kyc, setKyc] = useState<any | null>(null);
  const [peek, setPeek] = useState<any>(null);
  const [status, setStatus] = useQueryFilter<'all' | 'active' | 'onboarding' | 'paused' | 'removed'>('status', ['all', 'active', 'onboarding', 'paused', 'removed'], 'all');
  const [search, setSearch] = useState('');
  const router = useRouter();
  const [stripeBusy, setStripeBusy] = useState('');

  // Stripe sends the seller back here after onboarding (?seller=…&stripe=done) or when the link ran out (stripe=retry)
  useEffect(() => {
    const id = typeof router.query.seller === 'string' ? router.query.seller : '';
    const how = router.query.stripe;
    if (!id || (how !== 'done' && how !== 'retry') || !account?.isManager) return;
    router.replace('/dashboard/partners/sellers', undefined, { shallow: true });
    if (how === 'done') checkStripe({ id, name: 'the seller' });
    else toast.error('That Stripe link has run out', { detail: 'Open the seller and choose Set up Stripe payouts to make a new one.' });
  }, [router.query.seller, router.query.stripe, account?.isManager]);

  const startStripe = async (x: any) => {
    setStripeBusy(x.id);
    try {
      const out = await partnerPost<any>('/api/market/connect', { action: 'onboard', seller: x.id });
      try { await navigator.clipboard.writeText(out.url); } catch { /* clipboard not allowed */ }
      window.open(out.url, '_blank', 'noopener');
      toast.success('Stripe onboarding link ready', { detail: `It opened in a new tab and was copied, so you can send it to ${x.name}. Stripe checks their identity and bank details; the link works for a few minutes, then make a new one.` });
      load();
    } catch (err: any) { toast.error('Couldn’t start Stripe onboarding', { detail: err.message }); }
    setStripeBusy('');
  };
  const checkStripe = async (x: { id: string; name: string }) => {
    setStripeBusy(x.id);
    try {
      const out = await partnerPost<any>('/api/market/connect', { action: 'refresh', seller: x.id });
      if (out.stripe_status === 'ready') toast.success('Stripe payouts are ready', { detail: 'Payout runs now send this seller their money by Stripe transfer.' });
      else toast.success(`Stripe status: ${STRIPE[out.stripe_status]?.[1] || out.stripe_status}`, { detail: out.due ? `Stripe still needs: ${out.due}` : 'Stripe is still checking their details.' });
      load();
    } catch (err: any) { toast.error('Couldn’t check Stripe', { detail: err.message }); }
    setStripeBusy('');
  };

  const line = 'The businesses selling through your marketplace: onboarding, fees, listings and what you owe them.';
  const add = <button className="primary" onClick={() => setSeller({})}><Icon name="plus" size={16} /> Add seller</button>;
  if (error) return <PartnersPage title="Sellers" line={line}><Failed what="Sellers" error={error} retry={load} /></PartnersPage>;
  if (!data) return <PartnersPage title="Sellers" line={line} actions={add}><Loading stats={3} columns={7} /></PartnersPage>;
  const cur = data.currency;
  const sellers: any[] = data.sellers;
  const active = sellers.filter((x) => x.status === 'active');
  const shown = sellers.filter((x) => (status === 'all' || x.status === status) && matches(search, x.name, x.contact_name, x.email));
  const statusCount = (st: string) => sellers.filter((x) => st === 'all' || x.status === st).length;
  const onboarding = sellers.filter((x) => x.status === 'onboarding');
  const toReview = sellers.filter((x) => x.kyc_status === 'pending');
  const heldBalance = sellers.filter((x) => x.kyc_status !== 'verified' && Number(x.balance) > 0);
  const outOfStock = data.listings.filter((l: any) => l.status === 'live' && l.stock !== null && Number(l.stock) <= 0);
  const clear = () => { setStatus('all'); setSearch(''); };

  return (
    <PartnersPage title="Sellers" line={line} actions={add}>
      {sellers.length > 0 && (
        <Attention clear="Every seller is onboarded and verified, and nothing live is out of stock."
          items={[
            ...(toReview.length ? [{ key: 'kyc', badge: 'Check documents', tone: 'pending', text: <>{toReview.map((x) => x.name).slice(0, 3).join(', ')} sent verification documents to review.</>, action: canEdit ? 'Review' : undefined, onClick: () => setKyc(toReview[0]) }] : []),
            ...(heldBalance.length ? [{ key: 'held', badge: 'Payouts held', tone: 'due', text: <>{cash(heldBalance.reduce((sum, x) => sum + Number(x.balance), 0), cur)} can’t be paid out until {heldBalance.length === 1 ? `${heldBalance[0].name} is` : `${heldBalance.length} sellers are`} verified.</> }] : []),
            ...(onboarding.length ? [{ key: 'onb', badge: 'Onboarding', tone: 'waiting', text: <>{onboarding.length} {onboarding.length === 1 ? 'seller is' : 'sellers are'} still onboarding and can’t list products.</>, action: 'Show them', onClick: () => setStatus('onboarding') }] : []),
            ...(outOfStock.length ? [{ key: 'stock', badge: 'Out of stock', tone: 'overdue', text: <>{outOfStock.length} live {outOfStock.length === 1 ? 'listing is' : 'listings are'} out of stock: {outOfStock.map((l: any) => l.title).slice(0, 3).join(', ')}.</> }] : [])
          ]} />
      )}
      <div className="stats">
        <Stat label="Active sellers" value={count(active.length)} note={`${count(sellers.filter((x) => x.status === 'onboarding').length)} still onboarding`} />
        <Stat label="Live listings" value={count(data.listings.filter((l: any) => l.status === 'live').length)} note={`${count(data.listings.length)} in all`} />
        <Stat label="Owed to sellers" value={cash(sellers.reduce((sum, x) => sum + Number(x.balance), 0), cur)} note="Sold and not paid out yet" href="/dashboard/partners/orders" />
      </div>

      <StripeNote ready={!!data.stripe_ready} />

      {sellers.length === 0 ? (
        <div className="card">
          <EmptyState icon="inventory" title="No sellers yet" line="Add the first business that sells through your marketplace. They can list products once onboarding is done."
            action={canEdit ? { label: 'Add seller', onClick: () => setSeller({}) } : undefined} />
        </div>
      ) : (
        <>
        <FilterBar search={search} onSearch={setSearch} placeholder="Seller, contact or email" active={status !== 'all' || !!search} onClear={clear} shown={shown.length} noun={['seller', 'sellers']}>
          <Segmented label="Status" value={status} onChange={setStatus}
            options={(['all', 'active', 'onboarding', 'paused', 'removed'] as const).map((st) => ({ value: st, label: `${st === 'all' ? 'All' : st[0].toUpperCase() + st.slice(1)} · ${statusCount(st)}` }))} />
        </FilterBar>
        {shown.length === 0 ? (
          <div className="card"><EmptyState compact icon="search" title="No sellers match" line="Try another name or status." action={{ label: 'Clear filters', onClick: clear }} /></div>
        ) : (
        <div className={`card table-wrap ${s.touch}`}>
          <table>
            <thead><tr><th>Seller</th><th>Onboarding</th><th className={s.hideSm}>Verification</th><th className={`num ${s.hideSm}`}>Fee</th><th className={`num ${s.hideSm}`}>Listings</th><th className={`num ${s.hideSm}`}>Sales</th><th className="num">Balance</th><th className={`num ${s.hideSm}`}>Paid out</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((x) => {
                const steps = [x.details_done, x.agreement_signed, x.payout_ready];
                return (
                  <tr key={x.id} {...rowOpener(() => setPeek(x))} tabIndex={0} aria-label={`Open ${x.name}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(x); } }}>
                    <td><strong>{x.name}</strong><div className={s.sub}>{[x.contact_name, x.email].filter(Boolean).join(' · ') || 'No contact yet'}</div></td>
                    <td>
                      <Badge status={x.status} />
                      {x.status === 'onboarding' && (
                        <div className={s.sub} title="Details checked, agreement signed, payout details on file">
                          <span className={s.steps} aria-hidden="true">{steps.map((done, i) => <span key={i} className={`${s.step} ${done ? s.stepDone : ''}`} />)}</span> {steps.filter(Boolean).length} of 3 done
                        </div>
                      )}
                      {x.status !== 'onboarding' && x.payout_method && <div className={s.sub}>{METHODS[x.payout_method]}{x.payout_note ? `: ${x.payout_note}` : ''}</div>}
                    </td>
                    <td className={s.hideSm}>
                      <Badge status={KYC[x.kyc_status]?.[0] || ''} label={KYC[x.kyc_status]?.[1] || 'Not verified'} />
                      <div className={s.sub}>{x.kyc_status === 'verified' ? 'Can be paid out' : 'Payouts held'}{Number(x.documents) ? ` · ${x.documents} ${Number(x.documents) === 1 ? 'document' : 'documents'}` : ''}</div>
                    </td>
                    <td className={`num ${s.hideSm}`}>{pct(x.fee_pct)}</td>
                    <td className={`num ${s.hideSm}`}>{x.live_listings} live<div className={s.sub}>{x.listings} in all</div></td>
                    <td className={`num ${s.hideSm}`}>{cash(x.gmv, cur)}<div className={s.sub}>{cash(x.fees, cur)} fees</div></td>
                    <td className="num"><strong>{cash(x.balance, cur)}</strong></td>
                    <td className={`num ${s.hideSm}`}>{cash(x.paid_out, cur)}</td>
                    <td>
                      {canEdit && (
                        <div className="row-actions">
                          {x.status === 'active' && <button className="small" onClick={() => setListing({ seller_id: x.id })} aria-label={`Add a listing for ${x.name}`}>Add listing</button>}
                          <button className="small" onClick={() => setKyc(x)} aria-label={`Verify ${x.name}`}>Verify</button>
                          <button className="small" onClick={() => setSeller(x)} aria-label={`Edit ${x.name}`}>Edit</button>
                        </div>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          <Drawer open={!!peek} title={peek?.name} subtitle={peek ? [peek.contact_name, peek.email].filter(Boolean).join(' · ') : ''} onClose={() => setPeek(null)}
            footer={peek && canEdit ? <>
              {peek.status === 'active' && <button onClick={() => { setListing({ seller_id: peek.id }); setPeek(null); }}>Add listing</button>}
              <button onClick={() => { setKyc(peek); setPeek(null); }}>Verify</button>
              {account?.isManager && data.stripe_ready && peek.status !== 'removed' && (peek.stripe_status !== 'ready'
                ? <button disabled={stripeBusy === peek.id} aria-busy={stripeBusy === peek.id || undefined} onClick={() => startStripe(peek)}>{peek.stripe_account_id ? 'Continue Stripe set-up' : 'Set up Stripe payouts'}</button>
                : null)}
              {account?.isManager && peek.stripe_account_id && <button disabled={stripeBusy === peek.id} onClick={() => checkStripe(peek)}>Check Stripe status</button>}
              <button className="primary" onClick={() => { setSeller(peek); setPeek(null); }}>Edit</button>
            </> : undefined}>
            {peek && <Facts items={[
              ['Onboarding', <Badge status={peek.status} />],
              ['Verification', KYC[peek.kyc_status]?.[1] || 'Not verified'],
              ['Payout method', peek.payout_method ? METHODS[peek.payout_method] : null],
              ['Stripe payouts', peek.stripe_account_id ? <><Badge status={STRIPE[peek.stripe_status]?.[0] || ''} label={STRIPE[peek.stripe_status]?.[1] || peek.stripe_status} />{peek.stripe_mode === 'test' ? ' (test mode)' : ''}{peek.stripe_due ? <div className={s.sub}>Stripe needs: {peek.stripe_due}</div> : null}</> : (data.stripe_ready ? 'Not set up' : null)],
              ['Fee', pct(peek.fee_pct)],
              ['Documents', Number(peek.documents) ? String(peek.documents) : null],
            ]} />}
          </Drawer>
        </div>
        )}
        </>
      )}

      {sellers.length > 0 && (
        <div className="card">
          <div className={s.cardHead}><h2>Listings</h2>{canEdit && active.length > 0 && <button className="small" onClick={() => setListing({ seller_id: active[0].id })}><Icon name="plus" size={14} /> Add listing</button>}</div>
          {data.listings.length === 0 ? <EmptyState compact icon="item" title="No listings yet" line="Add what each active seller sells, with a price and how many are in stock." /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Listing</th><th className={s.hideSm}>Seller</th><th className="num">Price</th><th className="num">In stock</th><th className={s.hideSm}>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {data.listings.map((l: any) => (
                    <tr key={l.id}>
                      <td><strong>{l.title}</strong>{l.sku && <div className={s.sub}>{l.sku}</div>}</td>
                      <td className={s.hideSm}>{l.seller}</td>
                      <td className="num">{cash(l.price, cur)}</td>
                      <td className="num">{l.stock === null ? 'No limit' : count(l.stock)}{l.stock !== null && Number(l.stock) <= 0 && l.status === 'live' && <div><span className="badge overdue">Out of stock</span></div>}</td>
                      <td className={s.hideSm}><Badge status={l.status} /></td>
                      <td>{canEdit && <button className="small" onClick={() => setListing(l)} aria-label={`Edit ${l.title}`}>Edit</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      {seller && <SellerForm seller={seller.id ? seller : null} defaultFee={data.default_fee_pct} onClose={() => setSeller(null)} onSaved={load} />}
      {kyc && <KycPanel seller={kyc} tenantId={account?.tenantId || ''} canEdit={canEdit} isManager={!!account?.isManager} onClose={() => setKyc(null)} onSaved={load} />}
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
          <label>Payout note<input maxLength={200} value={form.payout_note} onChange={(e) => set('payout_note', e.target.value)} placeholder="e.g. Barclays, account ending 4821" /></label>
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
        <ErrorNotice message={error} />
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
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>{editing ? 'Save' : 'Add listing'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Verification (KYC): documents go to the private "seller-kyc" bucket under <company>/<seller>/, and an owner
// or admin marks the seller verified or rejected with a note. Only verified sellers are paid out.
function KycPanel({ seller, tenantId, canEdit, isManager, onClose, onSaved }: { seller: any; tenantId: string; canEdit: boolean; isManager: boolean; onClose: () => void; onSaved: () => void }) {
  const [info, setInfo] = useState<any | null>(null);
  const [kind, setKind] = useState('registration');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const data = await rpc<any>('market', 'seller_kyc', { p_seller: seller.id });
      setInfo(data);
      setNote(data.kyc_note || '');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, [seller.id]);

  const act = (action: () => Promise<unknown>) => run(async () => {
    try {
      setError('');
      await action();
      await load();
      await onSaved();
    } catch (err: any) { setError(err.message); }
  });

  const upload = (file: File) => act(async () => {
    if (file.size > 20 * 1024 * 1024) throw new Error('Files can be up to 20 MB');
    const safe = file.name.replace(/[^A-Za-z0-9._-]+/g, '-').slice(-80) || 'document';
    const path = `${tenantId}/${seller.id}/${Date.now()}-${safe}`;
    const { error: e } = await getSupabase().storage.from('seller-kyc').upload(path, file, { contentType: file.type, upsert: false });
    if (e) throw new Error(/mime|type/i.test(e.message) ? 'Upload a PDF or a photo (JPG, PNG, WebP or HEIC)' : e.message);
    await rpc('market', 'add_seller_document', { p_seller: seller.id, p_data: { file_path: path, file_name: file.name, kind, size_bytes: file.size } });
    toast.success('Document added', { detail: file.name });
  });

  const open = async (doc: any) => {
    const { data, error: e } = await getSupabase().storage.from('seller-kyc').createSignedUrl(doc.file_path, 300);
    if (e || !data) return setError(e?.message || 'That file couldn’t be opened');
    window.open(data.signedUrl, '_blank', 'noopener');
  };

  const remove = async (doc: any) => {
    if (!(await confirmDialog(`Remove ${doc.file_name}?`))) return;
    act(async () => {
      const path = await rpc<string>('market', 'remove_seller_document', { p_document: doc.id });
      await getSupabase().storage.from('seller-kyc').remove([path]).catch(() => undefined);
    });
  };

  const DONE: Record<string, string> = { pending: 'Sent for review', verified: 'Seller verified', rejected: 'Verification rejected', unverified: 'Set back to not verified' };
  const decide = (status: string) => act(async () => {
    await rpc('market', 'set_seller_kyc', { p_seller: seller.id, p_status: status, p_note: note });
    toast.success(DONE[status] || 'Saved', { detail: status === 'verified' ? `${seller.name} can be paid out now` : undefined });
  });

  const status = info?.kyc_status || seller.kyc_status || 'unverified';
  return (
    <Modal title={`Verify ${seller.name}`} onClose={onClose}>
      <div className="stack">
        <p className="muted" style={{ margin: 0 }}>Check who the seller is before paying them. Payouts are held until a seller is verified.</p>
        <div>
          <Badge status={KYC[status]?.[0] || ''} label={KYC[status]?.[1]} />
          {info?.kyc_reviewed_at && (status === 'verified' || status === 'rejected') && (
            <span className="muted small"> by {info.reviewer || 'a reviewer'} on {formatDate(info.kyc_reviewed_at)}</span>
          )}
        </div>

        {!info ? <div role="status" aria-label="Loading documents"><Skeleton height={14} /><Skeleton height={14} width="62%" style={{ marginTop: 8 }} /></div> : info.documents.length === 0 ? (
          <p className="muted small">No documents yet. Add a company registration, an ID for the owner, and a recent bank statement.</p>
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Document</th><th>Type</th><th>Added</th><th /></tr></thead>
              <tbody>
                {info.documents.map((d: any) => (
                  <tr key={d.id}>
                    <td><button className="link" onClick={() => open(d)}>{d.file_name}</button></td>
                    <td>{DOC_KINDS[d.kind] || d.kind}</td>
                    <td>{formatDate(d.created_at)}</td>
                    <td>{canEdit && <button className="ghost small danger" disabled={busy} onClick={() => remove(d)}>Remove</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}

        {canEdit && (
          <div className="form-grid">
            <label>Type of document
              <select value={kind} onChange={(e) => setKind(e.target.value)}>
                {Object.entries(DOC_KINDS).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
              </select>
            </label>
            <label>File (PDF or photo, up to 20 MB)
              <input type="file" disabled={busy} accept="application/pdf,image/jpeg,image/png,image/webp,image/heic"
                onChange={(e) => { const f = e.target.files?.[0]; if (f) upload(f); e.target.value = ''; }} />
            </label>
            <label style={{ gridColumn: '1 / -1' }}>Reviewer notes
              <textarea rows={2} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="What was checked, or what the seller needs to fix" />
            </label>
          </div>
        )}

        <ErrorNotice message={error} />
        <div className="form-actions">
          {canEdit && status !== 'pending' && status !== 'verified' && <button disabled={busy} onClick={() => decide('pending')}>Send for review</button>}
          {isManager && status !== 'verified' && <button className="primary" disabled={busy} onClick={() => decide('verified')}>Mark verified</button>}
          {isManager && status !== 'rejected' && <button className="danger" disabled={busy} onClick={() => decide('rejected')}>Reject</button>}
          {isManager && status === 'verified' && <button disabled={busy} onClick={() => decide('unverified')}>Withdraw verification</button>}
          <button type="button" onClick={onClose}>Close</button>
        </div>
        {!isManager && <p className="muted small" style={{ margin: 0 }}>Owners and admins verify or reject sellers.</p>}
      </div>
    </Modal>
  );
}
