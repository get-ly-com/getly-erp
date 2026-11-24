import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Shop customers: shoppers from the shop's own orders (online and in store) in rules-based groups, from
// commerce.customer_segments. Each group has a table with CSV export, an email list that respects marketing
// consent, and a one-step win-back code made through commerce.save_discount_code.
export default function ShopCustomers() {
  return <AppShell><CustomersApp /></AppShell>;
}

type Shopper = {
  key: string; name: string; email: string | null; phone: string | null; orders: number; online_orders: number; store_orders: number;
  spend: number; spend_12m: number; avg_order: number; first_order: string; last_order: string; days_since: number; gap_days: number | null;
  consent: 'subscribed' | 'unsubscribed' | 'bounced' | null;
};
type Segment = {
  key: string; label: string; rule: string; action: string; count: number; spend: number; orders: number; avg_order: number;
  last_order: string | null; with_email: number; truncated: boolean; list: Shopper[];
};
type Data = {
  currency: string | null; shoppers: number; repeat_shoppers: number; cap: number;
  consent: { tracked: boolean; subscribed: number; blocked: number; unknown: number };
  segments: Segment[];
};

const PAGE = 100;
const day = (iso?: string | null) => (iso ? new Date(iso).toLocaleDateString() : '—');
const ago = (days: number) => (days < 1 ? 'today' : days < 2 ? 'yesterday' : `${Math.round(days)} days ago`);
const CONSENT: Record<string, [string, string]> = {
  subscribed: ['paid', 'Agreed'], unsubscribed: ['void', 'Unsubscribed'], bounced: ['void', 'Bounced']
};
const winbackCode = () => {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  const bytes = new Uint8Array(4);
  if (typeof crypto !== 'undefined' && crypto.getRandomValues) crypto.getRandomValues(bytes);
  else bytes.forEach((_, i) => { bytes[i] = Math.floor(Math.random() * 256); });
  return `WINBACK-${Array.from(bytes, (b) => chars[b % chars.length]).join('')}`;
};
const fileDate = () => new Date().toISOString().slice(0, 10);

function CustomersApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [pick, setPick] = useState('at_risk');
  const [find, setFind] = useState('');
  const [shown, setShown] = useState(PAGE);
  const [includeUnknown, setIncludeUnknown] = useState(false);
  const [winback, setWinback] = useState<Segment | null>(null);

  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'customer_segments')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { setShown(PAGE); setFind(''); }, [pick]);

  const currency = data?.currency || undefined;
  const segment = data?.segments?.find((g) => g.key === pick) || data?.segments?.[0];
  const rows = useMemo(() => {
    const q = find.trim().toLowerCase();
    const list = segment?.list || [];
    return q ? list.filter((r) => [r.name, r.email, r.phone].some((v) => (v || '').toLowerCase().includes(q))) : list;
  }, [segment, find]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Customers</h1>
        <p className="muted">Your shoppers in groups, from your own orders online and in store. Win repeat sales from people who already know you, before paying for ads.</p>
      </div>
      <Link href="/dashboard/shop/discounts" className="button">Discount codes</Link>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Customers didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<div className="card"><SkeletonTable rows={6} columns={5} /></div></div>;
  if (!data.shoppers) {
    return (
      <div className="stack">
        <ShopNav />{head}
        <div className="card">
          <EmptyState icon="crm" title="No shoppers to group yet"
            line="Shoppers show here once orders have a name with an email, a phone number or a customer record. Walk-in sales without any of these are left out." />
        </div>
      </div>
    );
  }

  const consent = data.consent;
  const emailable = (r: Shopper) => !!r.email && r.consent !== 'unsubscribed' && r.consent !== 'bounced'
    && (!consent.tracked || r.consent === 'subscribed' || includeUnknown);
  const emailCount = segment ? segment.list.filter(emailable).length : 0;
  const repeatShare = data.shoppers ? Math.round((data.repeat_shoppers / data.shoppers) * 100) : 0;

  const exportTable = () => {
    if (!segment) return;
    downloadCsv(`customers-${segment.key}-${fileDate()}.csv`, [
      ['Name', 'Email', 'Phone', 'Orders', 'Online orders', 'In-store orders', 'Spend', 'Spend last 12 months', 'Average order', 'First order', 'Last order', 'Days since last order', 'Usual gap in days', 'Marketing consent'],
      ...segment.list.map((r) => [r.name, r.email, r.phone, r.orders, r.online_orders, r.store_orders, r.spend, r.spend_12m, r.avg_order,
        r.first_order?.slice(0, 10), r.last_order?.slice(0, 10), r.days_since, r.gap_days, r.consent ? CONSENT[r.consent]?.[1] : 'No record'])
    ]);
  };
  const exportEmails = () => {
    if (!segment) return;
    const list = segment.list.filter(emailable);
    if (!list.length) { toast.error('No one to email in this group', { detail: consent.tracked ? 'No one here has agreed to marketing emails' : 'No one here has an email address' }); return; }
    downloadCsv(`email-list-${segment.key}-${fileDate()}.csv`, [
      ['Email', 'Name', 'First name', 'Segment', 'Orders', 'Spend', 'Last order'],
      ...list.map((r) => [r.email, r.name, (r.name || '').split(/\s+/)[0], segment.label, r.orders, r.spend, r.last_order?.slice(0, 10)])
    ]);
    toast.success('Email list downloaded', { detail: `${list.length} ${list.length === 1 ? 'shopper' : 'shoppers'}` });
  };

  return (
    <div className="stack">
      <ShopNav />
      {head}

      <div className="stats">
        <Stat label="Shoppers" value={data.shoppers.toLocaleString()} note="People with 1 or more orders" />
        <Stat label="Came back" value={`${repeatShare}%`} note={`${data.repeat_shoppers.toLocaleString()} ordered twice or more`} tone={repeatShare >= 30 ? 'good' : repeatShare >= 15 ? undefined : 'warn'} />
        <Stat label="Agreed to emails" value={consent.tracked ? consent.subscribed.toLocaleString() : 'Not recorded'}
          note={consent.tracked ? `${consent.blocked} unsubscribed or bounced` : 'Your shop has no consent records yet'} />
      </div>

      <section className="card" aria-labelledby="cu-groups">
        <h2 id="cu-groups" className={s.title}>Groups <span className="muted small">VIP shoppers are also in their other group</span></h2>
        <div className={s.tiles} role="group" aria-label="Customer groups">
          {data.segments.map((g) => {
            const on = g.key === segment?.key;
            return (
              <button key={g.key} type="button" className={s.tile} aria-pressed={on} onClick={() => setPick(g.key)}
                style={on ? { borderColor: 'var(--accent)', boxShadow: '0 0 0 1px var(--accent) inset' } : undefined}>
                <strong>{g.label}</strong>
                <span className="price">{g.count.toLocaleString()} {g.count === 1 ? 'shopper' : 'shoppers'}</span>
                <small>{amount(g.spend, currency)} spent</small>
                <small>{g.count ? `${amount(g.avg_order, currency)} average order` : 'No one yet'}</small>
                <small>{g.last_order ? `Last order ${day(g.last_order)}` : ' '}</small>
              </button>
            );
          })}
        </div>
      </section>

      {segment && (
        <section className="card" aria-labelledby="cu-list">
          <h2 id="cu-list" className={s.title}>
            {segment.label}
            <span className="muted small">{segment.rule}</span>
          </h2>
          <p className="small" style={{ margin: '0 0 var(--s-3)' }}><strong>What to do:</strong> {segment.action}.</p>

          {consent.tracked ? (
            <p className="notice">
              The email list has only shoppers who agreed to marketing emails ({emailCount} in this group). Unsubscribed and bounced addresses are always left out.{' '}
              <label style={{ display: 'inline-flex', gap: 6, alignItems: 'center' }}>
                <input type="checkbox" checked={includeUnknown} onChange={(e) => setIncludeUnknown(e.target.checked)} />
                Also add shoppers with no consent record
              </label>
              {includeUnknown && <> Only do this for shoppers who agreed at checkout or in store.</>}
            </p>
          ) : (
            <p className="notice">Your shop doesn’t record marketing consent yet. Only email shoppers who agreed to hear from you, and remove anyone who asks you to stop. <Link href="/dashboard/marketing">Marketing</Link> keeps consent and unsubscribes for you.</p>
          )}

          <div className={s.filterBar}>
            <input type="search" value={find} onChange={(e) => { setFind(e.target.value); setShown(PAGE); }} placeholder="Find a shopper" aria-label="Find a shopper" />
            {canEdit && segment.count > 0 && <button className="primary" onClick={() => setWinback(segment)}>Make a win-back code</button>}
            <button onClick={exportEmails} disabled={!segment.count}>Email list</button>
            <button onClick={exportTable} disabled={!segment.count}>Download CSV</button>
          </div>
          {segment.truncated && <p className="muted small">This group has {segment.count.toLocaleString()} shoppers. The list and downloads show the {data.cap.toLocaleString()} who spent the most.</p>}

          {segment.count === 0 ? (
            <EmptyState compact icon="crm" title={`No ${segment.label.toLowerCase()} shoppers right now`} line={`Who is in this group: ${segment.rule.charAt(0).toLowerCase()}${segment.rule.slice(1)}.`} />
          ) : rows.length === 0 ? (
            <EmptyState compact icon="search" title="No shoppers match" action={{ label: 'Clear search', onClick: () => setFind('') }} />
          ) : (
            <>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Name</th><th>Email</th><th className="num">Orders</th><th className="num">Spend</th><th>Last order</th><th className={s.hidePhone}>Emails</th></tr></thead>
                  <tbody>
                    {rows.slice(0, shown).map((r) => (
                      <tr key={r.key}>
                        <td className="wrap">{r.name}{r.phone && !r.email && <div className="muted small">{r.phone}</div>}</td>
                        <td className="wrap">{r.email || <span className="muted">—</span>}</td>
                        <td className="num">{r.orders}<div className="muted small">{r.store_orders ? `${r.store_orders} in store` : 'online'}</div></td>
                        <td className="num">{amount(r.spend, currency)}<div className="muted small">{amount(r.avg_order, currency)} avg</div></td>
                        <td>{day(r.last_order)}<div className="muted small">{ago(r.days_since)}{r.gap_days ? `, usually every ${r.gap_days} days` : ''}</div></td>
                        <td className={s.hidePhone}>{r.consent
                          ? <span className={`badge ${CONSENT[r.consent]?.[0] || ''}`}>{CONSENT[r.consent]?.[1] || r.consent}</span>
                          : <span className="muted small">{r.email ? 'No record' : '—'}</span>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              {rows.length > shown && (
                <p style={{ margin: 'var(--s-3) 0 0' }}>
                  <button onClick={() => setShown((n) => n + PAGE)}>Show more</button>{' '}
                  <span className="muted small">Showing {shown} of {rows.length.toLocaleString()}</span>
                </p>
              )}
            </>
          )}
        </section>
      )}

      {winback && <WinbackDrawer segment={winback} currency={currency} onClose={() => setWinback(null)} />}
    </div>
  );
}

function WinbackDrawer({ segment, currency, onClose }: { segment: Segment; currency?: string; onClose: () => void }) {
  const { busy, run } = useSubmit();
  const [code, setCode] = useState(winbackCode);
  const [percent, setPercent] = useState('10');
  const [days, setDays] = useState('30');
  const [made, setMade] = useState('');
  const [error, setError] = useState('');
  const pct = Number(percent);
  const d = Number(days);
  const ends = new Date(Date.now() + (Number.isFinite(d) ? d : 30) * 86400000);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    if (!(pct >= 1 && pct <= 100)) { setError('Enter a percent from 1 to 100'); return; }
    if (!(d >= 1 && d <= 365)) { setError('Enter 1 to 365 days'); return; }
    return run(async () => {
      try {
        await rpc('commerce', 'save_discount_code', {
          p_id: null,
          p_data: {
            code, kind: 'percent', value: pct, min_subtotal: null, starts_at: null, ends_at: ends.toISOString(),
            usage_limit: null, per_customer_limit: 1, applies_to: 'all', item_ids: [],
            note: `Win-back for ${segment.label} shoppers (${segment.count})`
          }
        });
        setMade(code.toUpperCase());
        toast.success('Win-back code made', { detail: code.toUpperCase() });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const copy = async () => {
    try { await navigator.clipboard.writeText(made); toast.success('Code copied'); } catch { toast.error('Copy didn’t work. Select the code and copy it.'); }
  };

  return (
    <Drawer open onClose={onClose} title="Make a win-back code" subtitle={`For ${segment.label} (${segment.count.toLocaleString()} ${segment.count === 1 ? 'shopper' : 'shoppers'})`}
      footer={made
        ? <div style={{ display: 'flex', gap: 8 }}><button className="primary" onClick={copy}>Copy code</button><button type="button" onClick={onClose}>Done</button></div>
        : <div style={{ display: 'flex', gap: 8 }}><button className="primary" form="wb-form" disabled={busy}>{busy ? 'Making…' : 'Make code'}</button><button type="button" onClick={onClose}>Cancel</button></div>}>
      {made ? (
        <div className="stack">
          <p>Your code is ready. Put it in your email to this group.</p>
          <p style={{ fontFamily: 'var(--font-mono)', fontSize: 24, fontWeight: 650, letterSpacing: '0.06em', margin: 0, userSelect: 'all' }}>{made}</p>
          <p className="muted small">{pct}% off the whole order, once per shopper, until {ends.toLocaleDateString()}. You can change or turn it off under <Link href="/dashboard/shop/discounts">Discount codes</Link>.</p>
          <p className="muted small">Next: download the email list for this group and send the code from your email tool. Only email shoppers who agreed to marketing.</p>
        </div>
      ) : (
        <form id="wb-form" className="stack" onSubmit={submit}>
          {error && <p className="notice" role="alert">{error}</p>}
          <label>Code
            <div className={s.codeRow}>
              <input required maxLength={32} pattern="[A-Za-z0-9][A-Za-z0-9_\-]{1,31}" value={code} onChange={(e) => setCode(e.target.value.toUpperCase())} />
              <button type="button" className="always" onClick={() => setCode(winbackCode())}>New code</button>
            </div>
          </label>
          <label>Percent off
            <input type="number" min={1} max={100} step={1} required value={percent} onChange={(e) => setPercent(e.target.value)} />
          </label>
          <label>Works for (days)
            <input type="number" min={1} max={365} step={1} required value={days} onChange={(e) => setDays(e.target.value)} />
          </label>
          <ul className="small muted" style={{ margin: 0, paddingLeft: 18 }}>
            <li>{Number.isFinite(pct) && pct > 0 ? `${pct}% off` : 'Percent off'} the whole order{currency ? ` (${currency})` : ''}</li>
            <li>Once per shopper</li>
            <li>Ends {ends.toLocaleDateString()}</li>
          </ul>
          {pct > 30 && <p className="notice">Over 30% off. A smaller offer often brings shoppers back just as well.</p>}
        </form>
      )}
    </Drawer>
  );
}
