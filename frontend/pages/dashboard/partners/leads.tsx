import Link from 'next/link';
import { useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { Attention, Failed, FilterBar, Loading, PartnersPage, Stat, matches, useData, useQueryFilter } from '@/components/PartnersKit';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { OfferForm, SHARE_STATUS, ShareBadge, timeLeft } from '@/components/PartnerLeadShare';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function PartnerLeads() {
  return <AppShell><PartnerLeadsApp /></AppShell>;
}

type Tab = 'live' | 'closed' | 'all';

function PartnerLeadsApp() {
  const account = useAccount();
  const { data, error, load } = useData<any>('market', 'lead_shares');
  const [tab, setTab] = useQueryFilter<Tab>('show', ['live', 'closed', 'all'], 'live');
  const [search, setSearch] = useState('');
  const [offering, setOffering] = useState<any | null | undefined>(undefined);
  const [open, setOpen] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const shares: any[] = data?.shares || [];
  const live = (x: any) => x.status === 'offered' || x.status === 'accepted';
  const rows = useMemo(() => shares.filter((x) => (tab === 'all' || (tab === 'live' ? live(x) : !live(x))) && matches(search, x.lead_name, x.company_name, x.email, x.partner)), [shares, tab, search]);
  // Offers that run out within a day, and partners who said no: both need someone to act
  const expiring = shares.filter((x) => x.status === 'offered' && x.respond_by && new Date(x.respond_by).getTime() - Date.now() < 86400000);
  const declined = shares.filter((x) => x.status === 'declined' && x.lead_status !== 'converted' && x.lead_status !== 'disqualified');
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
      {shares.length > 0 && (
        <Attention clear="No offers about to run out and no declined leads waiting for a new home."
          items={[
            ...(expiring.length ? [{ key: 'exp', badge: 'Runs out soon', tone: 'due', text: <>{expiring.length} {expiring.length === 1 ? 'offer runs' : 'offers run'} out within a day without an answer: {expiring.map((x) => x.lead_name).slice(0, 3).join(', ')}.</> }] : []),
            ...(declined.length ? [{ key: 'dec', badge: 'Declined', tone: 'rejected', text: <>{declined.length} {declined.length === 1 ? 'lead was' : 'leads were'} declined and {declined.length === 1 ? 'is' : 'are'} still open. Offer {declined.length === 1 ? 'it' : 'them'} to someone else.</>, action: 'Show closed', onClick: () => setTab('closed') }] : [])
          ]} />
      )}
      <div className="stats">
        <Stat label="Waiting for an answer" value={shares.filter((x) => x.status === 'offered').length} tone={expiring.length ? 'warn' : undefined} note={expiring.length ? `${expiring.length} run out within a day` : 'None about to run out'} />
        <Stat label="Partners working" value={shares.filter((x) => x.status === 'accepted').length} />
        <Stat label="Won by partners" value={shares.filter((x) => x.status === 'won').length} tone="good" />
      </div>

      <FilterBar search={search} onSearch={setSearch} placeholder="Lead, company or partner" active={tab !== 'live' || !!search}
        onClear={() => { setTab('live'); setSearch(''); }} shown={rows.length} noun={['lead', 'leads']}>
        <Segmented label="Show" value={tab} onChange={setTab}
          options={(['live', 'closed', 'all'] as Tab[]).map((t) => ({ value: t, label: `${t === 'live' ? 'With partners' : t === 'closed' ? 'Closed' : 'All'} · ${counts[t]}` }))} />
      </FilterBar>

      {rows.length === 0 ? (
        <div className="card">
          {search
            ? <EmptyState icon="search" title="Nothing matches" line="Try another name." action={{ label: 'Clear filters', onClick: () => { setTab('live'); setSearch(''); } }} />
            : partners.length === 0
            ? <EmptyState icon="crm" title="No active partners yet" line="Add a partner and give them a portal link, then you can share leads with them." action={{ label: 'Add a partner', href: '/dashboard/partners/list' }} />
            : <EmptyState icon="deal" title={tab === 'live' ? 'No leads with partners right now' : 'Nothing here yet'}
                line={leads.length ? 'Pick an open lead and offer it to a partner. They get a set time to answer.' : 'You have no open leads to share.'}
                action={account?.canEdit && leads.length ? { label: 'Share a lead', onClick: () => setOffering(null) } : { label: 'Open leads in CRM', href: '/dashboard/crm' }} />}
        </div>
      ) : (
        <div className={`card table-wrap ${s.touch}`}>
          <table>
            <thead><tr><th>Lead</th><th>Partner</th><th className={s.hideSm}>Offered</th><th>Status</th><th className={s.hideSm}>Latest from partner</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {rows.map((x) => {
                const fromPartner = (x.updates || []).filter((u: any) => u.by_partner);
                const latest = fromPartner[0];
                return (
                  <tr key={x.id}>
                    <td className="wrap"><Link href={`/dashboard/crm/lead/${x.lead_id}`}><strong>{x.lead_name}</strong></Link><div className={s.sub}>{x.company_name || x.email || ''}</div></td>
                    <td>{x.partner}</td>
                    <td className={s.hideSm}>{formatDate(x.offered_at)}{x.offered_by_name && <div className={s.sub}>by {x.offered_by_name}</div>}</td>
                    <td>
                      <ShareBadge status={x.status} />
                      {x.status === 'offered' && <div className={s.sub}>{timeLeft(x.respond_by)}</div>}
                      {x.status === 'declined' && x.decline_reason && <div className={s.sub}>{x.decline_reason}</div>}
                    </td>
                    <td className={`wrap ${s.hideSm}`}>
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
                        <div className="row-actions"><button className="small" disabled={busy} aria-label={`Take back ${x.lead_name} from ${x.partner}`} onClick={async () => (await confirmDialog(`Take ${x.lead_name} back from ${x.partner}? They won’t see it any more.`)) && withdraw(x)}>Take back</button></div>
                      )}
                      {account?.canEdit && !live(x) && x.lead_status !== 'converted' && x.lead_status !== 'disqualified' && (
                        <div className="row-actions"><button className="small" aria-label={`Offer ${x.lead_name} again`} onClick={() => setOffering({ id: x.lead_id, name: x.lead_name })}>Offer again</button></div>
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
