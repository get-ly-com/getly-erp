import Link from 'next/link';
import { useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Failed, Loading, PartnersPage, useData } from '@/components/PartnersKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { OfferForm, SHARE_STATUS, ShareBadge, timeLeft } from '@/components/PartnerLeadShare';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';

export default function PartnerLeads() {
  return <AppShell><PartnerLeadsApp /></AppShell>;
}

type Tab = 'live' | 'closed' | 'all';

function PartnerLeadsApp() {
  const account = useAccount();
  const { data, error, load } = useData<any>('market', 'lead_shares');
  const [tab, setTab] = useState<Tab>('live');
  const [offering, setOffering] = useState<any | null | undefined>(undefined);
  const [open, setOpen] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const shares: any[] = data?.shares || [];
  const live = (x: any) => x.status === 'offered' || x.status === 'accepted';
  const rows = useMemo(() => shares.filter((x) => tab === 'all' || (tab === 'live' ? live(x) : !live(x))), [shares, tab]);
  const counts = { live: shares.filter(live).length, closed: shares.filter((x) => !live(x)).length, all: shares.length };
  const partners: any[] = data?.partners || [];
  const leads: any[] = data?.leads || [];

  const withdraw = (share: any) => run(async () => {
    try {
      await rpc('market', 'withdraw_lead_offer', { p_share: share.id });
      toast.success('Lead taken back', { detail: `${share.partner} won't see ${share.lead_name} any more` });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const line = 'Hand leads you can’t get to over to a partner. They accept or decline from their portal, and their updates come back here and on the lead.';
  const add = account?.canEdit && partners.length > 0 && leads.length > 0
    ? <button className="primary" onClick={() => setOffering(null)}><Icon name="plus" size={16} /> Share a lead</button> : undefined;
  if (error) return <PartnersPage title="Share leads" line={line}><Failed what="Shared leads" error={error} retry={load} /></PartnersPage>;
  if (!data) return <PartnersPage title="Share leads" line={line}><Loading stats={0} columns={5} /></PartnersPage>;

  return (
    <PartnersPage title="Share leads" line={line} actions={add}>
      <div className="stats">
        <div className="card"><span className="muted">Waiting for an answer</span><strong>{shares.filter((x) => x.status === 'offered').length}</strong></div>
        <div className="card"><span className="muted">Partners working</span><strong>{shares.filter((x) => x.status === 'accepted').length}</strong></div>
        <div className="card"><span className="muted">Won by partners</span><strong>{shares.filter((x) => x.status === 'won').length}</strong></div>
      </div>

      <p className="sr-only" role="status" aria-live="polite">{rows.length} {rows.length === 1 ? 'lead' : 'leads'} shown</p>
      <div className="tabs" role="tablist">
        {(['live', 'closed', 'all'] as Tab[]).map((t) => (
          <button key={t} role="tab" aria-selected={tab === t} className={tab === t ? 'active' : ''} onClick={() => setTab(t)}>
            {t === 'live' ? 'With partners' : t === 'closed' ? 'Closed' : 'All'} <span className="count-pill">{counts[t]}</span>
          </button>
        ))}
      </div>

      {rows.length === 0 ? (
        <div className="card">
          {partners.length === 0
            ? <EmptyState icon="crm" title="No active partners yet" line="Add a partner and give them a portal link, then you can share leads with them." action={{ label: 'Add a partner', href: '/saas/partners/list' }} />
            : <EmptyState icon="deal" title={tab === 'live' ? 'No leads with partners right now' : 'Nothing here yet'}
                line={leads.length ? 'Pick an open lead and offer it to a partner. They get a set time to answer.' : 'You have no open leads to share.'} />}
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Lead</th><th>Partner</th><th>Offered</th><th>Status</th><th>Latest from partner</th><th /></tr></thead>
            <tbody>
              {rows.map((x) => {
                const fromPartner = (x.updates || []).filter((u: any) => u.by_partner);
                const latest = fromPartner[0];
                return (
                  <tr key={x.id}>
                    <td className="wrap"><Link href={`/saas/crm/lead/${x.lead_id}`}><strong>{x.lead_name}</strong></Link><div className={s.sub}>{x.company_name || x.email || ''}</div></td>
                    <td>{x.partner}</td>
                    <td>{formatDate(x.offered_at)}{x.offered_by_name && <div className={s.sub}>by {x.offered_by_name}</div>}</td>
                    <td>
                      <ShareBadge status={x.status} />
                      {x.status === 'offered' && <div className={s.sub}>{timeLeft(x.respond_by)}</div>}
                      {x.status === 'declined' && x.decline_reason && <div className={s.sub}>{x.decline_reason}</div>}
                    </td>
                    <td className="wrap">
                      {latest ? <><span>{latest.body || SHARE_STATUS[latest.status]?.[1]}</span><div className={s.sub}>{formatDate(latest.created_at)}</div></> : <span className="muted">Nothing yet</span>}
                      {(x.updates || []).length > 1 && (
                        <div><button className="ghost small" onClick={() => setOpen(open === x.id ? null : x.id)}>{open === x.id ? 'Hide history' : 'Show history'}</button></div>
                      )}
                      {open === x.id && (
                        <ul className={s.sub} style={{ margin: '6px 0 0', paddingLeft: 18 }}>
                          {x.updates.map((u: any, i: number) => (
                            <li key={i}>{formatDate(u.created_at)}: {u.by_partner ? `${x.partner}: ` : ''}{u.body || SHARE_STATUS[u.status || '']?.[1] || ''}</li>
                          ))}
                        </ul>
                      )}
                    </td>
                    <td>
                      {account?.canEdit && live(x) && (
                        <div className="row-actions"><button disabled={busy} onClick={() => withdraw(x)}>Take back</button></div>
                      )}
                      {account?.canEdit && !live(x) && x.lead_status !== 'converted' && x.lead_status !== 'disqualified' && (
                        <div className="row-actions"><button onClick={() => setOffering({ id: x.lead_id, name: x.lead_name })}>Offer again</button></div>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {offering !== undefined && (
        <OfferForm lead={offering} leads={leads} partners={partners} onClose={() => setOffering(undefined)} onSaved={async () => { setTab('live'); await load(); }} />
      )}
    </PartnersPage>
  );
}
