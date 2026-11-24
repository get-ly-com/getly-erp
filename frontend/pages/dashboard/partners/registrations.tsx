import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Facts, rowOpener } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Attention, Badge, Failed, FilterBar, Loading, PartnersPage, cash, daysSince, matches, useData, useQueryFilter } from '@/components/PartnersKit';
import Segmented from '@/components/ui/Segmented';
import { RegisterForm } from '@/components/PartnersForms';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';

export default function Registrations() {
  return <AppShell><RegistrationsApp /></AppShell>;
}

type Tab = 'pending' | 'approved' | 'rejected' | 'all';

function RegistrationsApp() {
  const account = useAccount();
  const manager = !!account?.isManager;
  const { data, error, load } = useData<any[]>('market', 'registrations');
  const partners = useData<any>('market', 'partner_data');
  const [tab, setTab] = useQueryFilter<Tab>('show', ['pending', 'approved', 'rejected', 'all'], 'pending');
  const [search, setSearch] = useState('');
  const [approving, setApproving] = useState<any | null>(null);
  const [rejecting, setRejecting] = useState<any | null>(null);
  const [adding, setAdding] = useState(false);
  const [peek, setPeek] = useState<any>(null);

  const rows = useMemo(() => (data || []).filter((r) => (tab === 'all' || r.status === tab) && matches(search, r.company_name, r.partner, r.title, r.contact_name, r.contact_email)), [data, tab, search]);
  const counts = useMemo(() => {
    const c: Record<string, number> = { pending: 0, approved: 0, rejected: 0, all: (data || []).length };
    (data || []).forEach((r) => { c[r.status] = (c[r.status] || 0) + 1; });
    return c;
  }, [data]);
  const cur = partners.data?.currency;
  const pendingRows = (data || []).filter((r) => r.status === 'pending');
  const clashes = pendingRows.filter((r) => (r.conflicts || []).length > 0);
  const stale = pendingRows.filter((r) => daysSince(r.created_at) > 7).sort((a, b) => daysSince(b.created_at) - daysSince(a.created_at));
  const active = (partners.data?.partners || []).filter((p: any) => p.status === 'active');

  const line = 'Deals partners say they brought you. Each is checked against your pipeline and other partners before you decide.';
  const add = account?.canEdit && active.length > 0
    ? <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> Register deal</button> : undefined;
  if (error) return <PartnersPage title="Deal registrations" line={line}><Failed what="Registrations" error={error} retry={load} /></PartnersPage>;
  if (!data) return <PartnersPage title="Deal registrations" line={line}><Loading stats={0} columns={6} /></PartnersPage>;

  return (
    <PartnersPage title="Deal registrations" line={line} actions={add}>
      <Attention clear="Every registration has a decision."
        items={[
          ...(clashes.length ? [{ key: 'clash', badge: 'May clash', tone: 'overdue', text: <>{clashes.length} waiting {clashes.length === 1 ? 'registration may be' : 'registrations may be'} a customer you already have. Check before approving.</>, action: 'Show them', onClick: () => { setTab('pending'); setSearch(''); } }] : []),
          ...(stale.length ? [{ key: 'stale', badge: 'Waiting', tone: 'due', text: <>{stale.length} {stale.length === 1 ? 'partner has' : 'partners have'} waited over a week for a decision. Oldest: {stale[0].company_name}, {daysSince(stale[0].created_at)} days.</>, action: manager ? 'Decide now' : undefined, onClick: () => setPeek(stale[0]) }] : []),
          ...(!clashes.length && !stale.length && counts.pending ? [{ key: 'pending', badge: 'To review', tone: 'pending', text: <>{counts.pending} {counts.pending === 1 ? 'registration is' : 'registrations are'} waiting for a decision.</> }] : [])
        ]} />
      <FilterBar search={search} onSearch={setSearch} placeholder="Customer, partner or contact" active={tab !== 'pending' || !!search}
        onClear={() => { setTab('pending'); setSearch(''); }} shown={rows.length} noun={['registration', 'registrations']}>
        <Segmented label="Status" value={tab} onChange={setTab}
          options={(['pending', 'approved', 'rejected', 'all'] as Tab[]).map((t) => ({ value: t, label: `${t === 'pending' ? 'To review' : t === 'all' ? 'All' : t[0].toUpperCase() + t.slice(1)} · ${counts[t] || 0}` }))} />
      </FilterBar>

      {rows.length === 0 ? (
        <div className="card">
          {search
            ? <EmptyState icon="search" title="Nothing matches" line="Try another name, or clear the filters." action={{ label: 'Clear filters', onClick: () => { setTab('pending'); setSearch(''); } }} />
            : tab === 'pending' && data.length > 0
            ? <EmptyState tone="done" icon="paid" title="Nothing to review" line="You’ve decided every registration. Time is yours again." />
            : <EmptyState icon="deal" title={tab === 'pending' ? 'No registrations yet' : `No ${tab === 'all' ? '' : tab + ' '}registrations`}
                line="Partners register deals from their portal link. You can also add one for them."
                action={tab !== 'all' && data.length > 0 ? { label: 'Show all', onClick: () => setTab('all') } : undefined} />}
        </div>
      ) : (
        <div className={`card table-wrap ${s.touch}`}>
          <table>
            <thead><tr><th>Customer</th><th className={s.hideSm}>Partner</th><th className="num">Value</th><th className={s.hideSm}>Registered</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {rows.map((r) => {
                const conflicts: any[] = r.conflicts || [];
                return (
                  <tr key={r.id} {...rowOpener(() => setPeek(r))} tabIndex={0} aria-label={`Open ${r.company_name}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(r); } }}>
                    <td className="wrap">
                      <strong>{r.company_name}</strong>
                      <div className={s.sub}>{r.title}{r.contact_name || r.contact_email ? ` · ${[r.contact_name, r.contact_email].filter(Boolean).join(', ')}` : ''}</div>
                      {r.status === 'pending' && conflicts.length > 0 && (
                        <div className={s.conflict}>
                          <span className={s.conflictPill}><Icon name="warn" size={13} /> May clash with</span>
                          <ul>
                            {conflicts.map((c) => (
                              <li key={`${c.kind}${c.id}`}>
                                {c.kind === 'deal'
                                  ? <>Your deal <Link href={`/dashboard/crm/deal/${c.id}`}>{c.title}</Link> ({c.company || 'same contact'}, {c.stage})</>
                                  : <>{c.partner} registered {c.company} ({c.status === 'pending' ? 'waiting for a decision' : `protected until ${formatDate(c.expires_on)}`})</>}
                              </li>
                            ))}
                          </ul>
                        </div>
                      )}
                      {r.status === 'rejected' && r.decision_note && <div className={s.sub}>Reason: {r.decision_note}</div>}
                    </td>
                    <td className={s.hideSm}>{r.partner}<div className={s.sub}>{r.source === 'portal' ? 'From their portal' : 'Added by your team'}</div></td>
                    <td className="num">{r.value !== null ? cash(r.value, cur) : '—'}</td>
                    <td className={s.hideSm}>{formatDate(r.created_at)}{r.expected_close && <div className={s.sub}>Close {formatDate(r.expected_close)}</div>}</td>
                    <td>
                      <Badge status={r.status} />
                      {r.status === 'pending' && daysSince(r.created_at) > 7 && <div className={s.sub}><span className="badge due">Waiting {daysSince(r.created_at)} days</span></div>}
                      {r.status === 'approved' && (
                        <div className={s.sub}>
                          {r.deal_id ? <Link href={`/dashboard/crm/deal/${r.deal_id}`}>{r.deal_stage || 'Deal'}</Link> : 'Deal deleted'}
                          {r.expires_on && ` · protected to ${formatDate(r.expires_on)}`}
                        </div>
                      )}
                      {r.decided_by_name && r.status !== 'pending' && <div className={s.sub}>By {r.decided_by_name}</div>}
                    </td>
                    <td>
                      {r.status === 'pending' && manager && (
                        <div className="row-actions">
                          <button className="small" onClick={() => setApproving(r)} aria-label={`Approve ${r.company_name}`}>Approve</button>
                          <button className="small ghost" onClick={() => setRejecting(r)} aria-label={`Reject ${r.company_name}`}>Reject</button>
                        </div>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          <Drawer open={!!peek} title={peek?.company_name} subtitle={peek?.title} onClose={() => setPeek(null)}
            footer={peek && peek.status === 'pending' && manager ? <>
              <button onClick={() => { setRejecting(peek); setPeek(null); }}>Reject</button>
              <button className="primary" onClick={() => { setApproving(peek); setPeek(null); }}>Approve</button>
            </> : undefined}>
            {peek && <Facts items={[
              ['Partner', peek.partner],
              ['Contact', [peek.contact_name, peek.contact_email].filter(Boolean).join(', ')],
              ['Status', <Badge status={peek.status} />],
              ['Deal', peek.deal_id ? <Link href={`/dashboard/crm/deal/${peek.deal_id}`}>{peek.deal_stage || 'Deal'}</Link> : null],
              ['Protected to', peek.expires_on ? formatDate(peek.expires_on) : null],
              ['Decided by', peek.decided_by_name],
            ]} />}
          </Drawer>
        </div>
      )}
      {!manager && counts.pending > 0 && <p className="muted small">Owners and admins approve or reject registrations.</p>}

      {approving && <ApproveForm reg={approving} onClose={() => setApproving(null)} onSaved={load} />}
      {rejecting && <RejectForm reg={rejecting} onClose={() => setRejecting(null)} onSaved={load} />}
      {adding && <RegisterForm partners={active} onClose={() => setAdding(false)} onSaved={async () => { setTab('pending'); await load(); }} />}
    </PartnersPage>
  );
}

function ApproveForm({ reg, onClose, onSaved }: { reg: any; onClose: () => void; onSaved: () => void }) {
  const conflicts: any[] = reg.conflicts || [];
  const deals = conflicts.filter((c) => c.kind === 'deal');
  const others = conflicts.filter((c) => c.kind === 'registration');
  const [choice, setChoice] = useState<string>(deals[0]?.id || 'new');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result: any = await rpc('market', 'approve_registration', {
          p_registration: reg.id, p_deal: choice === 'new' ? null : choice, p_override: conflicts.length > 0 && choice === 'new', p_note: note
        });
        toast.success('Registration approved', { detail: `${reg.partner} is protected on ${reg.company_name} until ${formatDate(result?.expires_on)}` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Approve ${reg.company_name}`} onClose={onClose}>
      <form onSubmit={submit}>
        {conflicts.length === 0
          ? <p className="muted" style={{ marginTop: 0 }}>Nothing in your pipeline or from other partners matches. Approving adds a deal in CRM for {reg.company_name}, credited to {reg.partner}.</p>
          : <p className="muted" style={{ marginTop: 0 }}>This may already be yours. Link the registration to your deal, so {reg.partner} earns commission on it, or approve it as a separate new deal.</p>}
        {others.length > 0 && (
          <p className="notice">{others.map((o) => `${o.partner} also registered ${o.company}`).join('. ')}. Approving this one doesn’t reject theirs.</p>
        )}
        <div className={s.choice}>
          {deals.map((d) => (
            <label key={d.id}>
              <input type="radio" name="deal" checked={choice === d.id} onChange={() => setChoice(d.id)} />
              <span>Link to <strong>{d.title}</strong><br /><span className={s.sub}>{d.company || 'Same contact'} · {d.stage}{d.value ? ` · ${cash(d.value)}` : ''}</span></span>
            </label>
          ))}
          <label>
            <input type="radio" name="deal" checked={choice === 'new'} onChange={() => setChoice('new')} />
            <span>{conflicts.length ? 'Approve as a new deal anyway' : 'Add a new deal in CRM'}<br /><span className={s.sub}>{reg.title}{reg.value ? ` · ${cash(reg.value)}` : ''}</span></span>
          </label>
        </div>
        <label style={{ display: 'grid', gap: 6, marginTop: 12 }}>Note (optional)<input maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Approving…' : 'Approve'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function RejectForm({ reg, onClose, onSaved }: { reg: any; onClose: () => void; onSaved: () => void }) {
  const [reason, setReason] = useState((reg.conflicts || []).some((c: any) => c.kind === 'deal') ? 'This customer is already in our pipeline.' : '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('market', 'reject_registration', { p_registration: reg.id, p_reason: reason });
        toast.success('Registration rejected', { detail: `${reg.partner} will see your reason in their portal` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Reject ${reg.company_name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <label style={{ display: 'grid', gap: 6 }}>Reason the partner will see<textarea required rows={3} maxLength={500} value={reason} onChange={(e) => setReason(e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="danger" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Rejecting…' : 'Reject'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
