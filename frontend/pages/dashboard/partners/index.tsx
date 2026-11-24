import Link from 'next/link';
import { useEffect } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Attention, Badge, Failed, KIND_LABEL, Loading, PartnersPage, Stat, cash, useData } from '@/components/PartnersKit';
import { BarChart } from '@/components/ui/DataViz';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { count } from '@/lib/format';
import s from '@/styles/partners.module.css';

export default function PartnersOverview() {
  return <AppShell><OverviewApp /></AppShell>;
}

function OverviewApp() {
  const account = useAccount();
  const { data, error, load } = useData<any>('market', 'overview');

  // Commission follows invoices as they are paid, so bring it up to date first when we may
  useEffect(() => {
    if (!account?.canEdit) return;
    rpc('market', 'calculate_commissions').then((r: any) => { if (r?.added || r?.removed) load(); }).catch(() => undefined);
  }, [account?.canEdit, load]);

  const line = 'Revenue from partners, deals waiting for a decision, commission to pay, and your marketplace.';
  if (error) return <PartnersPage title="Partners" line={line}><Failed what="Partners" error={error} retry={load} /></PartnersPage>;
  if (!data) return <PartnersPage title="Partners" line={line}><Loading /></PartnersPage>;

  const cur = data.currency;
  const empty = !data.partners && !data.sellers && !data.recent.length;
  const attention = [
    ...(data.pending ? [{ key: 'pending', badge: 'To review', tone: 'pending', href: '/dashboard/partners/registrations', action: 'Review deals',
      text: <>{count(data.pending)} deal {data.pending === 1 ? 'registration is' : 'registrations are'} waiting for a decision{data.pending_conflicts ? `, ${count(data.pending_conflicts)} may clash with your own deals` : ''}.</> }] : []),
    ...(Number(data.commission_unstated) > 0 ? [{ key: 'unstated', badge: 'Commission', tone: 'due', href: '/dashboard/partners/commissions', action: 'Make statements',
      text: <>{cash(data.commission_unstated, cur)} of commission isn’t on a statement yet, so it can’t be paid.</> }] : []),
    ...(Number(data.sellers_onboarding) > 0 ? [{ key: 'onboarding', badge: 'Onboarding', tone: 'waiting', href: '/dashboard/partners/sellers', action: 'Finish onboarding',
      text: <>{count(data.sellers_onboarding)} {data.sellers_onboarding === 1 ? 'seller is' : 'sellers are'} still onboarding and can’t list products.</> }] : []),
    ...(Number(data.seller_balance) > 0 ? [{ key: 'balance', badge: 'Payouts', tone: 'due', href: '/dashboard/partners/orders', action: 'Run payouts',
      text: <>{cash(data.seller_balance, cur)} is owed to sellers and not paid out.</> }] : [])
  ];

  return (
    <PartnersPage title="Partners" line={line}
      actions={<Link href="/dashboard/partners/list?new=1" className="button primary"><Icon name="plus" size={16} /> Add partner</Link>}>
      {!empty && <Attention items={attention} clear="Nothing waiting: every deal is decided, commission is on statements and sellers are paid." />}
      <div className="stats">
        <Stat label="Partner revenue, 12 months" value={cash(data.partner_revenue, cur)}
          note={`${cash(data.partner_revenue_90, cur)} in the last 90 days`} href="/dashboard/partners/commissions" />
        <Stat label="Deals to review" value={count(data.pending)} tone={data.pending_conflicts ? 'bad' : data.pending ? 'warn' : undefined}
          note={data.pending_conflicts ? `${count(data.pending_conflicts)} may clash with a deal you have` : `${count(data.protected)} protected right now`}
          href="/dashboard/partners/registrations" />
        <Stat label="Commission due" value={cash(data.commission_due, cur)}
          note={data.commission_unstated > 0 ? `${cash(data.commission_unstated, cur)} not on a statement yet` : 'All on statements'} href="/dashboard/partners/commissions" />
        <Stat label="Marketplace sales, 30 days" value={cash(data.gmv_30, cur)}
          note={`${count(data.sellers)} active ${data.sellers === 1 ? 'seller' : 'sellers'}, ${cash(data.fees_30, cur)} in fees`} href="/dashboard/partners/orders" />
      </div>

      {empty ? (
        <div className="card">
          <EmptyState icon="crm" title="No partners yet" line="Add the resellers, referral partners and agencies who bring you customers. Each gets a link to register deals and see their commission."
            action={{ label: 'Add partner', href: '/dashboard/partners/list?new=1' }} secondary={{ label: 'Browse apps', href: '/dashboard/partners/apps' }} />
        </div>
      ) : (
        <div className={s.grid2}>
          <div className="card">
            <div className={s.cardHead}><h2>Latest deal registrations</h2><Link href="/dashboard/partners/registrations">See all</Link></div>
            {data.recent.length === 0 ? <EmptyState compact icon="deal" title="No registrations yet" line="Partners register deals from their portal link, or you can add one for them." /> : (
              <div className={s.rows}>
                {data.recent.map((r: any) => (
                  <div key={r.id} className={s.row}>
                    <div className={s.rowMain}>
                      <strong>{r.company_name}</strong>
                      <span className={s.sub}>{r.partner} · {formatDate(r.created_at)}{r.value ? ` · ${cash(r.value, cur)}` : ''}</span>
                    </div>
                    <Badge status={r.status} />
                  </div>
                ))}
              </div>
            )}
          </div>
          <div className="card">
            <div className={s.cardHead}><h2>Top partners, 12 months</h2><Link href="/dashboard/partners/list">All partners</Link></div>
            {data.top_partners.length === 0 ? <EmptyState compact icon="money" title="No partner revenue yet" line="Revenue shows here once invoices on approved partner deals are paid." /> : (
              <>
              <BarChart label="Revenue by partner, 12 months" fmt={(n) => cash(n, cur)}
                rows={data.top_partners.slice(0, 8).map((p: any) => ({ key: p.id, label: p.name, value: Number(p.revenue) || 0 }))}
                summary={<>Top partner: <b>{data.top_partners[0].name}</b>, {cash(data.top_partners[0].revenue, cur)}</>} />
              <div className={s.rows}>
                {data.top_partners.map((p: any) => (
                  <div key={p.id} className={s.row}>
                    <div className={s.rowMain}><strong>{p.name}</strong><span className={s.sub}>{KIND_LABEL[p.kind]}</span></div>
                    <div style={{ textAlign: 'right' }}>
                      <div className={s.num}>{cash(p.revenue, cur)}</div>
                      <div className={`${s.sub} ${s.num}`}>{cash(p.commission, cur)} commission</div>
                    </div>
                  </div>
                ))}
              </div>
              </>
            )}
          </div>
          <div className="card">
            <div className={s.cardHead}><h2>Marketplace</h2><Link href="/dashboard/partners/sellers">Sellers</Link></div>
            <div className={s.rows}>
              <div className={s.row}><span>Active sellers</span><strong className={s.num}>{count(data.sellers)}</strong></div>
              <div className={s.row}><span>Still onboarding</span><strong className={s.num}>{count(data.sellers_onboarding)}</strong></div>
              <div className={s.row}><span>Sales to date</span><strong className={s.num}>{cash(data.gmv, cur)}</strong></div>
              <div className={s.row}><span>Owed to sellers, not paid out</span><strong className={s.num}>{cash(data.seller_balance, cur)}</strong></div>
            </div>
          </div>
          <div className="card">
            <div className={s.cardHead}><h2>Apps</h2><Link href="/dashboard/partners/apps">Browse apps</Link></div>
            <p className="muted" style={{ marginTop: 0 }}>{count(data.apps_on)} switched on, out of {count(data.apps_available)} ready to use.</p>
            <div className={s.callout}>
              <Icon name="info" size={16} />
              <span>Taking card payments for marketplace orders and paying sellers automatically needs <strong>Stripe Connect</strong>, which isn’t connected. Orders, fees, balances and payouts are tracked here, and payouts become bills you pay as usual.</span>
            </div>
          </div>
        </div>
      )}
    </PartnersPage>
  );
}
