// Customer 360 (migration 1635): what every module holds about one CRM company, read-only. Rules only, no AI.
// Each section comes back only when the viewer may see that module; money only for roles that can see Accounting.
// Hides itself if the function is missing or refuses, so the page is unchanged until the migration is applied.
import Link from 'next/link';
import { ReactNode, useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import styles from '@/styles/crm.module.css';

type Item = Record<string, any>;

const GRID = { display: 'grid', gap: 'var(--s-3, 12px)', gridTemplateColumns: 'repeat(auto-fit, minmax(260px, 1fr))' } as const;
const BOX = { border: '1px solid var(--border)', borderRadius: 'var(--r-md, 8px)', padding: 12, minWidth: 0 } as const;
const LIST = { listStyle: 'none', margin: '8px 0 0', padding: 0, display: 'grid', gap: 6 } as const;
const ROW = { display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'baseline', minWidth: 0 } as const;
const CLIP = { overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap', minWidth: 0 } as const;

const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
const cash = (value: any, currency?: string) => (currency ? money(value, currency) : money(value));
const viaEmail = (item: Item) => (item.via === 'email' ? <span className="muted small" title="Matched by email address, not a direct link"> · by email</span> : null);

function Section({ title, line, children }: { title: string; line: ReactNode; children?: ReactNode }) {
  return (
    <section style={BOX} aria-label={title}>
      <h3 style={{ margin: 0, fontSize: 'var(--text-sm)' }}>{title}</h3>
      <p className="muted small" style={{ margin: '2px 0 0' }}>{line}</p>
      {children}
    </section>
  );
}

function Rows({ items, render }: { items?: Item[]; render: (item: Item) => ReactNode }) {
  if (!items || items.length === 0) return null;
  return <ul style={LIST}>{items.map((item, i) => <li key={item.id || i} style={ROW}>{render(item)}</li>)}</ul>;
}

export default function Customer360({ companyId }: { companyId: string }) {
  const [data, setData] = useState<any>(null);

  useEffect(() => {
    let live = true;
    setData(null);
    rpc('crm', 'customer_360', { p_company: companyId }).then((res) => { if (live) setData(res); }).catch(() => { if (live) setData(null); });
    return () => { live = false; };
  }, [companyId]);

  if (!data || !data.company) return null;
  const { money: m, deals, quotes, shop, subscriptions: subs, field, projects, support, contracts, timeline, linked } = data;

  return (
    <div className="card">
      <div className={styles.cardHead}>
        <div>
          <h2>Customer 360</h2>
          <p className="muted">Everything other modules hold about this company, in one place. Read only.</p>
        </div>
      </div>
      {linked && linked.customers === 0 && (
        <p className="muted small" style={{ marginTop: 0 }}>
          This company is not linked to an Accounting customer, and none of its people are. Invoices, subscriptions, shop orders,
          field work and contracts only show here once a customer is linked.
        </p>
      )}

      <div style={GRID}>
        {m && (
          <Section title="Money" line={linked?.customers ? `Invoiced ${money(m.invoiced)} · paid ${money(m.paid)}` : 'No linked customer'}>
            <ul style={LIST}>
              <li style={ROW}><span>Still owed</span><strong className="num">{money(m.owed)}</strong></li>
              <li style={ROW}>
                <span>Overdue{m.overdue_count ? ` (${m.overdue_count})` : ''}</span>
                <strong className="num" style={Number(m.overdue) > 0 ? { color: 'var(--danger)' } : undefined}>{money(m.overdue)}</strong>
              </li>
              {m.oldest_overdue_days != null && <li style={ROW}><span>Oldest overdue</span><span className="num">{plural(m.oldest_overdue_days, 'day')}</span></li>}
              <li style={ROW}>
                <span>Average days to pay</span>
                <span className="num">{m.avg_days_to_pay == null ? '—' : `${m.avg_days_to_pay} (${plural(m.paid_count, 'invoice')})`}</span>
              </li>
              <li style={ROW}>
                <span>Credit limit</span>
                <span className="num">{m.credit_limit == null ? 'None set' : money(m.credit_limit)}</span>
              </li>
            </ul>
            {m.credit_limit != null && Number(m.owed) > Number(m.credit_limit) && (
              <p className="small" style={{ margin: '6px 0 0', color: 'var(--danger)' }}>Owed is over the credit limit.</p>
            )}
            <Rows items={m.open} render={(inv) => (
              <>
                <Link href={`/dashboard/accounting/invoice/${inv.id}`} style={CLIP}>{inv.number}</Link>
                <span className="small">
                  {inv.overdue && <span className="badge overdue">overdue</span>} <span className="num">{cash(inv.balance, inv.currency)}</span>
                </span>
              </>
            )} />
          </Section>
        )}

        {deals && quotes && (
          <Section title="Deals and quotes" line={`${plural(deals.count, 'open deal')} (${money(deals.value)}) · ${plural(quotes.count, 'open quote')} (${money(quotes.value)})`}>
            <Rows items={deals.items} render={(d) => (
              <>
                <Link href={`/dashboard/crm/deal/${d.id}`} style={CLIP}>{d.title}</Link>
                <span className="small">{d.late && <span className="badge overdue">late</span>} {d.stage} · <span className="num">{money(d.value)}</span></span>
              </>
            )} />
            <Rows items={quotes.items} render={(q) => (
              <>
                <Link href={`/dashboard/crm/quote/${q.id}`} style={CLIP}>Quote {q.number}</Link>
                <span className="small">
                  <span className={`badge ${q.expired ? 'overdue' : q.status}`}>{q.expired ? 'expired' : q.status}</span> <span className="num">{money(q.total)}</span>
                </span>
              </>
            )} />
          </Section>
        )}

        {shop && (
          <Section title="Shop orders" line={shop.count ? `${plural(shop.count, 'order')} · spent ${money(shop.spent)} · last ${formatDate(shop.last_order)}` : 'No orders'}>
            <Rows items={shop.items} render={(o) => (
              <>
                <span style={CLIP}><Link href={`/dashboard/shop/orders?id=${o.id}`}>Order #{o.number}</Link>{viaEmail(o)}</span>
                <span className="small"><span className={`badge ${o.status}`}>{o.status}</span> <span className="num">{cash(o.total, o.currency)}</span></span>
              </>
            )} />
          </Section>
        )}

        {subs && (
          <Section title="Subscriptions" line={subs.count ? `${subs.live} live of ${subs.count} · ${money(subs.mrr)} a month` : 'No subscriptions'}>
            <Rows items={subs.items} render={(s) => (
              <>
                <Link href={`/dashboard/subscriptions/${s.id}`} style={CLIP}>Subscription #{s.number}</Link>
                <span className="small">
                  <span className={`badge ${s.status === 'past_due' ? 'overdue' : s.status}`}>{s.status.replace('_', ' ')}</span>{' '}
                  <span className="num">{cash(s.mrr, s.currency)}</span>/mo
                </span>
              </>
            )} />
          </Section>
        )}

        {field && (
          <Section title="Field service" line={`${plural(field.open_jobs, 'open job')} · ${field.completed_jobs} done${field.avg_rating != null ? ` · rated ${field.avg_rating}/5` : ''}`}>
            <Rows items={field.jobs} render={(j) => (
              <>
                <Link href={`/dashboard/field/jobs/${j.id}`} style={CLIP}>#{j.number} {j.title}</Link>
                <span className="small"><span className={`badge ${j.status}`}>{j.status.replace('_', ' ')}</span></span>
              </>
            )} />
            <Rows items={field.agreements} render={(a) => (
              <>
                <Link href="/dashboard/field/agreements" style={CLIP}>Agreement #{a.number} {a.title}</Link>
                <span className="small muted">{a.status === 'active' && a.next_visit ? `next ${formatDate(a.next_visit)}` : a.status}</span>
              </>
            )} />
          </Section>
        )}

        {projects && (
          <Section title="Projects" line={projects.count ? `${projects.open} open of ${projects.count}` : 'No projects'}>
            <Rows items={projects.items} render={(p) => (
              <>
                <Link href={`/dashboard/projects/${p.id}`} style={CLIP}>{p.number ? `${p.number} ` : ''}{p.name}</Link>
                <span className="small"><span className={`badge ${p.status}`}>{p.status.replace('_', ' ')}</span></span>
              </>
            )} />
          </Section>
        )}

        {support && (
          <Section title="Support" line={`${plural(support.open_tickets, 'open ticket')} · ${plural(support.open_chats, 'open chat')}${support.last_contact ? ` · last contact ${formatDate(support.last_contact)}` : ''}${support.avg_rating != null ? ` · rated ${support.avg_rating}/5 (${support.ratings})` : ''}`}>
            {support.tickets_total === 0 && support.chats_total === 0 && <p className="muted small" style={{ margin: '6px 0 0' }}>No tickets or chats from these people.</p>}
            <Rows items={support.tickets} render={(t) => (
              <>
                <span style={CLIP}><Link href={`/dashboard/chat/tickets?t=${t.id}`}>#{t.number} {t.subject}</Link>{viaEmail(t)}</span>
                <span className="small"><span className={`badge ${t.status}`}>{t.status.replace('_', ' ')}</span></span>
              </>
            )} />
            <Rows items={support.chats} render={(c) => (
              <>
                <span style={CLIP}><Link href={`/dashboard/chat?c=${c.id}`}>{c.last_message || 'Chat'}</Link>{viaEmail(c)}</span>
                <span className="small"><span className={`badge ${c.status}`}>{c.status}</span></span>
              </>
            )} />
          </Section>
        )}

        {contracts && (
          <Section title="Contracts" line={contracts.count ? `${contracts.current} current of ${contracts.count}${contracts.next_end ? ` · next end ${formatDate(contracts.next_end)}` : ''}` : 'No contracts'}>
            <Rows items={contracts.items} render={(k) => (
              <>
                <Link href={`/dashboard/revenue/contracts/${k.id}`} style={CLIP}>#{k.number} {k.title}</Link>
                <span className="small muted">
                  {k.end_date ? `${k.auto_renew ? 'renews' : 'ends'} ${formatDate(k.end_date)}` : k.status.replace(/_/g, ' ')}
                  {k.notice_by && k.status === 'active' ? ` · notice by ${formatDate(k.notice_by)}` : ''}
                </span>
              </>
            )} />
          </Section>
        )}
      </div>

      {Array.isArray(timeline) && timeline.length > 0 && (
        <>
          <h3 style={{ margin: '16px 0 0', fontSize: 'var(--text-sm)' }}>Latest activity</h3>
          <ul style={LIST}>
            {timeline.map((e: Item, i: number) => (
              <li key={`${e.href}-${e.at}-${i}`} style={ROW}>
                <Link href={e.href} style={CLIP}>{e.title}</Link>
                <span className="small muted" style={{ whiteSpace: 'nowrap' }}>{e.module} · {formatDate(e.at)}</span>
              </li>
            ))}
          </ul>
        </>
      )}
    </div>
  );
}
