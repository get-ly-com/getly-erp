import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Attention, Badge, Failed, FilterBar, Loading, PartnersPage, Stat, cash, matches, pct, useData } from '@/components/PartnersKit';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Affiliate links for partners: a link with a code (/api/a/<code>) sets a cookie for the cookie days and records the
// click. Sales come from the cookie at checkout, the link's coupon, a new subscription for a customer the link brought
// in, or are added here by order or subscription number. After the hold, paid sales earn commission as ordinary
// partner commission (market.commissions), so they go on statements and bills like the rest. Migration 876.

export default function Affiliates() {
  return <AppShell><AffiliatesApp /></AppShell>;
}

type LinkRow = {
  id: string; code: string; name: string; destination: string | null; commission_pct: number | null; discount_code_id: string | null;
  coupon: string | null; active: boolean; created_at: string; partner_id: string; partner: string; partner_status: string; rate: number;
  clicks: number; clicks_30d: number; sales: number; pending: number; revenue: number; commission: number;
};
type Sale = {
  id: string; link_id: string; code: string; link: string; partner_id: string; partner: string; via: string;
  order_id: string | null; order_number: number | null; order_status: string | null;
  subscription_id: string | null; subscription_number: number | null; subscription_status: string | null;
  email: string | null; amount: number; currency: string | null; commission_pct: number; commission: number;
  status: 'pending' | 'approved' | 'reversed'; reason: string | null; created_at: string; decided_at: string | null; hold_until: string;
  statement_id: string | null; statement_number: string | null;
};
type Data = {
  settings: { cookie_days: number; hold_days: number }; currency: string; shop_slug: string | null;
  links: LinkRow[]; conversions: Sale[]; daily: { day: string; clicks: number; sales: number }[];
  partners: { id: string; name: string; status: string; rate: number }[];
  coupons: { id: string; code: string; kind: string; value: number }[];
  can_edit: boolean; can_manage: boolean;
};

const VIA: Record<string, string> = { cookie: 'Link click', coupon: 'Link coupon', customer: 'Returning customer', manual: 'Added by staff' };
const SALE_BADGE: Record<string, [string, string]> = { pending: ['pending', 'In hold'], approved: ['approved', 'Earned'], reversed: ['cancelled', 'Doesn’t count'] };

const linkUrl = (code: string) => `${typeof window !== 'undefined' ? window.location.origin : ''}/api/a/${code}`;

