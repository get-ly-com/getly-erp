import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Refer a friend. Each customer gets a code (an ordinary shop discount code, one use per customer) and a share link
// /api/r/<code>. The friend gets the discount on their first order; once that order is paid the referrer gets a
// single-use coupon or store credit. Own codes, repeat buyers and friends referred before are refused at checkout,
// rewards are capped per 30 days, and a refund takes back an unused reward. All through marketing.referral_* (876).

export default function ReferralsPage() {
  return <AppShell><ReferralsApp /></AppShell>;
}

type Settings = {
  enabled: boolean; friend_kind: 'percent' | 'fixed'; friend_value: number; friend_min_subtotal: number | null;
  reward_kind: 'coupon' | 'credit'; reward_coupon_kind: 'percent' | 'fixed'; reward_value: number; reward_account_id: string | null;
  max_rewards_30d: number; share_message: string | null;
};
type Code = { id: string; code: string; active: boolean; visits: number; created_at: string; customer_id: string; customer: string; email: string; friends: number; rewarded: number; revenue: number };
type Referral = {
  id: string; status: 'pending' | 'rewarded' | 'rejected' | 'reversed'; reason: string | null; friend_email: string | null; order_id: string | null;
  order_number: number | null; order_total: number | null; currency: string | null; reward_kind: string | null; reward_value: number | null;
  reward_code: string | null; rewarded_at: string | null; created_at: string; code: string; referrer: string | null; order_status: string | null;
  reward_used: boolean | null;
};
type Overview = {
  settings: Settings; shop: { slug: string; enabled: boolean; currency: string } | null; currency: string;
  stats: { codes: number; visits: number; friends: number; pending: number; rewarded: number; rejected: number; reward_value: number; coupons_used: number; revenue: number };
  codes: Code[]; referrals: Referral[]; customers: { id: string; name: string; email: string }[]; customers_with_orders: number;
  accounts: { id: string; name: string; code: string }[]; can_edit: boolean; can_manage: boolean;
};

const STATUS: Record<Referral['status'], { label: string; badge: string }> = {
  pending: { label: 'Waiting for payment', badge: 'pending' },
  rewarded: { label: 'Rewarded', badge: 'paid' },
  rejected: { label: 'Not rewarded', badge: 'cancelled' },
  reversed: { label: 'Reward taken back', badge: 'cancelled' }
};
const money = (v: number | null | undefined, currency?: string | null) =>
  `${currency || ''} ${Number(v || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`.trim();
const offer = (kind: string, value: number, currency: string) => (kind === 'percent' ? `${Number(value)}% off` : `${money(value, currency)} off`);
const shareUrl = (code: string) => `${typeof window !== 'undefined' ? window.location.origin : ''}/api/r/${code}`;

type View = 'all' | Referral['status'];

function ReferralsApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('all');
  const [giving, setGiving] = useState(false);
  const [setup, setSetup] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('marketing', 'referral_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const act = (fn: () => Promise<unknown>, done: string) => run(async () => {
    try { await fn(); toast.success(done); await load(); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Refer a friend" line="Customers share their code, friends get money off their first order, and the customer is rewarded once that order is paid.">
      {data?.can_manage && <button onClick={() => setSetup(true)}>Programme settings</button>}
      {data?.can_edit && <button className="primary" onClick={() => setGiving(true)}>Give a code</button>}
    </PageHead>
  );

  const term = q.trim().toLowerCase();
  const codes = useMemo(() => (data?.codes || []).filter((c) => !term || `${c.code} ${c.customer} ${c.email}`.toLowerCase().includes(term)), [data, term]);
  const referrals = useMemo(() => (data?.referrals || []).filter((r) => view === 'all' || r.status === view), [data, view]);

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Referrals didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={5} /></div>;

  const st = data.settings;
  const cur = data.currency;
  const s = data.stats;
  const rewardText = st.reward_kind === 'credit' ? `${money(st.reward_value, cur)} store credit` : `a ${offer(st.reward_coupon_kind, st.reward_value, cur)} coupon`;

  const copy = async (text: string, what: string) => {
    try { await navigator.clipboard.writeText(text); toast.success(`${what} copied`); } catch { toast.error('Copy didn’t work', { detail: text }); }
  };
  const message = (c: Code) => `${st.share_message || `Here is ${offer(st.friend_kind, st.friend_value, cur)} your first order with code ${c.code}.`} ${shareUrl(c.code)}`.trim();
  const remove = async (c: Code) => {
    const used = c.friends > 0;
    if (!(await confirmDialog(used ? `Switch off ${c.code}? Friends have used it, so it stays for the history. It stops working at checkout.` : `Delete ${c.code} for ${c.customer}? It hasn’t been used.`))) return;
    act(() => rpc('marketing', 'referral_code_delete', { p_id: c.id }), used ? 'Code switched off' : 'Code deleted');
  };
  const bulk = () => act(async () => {
    const result: any = await rpc('marketing', 'referral_codes_bulk');
    if (!result.made) throw new Error('Every customer with a paid order already has a code');
  }, 'Codes made for customers with paid orders');

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      {!st.enabled && (
        <div className="notice">
          The programme is switched off, so referral codes don’t work at checkout yet.{' '}
          {data.can_manage ? <button type="button" className="link" onClick={() => setSetup(true)}>Set it up and switch it on</button> : 'An owner or admin can switch it on.'}
        </div>
      )}
      {st.enabled && !data.shop?.enabled && <div className="notice">Share links send friends to your shop, which isn’t open yet. Codes still work at the shop register. <Link href="/dashboard/shop/settings">Shop settings</Link></div>}

      <div className="card">
        <p style={{ margin: 0 }}><strong>The offer:</strong> friends get {offer(st.friend_kind, st.friend_value, cur)} their first order{st.friend_min_subtotal ? ` over ${money(st.friend_min_subtotal, cur)}` : ''}. The customer who referred them gets {rewardText} when that order is paid, up to {st.max_rewards_30d} rewards in 30 days.</p>
      </div>

      <div className="stats">
        <Stat label="Share link visits" value={Number(s.visits).toLocaleString()} note={`${s.codes} active ${s.codes === 1 ? 'code' : 'codes'}`} />
        <Stat label="Friends who ordered" value={Number(s.friends).toLocaleString()} note={Number(s.visits) ? `${pctText(Number(s.friends), Number(s.visits))} of visits` : 'No visits yet'} />
        <Stat label="Rewards given" value={Number(s.rewarded).toLocaleString()} note={s.pending ? `${s.pending} waiting for payment` : `${s.coupons_used} reward coupons used`} tone={s.pending ? 'warn' : undefined} />
        <Stat label="Sales from friends" value={money(s.revenue, cur)} note="Paid first orders, after refunds" />
      </div>

      <div className="card">
        <div className={m.toolbar}>
          <h2 style={{ margin: 0, flex: '1 1 auto' }}>Customer codes</h2>
          <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search by code or customer" aria-label="Search codes" />
          {data.can_edit && data.customers_with_orders > 0 && <button disabled={busy} onClick={bulk}>Codes for {data.customers_with_orders} {data.customers_with_orders === 1 ? 'customer' : 'customers'} with orders</button>}
        </div>
        <p className="sr-only" role="status" aria-live="polite">{codes.length} {codes.length === 1 ? 'code' : 'codes'} shown</p>
        {codes.length === 0 ? (
          <EmptyState compact icon="partners" title={data.codes.length ? 'No codes match' : 'No referral codes yet'}
            line={data.codes.length ? 'Nothing fits this search.' : 'Give a code to a happy customer, or make codes for everyone who has bought from you.'}
            action={data.codes.length ? { label: 'Clear search', onClick: () => setQ('') } : data.can_edit ? { label: 'Give a code', onClick: () => setGiving(true) } : undefined} />
        ) : (
          <div className="table-wrap">
            <table>
              <caption className="sr-only">Customer referral codes</caption>
              <thead><tr><th scope="col">Customer</th><th scope="col">Code</th><th scope="col" className={`num ${m.hideSm}`}>Visits</th><th scope="col" className="num">Friends</th><th scope="col" className={`num ${m.hideSm}`}>Rewarded</th><th scope="col" className={`num ${m.hideSm}`}>Sales</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {codes.map((c) => (
                  <tr key={c.id}>
                    <td className="wrap"><strong>{c.customer}</strong><div className="muted small">{c.email}</div></td>
                    <td><code>{c.code}</code>{!c.active && <> <span className="badge cancelled">Off</span></>}</td>
                    <td className={`num ${m.hideSm}`}>{c.visits.toLocaleString()}</td>
                    <td className="num">{c.friends}</td>
                    <td className={`num ${m.hideSm}`}>{c.rewarded}</td>
                    <td className={`num ${m.hideSm}`}>{money(c.revenue, cur)}</td>
                    <td className="row-actions">
                      {c.active && <button className="small" onClick={() => copy(shareUrl(c.code), 'Link')} aria-label={`Copy the share link for ${c.customer}`}>Copy link</button>}
                      {c.active && <button className="small ghost" onClick={() => copy(message(c), 'Message')} aria-label={`Copy a share message for ${c.customer}`}>Copy message</button>}
                      {data.can_edit && c.active && <button className="small ghost danger" disabled={busy} onClick={() => remove(c)} aria-label={`${c.friends ? 'Switch off' : 'Delete'} ${c.code}`}>{c.friends ? 'Switch off' : 'Delete'}</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="card">
        <div className={m.toolbar}>
          <h2 style={{ margin: 0, flex: '1 1 auto' }}>Friends referred</h2>
          <Segmented label="Filter referrals" value={view} onChange={setView}
            options={(['all', 'pending', 'rewarded', 'rejected', 'reversed'] as View[]).map((v) => ({ value: v, label: `${v === 'all' ? 'All' : STATUS[v].label} ${data.referrals.filter((r) => v === 'all' || r.status === v).length}` }))} />
        </div>
        {referrals.length === 0 ? (
          <EmptyState compact icon="party" title="No friends here yet" line="A friend shows up when they use a referral code at checkout." />
        ) : (
          <div className="table-wrap">
            <table>
              <caption className="sr-only">Friends referred</caption>
              <thead><tr><th scope="col">Friend</th><th scope="col" className={m.hideSm}>Referred by</th><th scope="col" className="num">First order</th><th scope="col">Status</th><th scope="col" className={m.hideSm}>Reward</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {referrals.map((r) => (
                  <tr key={r.id}>
                    <td className="wrap">{r.friend_email || 'Friend'}<div className="muted small">{formatDate(r.created_at)}</div></td>
                    <td className={`wrap ${m.hideSm}`}>{r.referrer || 'Removed customer'}<div className="muted small">{r.code}</div></td>
                    <td className="num">{r.order_number ? `#${r.order_number}` : '-'}<div className="muted small">{money(r.order_total, r.currency || cur)}</div></td>
                    <td className="wrap"><span className={`badge ${STATUS[r.status].badge}`}>{STATUS[r.status].label}</span>{r.reason && <div className="muted small">{r.reason}</div>}</td>
                    <td className={`wrap ${m.hideSm}`}>
                      {r.reward_code ? <><code>{r.reward_code}</code><div className="muted small">{r.reward_kind === 'credit' ? `${money(r.reward_value, cur)} store credit` : 'Coupon'}{r.reward_used ? ', used' : ''}</div></> : '-'}
                    </td>
                    <td className="row-actions">
                      {data.can_edit && r.status === 'pending' && r.order_status && ['paid', 'packed', 'shipped'].includes(r.order_status) && (
                        <button className="small" disabled={busy} onClick={() => act(() => rpc('marketing', 'referral_action', { p_id: r.id, p_action: 'issue' }), 'Reward given')}>Give reward</button>
                      )}
                      {data.can_edit && r.status === 'pending' && (
                        <button className="small ghost" disabled={busy} onClick={async () => { if ((await confirmDialog('Reject this referral? The customer gets no reward for it.'))) act(() => rpc('marketing', 'referral_action', { p_id: r.id, p_action: 'reject' }), 'Referral rejected'); }}>Reject</button>
                      )}
                      {data.can_edit && r.status === 'rewarded' && !r.reward_used && (
                        <button className="small ghost danger" disabled={busy} onClick={async () => { if ((await confirmDialog(`Take back ${r.reward_code}? It stops working and can’t be given again.`))) act(() => rpc('marketing', 'referral_action', { p_id: r.id, p_action: 'reverse' }), 'Reward taken back'); }}>Take back</button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
      <p className={m.hint}>Codes are checked at checkout: a customer can’t use their own code, it only works on a first order, and each friend can be referred once. Store credit is a gift card on the referrer’s customer record, charged to the expense account you choose.</p>

      {giving && <GiveCode customers={data.customers} onClose={() => setGiving(false)} onSaved={(code) => { setGiving(false); load(); copy(shareUrl(code), 'Share link'); }} />}
      {setup && <SetupForm data={data} onClose={() => setSetup(false)} onSaved={() => { setSetup(false); load(); }} />}
    </div>
  );
}

function GiveCode({ customers, onClose, onSaved }: { customers: Overview['customers']; onClose: () => void; onSaved: (code: string) => void }) {
  const [find, setFind] = useState('');
  const [pick, setPick] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const shown = customers.filter((c) => !find.trim() || `${c.name} ${c.email}`.toLowerCase().includes(find.trim().toLowerCase())).slice(0, 50);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setError('');
      try {
        const result: any = await rpc('marketing', 'referral_code_create', { p_customer: pick });
        toast.success(`Code ${result.code} made`);
        onSaved(result.code);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Give a customer a referral code" onClose={onClose}>
      <form onSubmit={submit}>
        {customers.length === 0 ? <p className="muted">Every customer with an email address already has a code. Add an email to a customer in Accounting to give them one.</p> : (
          <>
            <label>Find a customer<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Name or email" /></label>
            <label>Customer
              <select required value={pick} onChange={(e) => setPick(e.target.value)} size={Math.min(8, Math.max(3, shown.length))}>
                {shown.map((c) => <option key={c.id} value={c.id}>{c.name} ({c.email})</option>)}
              </select>
            </label>
            <p className="muted small">Only customers with an email address can have a code, so their own orders can be told apart.</p>
          </>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !pick} aria-busy={busy || undefined}>{busy ? 'Making…' : 'Make code'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function SetupForm({ data, onClose, onSaved }: { data: Overview; onClose: () => void; onSaved: () => void }) {
  const st = data.settings;
  const [f, setF] = useState({
    enabled: st.enabled, friend_kind: st.friend_kind, friend_value: String(st.friend_value), friend_min_subtotal: st.friend_min_subtotal ? String(st.friend_min_subtotal) : '',
    reward_kind: st.reward_kind, reward_coupon_kind: st.reward_coupon_kind, reward_value: String(st.reward_value),
    reward_account_id: st.reward_account_id || '', max_rewards_30d: String(st.max_rewards_30d), share_message: st.share_message || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof f, v: any) => setF({ ...f, [k]: v });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      setError('');
      try {
        await rpc('marketing', 'referral_save_settings', { p_data: f });
        toast.success(f.enabled ? 'Referral programme saved and on' : 'Referral programme saved', { detail: 'Every customer code now carries this offer' });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Referral programme" onClose={onClose}>
      <form onSubmit={submit}>
        <label className="check"><input type="checkbox" checked={f.enabled} onChange={(e) => set('enabled', e.target.checked)} /> Referral codes work at checkout</label>
        <fieldset>
          <legend>The friend gets</legend>
          <div className="form-grid">
            <label>Discount
              <select value={f.friend_kind} onChange={(e) => set('friend_kind', e.target.value)}>
                <option value="percent">Percent off</option>
                <option value="fixed">Amount off</option>
              </select>
            </label>
            <label>{f.friend_kind === 'percent' ? 'Percent' : `Amount (${data.currency})`}
              <input type="number" required min={0.01} max={f.friend_kind === 'percent' ? 100 : undefined} step="0.01" inputMode="decimal" value={f.friend_value} onChange={(e) => set('friend_value', e.target.value)} />
            </label>
            <label>Minimum order (optional)
              <input type="number" min={0} step="0.01" inputMode="decimal" value={f.friend_min_subtotal} onChange={(e) => set('friend_min_subtotal', e.target.value)} />
            </label>
          </div>
        </fieldset>
        <fieldset>
          <legend>The customer who referred them gets</legend>
          <div className="form-grid">
            <label>Reward
              <select value={f.reward_kind} onChange={(e) => set('reward_kind', e.target.value)}>
                <option value="coupon">A single-use coupon</option>
                <option value="credit">Store credit</option>
              </select>
            </label>
            {f.reward_kind === 'coupon' && (
              <label>Coupon gives
                <select value={f.reward_coupon_kind} onChange={(e) => set('reward_coupon_kind', e.target.value)}>
                  <option value="percent">Percent off</option>
                  <option value="fixed">Amount off</option>
                </select>
              </label>
            )}
            <label>{f.reward_kind === 'coupon' && f.reward_coupon_kind === 'percent' ? 'Percent' : `Amount (${data.currency})`}
              <input type="number" required min={0.01} step="0.01" inputMode="decimal" value={f.reward_value} onChange={(e) => set('reward_value', e.target.value)} />
            </label>
            {f.reward_kind === 'credit' && (
              <label style={{ gridColumn: '1 / -1' }}>Charge store credit to
                <select required value={f.reward_account_id} onChange={(e) => set('reward_account_id', e.target.value)}>
                  <option value="">Choose an expense account</option>
                  {data.accounts.map((a) => <option key={a.id} value={a.id}>{a.code ? `${a.code} ` : ''}{a.name}</option>)}
                </select>
              </label>
            )}
            <label>Most rewards per customer in 30 days
              <input type="number" required min={1} max={1000} value={f.max_rewards_30d} onChange={(e) => set('max_rewards_30d', e.target.value)} />
            </label>
          </div>
        </fieldset>
        <label>Share message (optional)
          <textarea rows={2} maxLength={500} value={f.share_message} placeholder="Here is money off your first order with my code." onChange={(e) => set('share_message', e.target.value)} />
        </label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save programme'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