function AffiliatesApp() {
  const account = useAccount();
  const { data, error, load } = useData<Data>('market', 'affiliate_data');
  const [q, setQ] = useState('');
  const [partner, setPartner] = useState('');
  const [view, setView] = useState<'all' | 'pending' | 'approved' | 'reversed'>('all');
  const [editing, setEditing] = useState<LinkRow | 'new' | null>(null);
  const [adding, setAdding] = useState(false);
  const [reversing, setReversing] = useState<Sale | null>(null);
  const { busy, run } = useSubmit();

  const settle = (quiet = false) => run(async () => {
    try {
      const result: any = await rpc('market', 'calculate_commissions');
      await load();
      if (!quiet) {
        if (result.added || result.removed) toast.success('Sales brought up to date', { detail: `${result.added} commission ${result.added === 1 ? 'line' : 'lines'} added, ${result.removed} taken off` });
        else toast.info('Already up to date');
      }
    } catch (err: any) {
      if (!quiet) toast.error('Sales weren’t worked out', { detail: err.message });
    }
  });
  // Sales whose hold ended since the last visit
  useEffect(() => { if (account?.canEdit) settle(true); }, [account?.canEdit]); // eslint-disable-line react-hooks/exhaustive-deps

  const links = useMemo(() => (data?.links || []).filter((l) => (!partner || l.partner_id === partner) && matches(q, l.name, l.code, l.partner, l.coupon)), [data, partner, q]);
  const allSales = useMemo(() => (data?.conversions || []).filter((x) => !partner || x.partner_id === partner), [data, partner]);
  const sales = allSales.filter((x) => view === 'all' || x.status === view);

  const line = 'Links with a code for each partner. Clicks are tracked, paid sales earn commission after the hold, and it is paid on the usual statements.';
  const actions = data && (
    <>
      {data.can_edit && <button onClick={() => settle()} disabled={busy}>Work out again</button>}
      {data.can_edit && data.links.length > 0 && <button onClick={() => setAdding(true)}>Add a sale</button>}
      {data.can_edit && data.partners.length > 0 && <button className="primary" onClick={() => setEditing('new')}><Icon name="plus" size={16} /> New link</button>}
    </>
  );
  if (error) return <PartnersPage title="Affiliate links" line={line}><Failed what="Affiliate links" error={error} retry={load} /></PartnersPage>;
  if (!data) return <PartnersPage title="Affiliate links" line={line}><Loading stats={4} columns={7} /></PartnersPage>;
  const cur = data.currency;

  const clicks30 = data.daily.reduce((n, d) => n + Number(d.clicks), 0);
  const sales30 = data.daily.reduce((n, d) => n + Number(d.sales), 0);
  const pendingSales = allSales.filter((x) => x.status === 'pending');
  const earned = allSales.filter((x) => x.status === 'approved').reduce((n, x) => n + Number(x.commission), 0);
  const revenue = allSales.filter((x) => x.status !== 'reversed').reduce((n, x) => n + Number(x.amount), 0);
  const notOnStatement = allSales.filter((x) => x.status === 'approved' && !x.statement_id && Number(x.commission) > 0);

  const copy = async (code: string) => {
    try { await navigator.clipboard.writeText(linkUrl(code)); toast.success('Link copied'); } catch { toast.error('Copy didn’t work', { detail: linkUrl(code) }); }
  };
  const remove = (l: LinkRow) => run(async () => {
    const used = l.clicks > 0 || l.sales > 0;
    if (!(await confirmDialog(used ? `Switch off ${l.name}? It has clicks or sales, so it stays in the list for its history. The link stops working.` : `Delete ${l.name}? It has no clicks yet.`))) return;
    try {
      const result: any = await rpc('market', 'affiliate_delete_link', { p_id: l.id });
      toast.success(result.deleted ? 'Link deleted' : 'Link switched off');
      await load();
    } catch (err: any) {
      toast.error('Link wasn’t changed', { detail: err.message });
    }
  });
  const switchOn = (l: LinkRow) => run(async () => {
    try {
      await rpc('market', 'affiliate_save_link', { p_id: l.id, p_data: { partner_id: l.partner_id, name: l.name, code: l.code, destination: l.destination, commission_pct: l.commission_pct, discount_code_id: l.discount_code_id, active: true } });
      toast.success('Link switched on');
      await load();
    } catch (err: any) {
      toast.error('Link wasn’t switched on', { detail: err.message });
    }
  });

  if (data.partners.length === 0) {
    return (
      <PartnersPage title="Affiliate links" line={line}>
        <div className="card"><EmptyState icon="partners" title="Add a partner first" line="Affiliate links belong to a partner, so their commission lands on the partner's statements." action={{ label: 'Open partners', href: '/dashboard/partners/list' }} /></div>
      </PartnersPage>
    );
  }

  return (
    <PartnersPage title="Affiliate links" line={line} actions={actions}>
      <Attention clear="No sales waiting. Every earned sale is on a statement or ready for the next one."
        items={[
          ...(pendingSales.length ? [{ key: 'hold', badge: 'In hold', tone: 'pending', text: <>{pendingSales.length} {pendingSales.length === 1 ? 'sale is' : 'sales are'} in the {data.settings.hold_days} day hold. They earn commission if still paid after it.</>, action: 'Show', onClick: () => setView('pending') }] : []),
          ...(notOnStatement.length ? [{ key: 'stmt', badge: 'Not on a statement', tone: 'due', text: <>{cash(notOnStatement.reduce((n, x) => n + Number(x.commission), 0), cur)} affiliate commission is earned and waiting for a statement.</>, action: 'Open commissions', href: '/dashboard/partners/commissions' }] : []),
          ...(!data.shop_slug ? [{ key: 'shop', badge: 'No shop', tone: 'waiting', text: <>Links without their own page go to the home page until the online shop is switched on.</>, action: 'Shop settings', href: '/dashboard/shop/settings' }] : [])
        ]} />

      <div className="stats">
        <Stat label="Clicks, last 30 days" value={clicks30.toLocaleString()} note={`${data.links.filter((l) => l.active).length} live ${data.links.filter((l) => l.active).length === 1 ? 'link' : 'links'}`} />
        <Stat label="Sales, last 30 days" value={sales30.toLocaleString()} note={clicks30 ? `${pct((sales30 / clicks30) * 100)} of clicks` : 'No clicks yet'} />
        <Stat label="Sales from affiliates" value={cash(revenue, cur)} note="Counted sales, all time" />
        <Stat label="Commission earned" value={cash(earned, cur)} note={pendingSales.length ? `${cash(pendingSales.reduce((n, x) => n + Number(x.commission || 0), 0), cur)} more in hold` : 'After the hold'} href="/dashboard/partners/commissions" />
      </div>

      <FilterBar search={q} onSearch={setQ} placeholder="Search links, codes or partners" active={!!q || !!partner} onClear={() => { setQ(''); setPartner(''); }} shown={links.length} noun={['link', 'links']}>
        {data.partners.length > 1 && (
          <label>Partner
            <select value={partner} onChange={(e) => setPartner(e.target.value)}>
              <option value="">Everyone</option>
              {data.partners.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
        )}
      </FilterBar>

      <div className="card">
        <div className={s.cardHead}><h2>Links</h2></div>
        {links.length === 0 ? (
          <EmptyState compact icon="partners" title={data.links.length ? 'No links match' : 'No affiliate links yet'}
            line={data.links.length ? 'Nothing fits this search.' : 'Make a link for a partner to share. Each click is counted and sales are tied back to it.'}
            action={data.links.length ? { label: 'Clear filters', onClick: () => { setQ(''); setPartner(''); } } : data.can_edit ? { label: 'New link', onClick: () => setEditing('new') } : undefined} />
        ) : (
          <div className={`table-wrap ${s.touch}`}>
            <table>
              <thead><tr><th>Link</th><th className={s.hideSm}>Partner</th><th className={`num ${s.hideSm}`}>Rate</th><th className="num">Clicks</th><th className="num">Sales</th><th className={`num ${s.hideSm}`}>Sales value</th><th className="num">Commission</th><th /></tr></thead>
              <tbody>
                {links.map((l) => (
                  <tr key={l.id}>
                    <td className="wrap">
                      <strong>{l.name}</strong> {!l.active && <Badge status="ended" label="Off" />}
                      <div className={s.sub}><code>/api/a/{l.code}</code>{l.coupon && <> · coupon {l.coupon}</>}</div>
                    </td>
                    <td className={s.hideSm}>{l.partner}{l.partner_status !== 'active' && <div className={s.sub}>Partner {l.partner_status}</div>}</td>
                    <td className={`num ${s.hideSm}`}>{pct(l.rate)}{l.commission_pct == null && <div className={s.sub}>partner rate</div>}</td>
                    <td className="num">{Number(l.clicks).toLocaleString()}<div className={s.sub}>{l.clicks_30d} in 30 days</div></td>
                    <td className="num">{l.sales}{l.pending > 0 && <div className={s.sub}>{l.pending} in hold</div>}</td>
                    <td className={`num ${s.hideSm}`}>{cash(l.revenue, cur)}</td>
                    <td className="num"><strong>{cash(l.commission, cur)}</strong></td>
                    <td>
                      <div className="row-actions">
                        {l.active && <button className="small" onClick={() => copy(l.code)} aria-label={`Copy the link for ${l.name}`}>Copy link</button>}
                        {data.can_edit && <button className="small ghost" onClick={() => setEditing(l)} aria-label={`Edit ${l.name}`}>Edit</button>}
                        {data.can_edit && (l.active
                          ? <button className="small ghost danger" disabled={busy} onClick={() => remove(l)} aria-label={`${l.clicks || l.sales ? 'Switch off' : 'Delete'} ${l.name}`}>{l.clicks || l.sales ? 'Switch off' : 'Delete'}</button>
                          : <button className="small ghost" disabled={busy} onClick={() => switchOn(l)}>Switch on</button>)}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="card">
        <div className={s.cardHead}>
          <h2>Sales</h2>
          <Segmented label="Sales" value={view} onChange={setView}
            options={(['all', 'pending', 'approved', 'reversed'] as const).map((v) => ({ value: v, label: `${v === 'all' ? 'All' : SALE_BADGE[v][1]} · ${allSales.filter((x) => v === 'all' || x.status === v).length}` }))} />
        </div>
        {sales.length === 0 ? (
          <EmptyState compact icon="money" title="No sales here yet" line="A sale shows up when someone buys after clicking a link, uses a link's coupon, or you add one by its order number." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Date</th><th>Sale</th><th className={s.hideSm}>Link</th><th className={`num ${s.hideSm}`}>Value</th><th className="num">Commission</th><th>Status</th><th /></tr></thead>
              <tbody>
                {sales.map((x) => (
                  <tr key={x.id}>
                    <td>{formatDate(x.created_at)}</td>
                    <td className="wrap">
                      {x.order_id ? <>Order #{x.order_number}</> : x.subscription_id ? <Link href="/dashboard/subscriptions/list">Subscription {x.subscription_number}</Link> : 'Removed'}
                      <div className={s.sub}>{VIA[x.via] || x.via}{x.email ? ` · ${x.email}` : ''}</div>
                    </td>
                    <td className={s.hideSm}>{x.link}<div className={s.sub}>{x.partner}</div></td>
                    <td className={`num ${s.hideSm}`}>{cash(x.amount, x.currency || cur)}</td>
                    <td className="num"><strong>{x.status === 'reversed' ? '-' : cash(x.commission, cur)}</strong>{x.status !== 'reversed' && Number(x.commission_pct) > 0 && <div className={s.sub}>{pct(x.commission_pct)}</div>}</td>
                    <td>
                      <span className={`badge ${SALE_BADGE[x.status][0]}`}>{SALE_BADGE[x.status][1]}</span>
                      <div className={s.sub}>
                        {x.status === 'pending' ? (x.reason || `Until ${formatDate(x.hold_until)}`) : x.status === 'reversed' ? x.reason : x.statement_number ? `On ${x.statement_number}` : 'Next statement'}
                      </div>
                    </td>
                    <td>
                      {data.can_manage && x.status !== 'reversed' && !x.statement_id && (
                        <button className="small ghost danger" onClick={() => setReversing(x)} aria-label={`Mark ${x.order_number ? `order ${x.order_number}` : 'this sale'} as not counting`}>Doesn’t count</button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      {data.can_manage ? <SettingsCard settings={data.settings} onSaved={load} /> : (
        <p className="muted small">Cookies last {data.settings.cookie_days} days and sales are held for {data.settings.hold_days} days before they earn commission. Owners and admins can change this.</p>
      )}
      <p className="muted small">For the storefront to credit link clicks at checkout it calls /api/affiliate/attach with the order number and email. Coupons on links work at checkout and in the shop register today.</p>

      {editing && <LinkForm data={data} initial={editing === 'new' ? null : editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
      {adding && <SaleForm links={data.links.filter((l) => l.active)} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); settle(true); }} />}
      {reversing && <ReverseForm sale={reversing} onClose={() => setReversing(null)} onSaved={() => { setReversing(null); load(); }} />}
    </PartnersPage>
  );
}

function LinkForm({ data, initial, onClose, onSaved }: { data: Data; initial: LinkRow | null; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    partner_id: initial?.partner_id || data.partners.find((p) => p.status === 'active')?.id || data.partners[0]?.id || '',
    name: initial?.name || '', code: initial?.code || '', destination: initial?.destination || '',
    commission_pct: initial?.commission_pct != null ? String(initial.commission_pct) : '', discount_code_id: initial?.discount_code_id || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm({ ...form, [k]: v });
  const partnerRate = data.partners.find((p) => p.id === form.partner_id)?.rate;
  const coupons = data.coupons.concat(initial?.discount_code_id && !data.coupons.some((c) => c.id === initial.discount_code_id)
    ? [{ id: initial.discount_code_id, code: initial.coupon || 'Current coupon', kind: '', value: 0 }] : []);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setError('');
      try {
        await rpc('market', 'affiliate_save_link', { p_id: initial?.id || null, p_data: { ...form, active: initial ? initial.active : true } });
        toast.success(initial ? 'Link saved' : 'Link made', { detail: initial ? undefined : 'Copy it from the list and send it to the partner' });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={initial ? 'Edit affiliate link' : 'New affiliate link'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Partner
            <select required value={form.partner_id} onChange={(e) => set('partner_id', e.target.value)}>
              {data.partners.map((p) => <option key={p.id} value={p.id}>{p.name}{p.status !== 'active' ? ` (${p.status})` : ''}</option>)}
            </select>
          </label>
          <label>Name<input value={form.name} maxLength={120} placeholder="For example Blog sidebar" onChange={(e) => set('name', e.target.value)} /></label>
          <label>Code<input value={form.code} maxLength={40} placeholder="Made for you if empty" pattern="[a-z0-9][a-z0-9\-]{2,39}" title="3 to 40 lowercase letters, numbers or dashes"
            onChange={(e) => set('code', e.target.value.toLowerCase().replace(/[^a-z0-9-]/g, ''))} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Send people to
            <input value={form.destination} maxLength={500} placeholder={data.shop_slug ? `/shop/${data.shop_slug} (the shop) if empty` : 'A page starting with / or an https:// address'} onChange={(e) => set('destination', e.target.value)} />
          </label>
          <label>Commission rate (%)
            <input type="number" min={0} max={100} step="0.01" inputMode="decimal" value={form.commission_pct} placeholder={partnerRate != null ? `${partnerRate} (partner rate)` : 'Partner rate'} onChange={(e) => set('commission_pct', e.target.value)} />
          </label>
          <label>Coupon for this link
            <select value={form.discount_code_id} onChange={(e) => set('discount_code_id', e.target.value)}>
              <option value="">None</option>
              {coupons.map((c) => <option key={c.id} value={c.id}>{c.code}{c.kind === 'percent' ? ` (${c.value}% off)` : c.kind === 'fixed' ? ` (${c.value} off)` : c.kind === 'free_shipping' ? ' (free delivery)' : ''}</option>)}
            </select>
          </label>
        </div>
        <p className="muted small">Orders that use the coupon count for this link even without a click. Make coupons in <Link href="/dashboard/shop/discounts">Discounts</Link>.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !form.partner_id} aria-busy={busy || undefined}>{busy ? 'Saving…' : initial ? 'Save link' : 'Make link'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function SaleForm({ links, onClose, onSaved }: { links: LinkRow[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ link_id: links[0]?.id || '', kind: 'order', number: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setError('');
      try {
        await rpc('market', 'affiliate_add_conversion', { p_data: form });
        toast.success('Sale added', { detail: 'It earns commission after the hold, if still paid' });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Add a sale to a link" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Link
            <select required value={form.link_id} onChange={(e) => setForm({ ...form, link_id: e.target.value })}>
              {links.map((l) => <option key={l.id} value={l.id}>{l.name} ({l.partner})</option>)}
            </select>
          </label>
          <label>Sale
            <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>
              <option value="order">Shop order</option>
              <option value="subscription">Subscription</option>
            </select>
          </label>
          <label>{form.kind === 'order' ? 'Order number' : 'Subscription number'}
            <input required inputMode="numeric" value={form.number} placeholder="1042" onChange={(e) => setForm({ ...form, number: e.target.value.replace(/\D/g, '') })} />
          </label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !form.link_id || !form.number} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add sale'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ReverseForm({ sale, onClose, onSaved }: { sale: Sale; onClose: () => void; onSaved: () => void }) {
  const [reason, setReason] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setError('');
      try {
        await rpc('market', 'affiliate_reverse', { p_id: sale.id, p_reason: reason });
        toast.success('Sale no longer counts', { detail: 'Its commission is taken off' });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="This sale doesn’t count" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">{sale.order_number ? `Order #${sale.order_number}` : `Subscription ${sale.subscription_number}`} on {sale.link} ({sale.partner}). Any commission not on a statement yet is taken off. This can’t be undone.</p>
        <label>Why
          <textarea required maxLength={300} rows={3} value={reason} placeholder="For example a test order, or the customer came in another way" onChange={(e) => setReason(e.target.value)} />
        </label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary danger" disabled={busy || !reason.trim()} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Doesn’t count'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function SettingsCard({ settings, onSaved }: { settings: Data['settings']; onSaved: () => void }) {
  const [form, setForm] = useState({ cookie_days: String(settings.cookie_days), hold_days: String(settings.hold_days) });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const changed = form.cookie_days !== String(settings.cookie_days) || form.hold_days !== String(settings.hold_days);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setError('');
      try {
        await rpc('market', 'affiliate_save_settings', { p_data: form });
        toast.success('Affiliate settings saved');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <form className="card" onSubmit={submit}>
      <div className={s.cardHead}><h2>Settings</h2></div>
      <div className="form-grid">
        <label>Cookie lasts (days)
          <input type="number" min={1} max={365} required value={form.cookie_days} onChange={(e) => setForm({ ...form, cookie_days: e.target.value })} />
        </label>
        <label>Hold before commission (days)
          <input type="number" min={0} max={120} required value={form.hold_days} onChange={(e) => setForm({ ...form, hold_days: e.target.value })} />
        </label>
      </div>
      <p className="muted small">A click counts for sales within the cookie days; the last link clicked wins. The hold gives time for refunds before commission is earned.</p>
      <ErrorNotice message={error} />
      <div className="form-actions"><button className="primary" disabled={busy || !changed}>{busy ? 'Saving…' : 'Save settings'}</button></div>
    </form>
  );
}
