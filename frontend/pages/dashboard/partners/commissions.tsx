import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, Fragment, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Facts, rowOpener } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Attention, Badge, Failed, FilterBar, Loading, PartnersPage, Stat, cash, pct, useData, useQueryFilter } from '@/components/PartnersKit';
import { ShareBar } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { monthRange } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Commissions() {
  return <AppShell><CommissionsApp /></AppShell>;
}

function CommissionsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const manager = !!account?.isManager;
  const { data, error, load } = useData<any>('market', 'commission_data');
  const partners = useData<any>('market', 'partner_data');
  const [partner, setPartner] = useState('');
  const [stState, setStState] = useQueryFilter<'all' | 'open' | 'billed' | 'void'>('statements', ['all', 'open', 'billed', 'void'], 'all');
  const [open, setOpen] = useState<string | null>(null);
  const [making, setMaking] = useState(false);
  const [peek, setPeek] = useState<any>(null);
  const { busy, run } = useSubmit();

  const recalc = (quiet = false) => run(async () => {
    try {
      const result: any = await rpc('market', 'calculate_commissions');
      await load();
      if (!quiet) {
        if (result.added || result.removed) toast.success('Commission brought up to date', { detail: `${result.added} added, ${result.removed} taken off as their invoices are no longer paid` });
        else toast.info('Already up to date', { detail: 'Every paid invoice on a partner deal is counted' });
      }
    } catch (err: any) {
      if (!quiet) toast.error('Commission wasn’t worked out', { detail: err.message });
    }
  });
  // Paid invoices since the last visit
  useEffect(() => { if (canEdit) recalc(true); }, [canEdit]); // eslint-disable-line react-hooks/exhaustive-deps

  const lines = useMemo(() => (data?.lines || []).filter((l: any) => !partner || l.partner_id === partner), [data, partner]);
  const allStatements = useMemo(() => (data?.statements || []).filter((x: any) => !partner || x.partner_id === partner), [data, partner]);
  const statements = allStatements.filter((x: any) => stState === 'all' || x.status === stState);

  const line = 'Worked out from paid invoices on approved partner deals. Statements gather it by period and become bills in Accounting.';
  const actions = (
    <>
      {canEdit && <button onClick={() => recalc()} disabled={busy}>Work out again</button>}
      {canEdit && <button className="primary" onClick={() => setMaking(true)}><Icon name="plus" size={16} /> New statement</button>}
    </>
  );
  if (error) return <PartnersPage title="Commissions" line={line}><Failed what="Commissions" error={error} retry={load} /></PartnersPage>;
  if (!data) return <PartnersPage title="Commissions" line={line} actions={actions}><Loading stats={3} columns={7} /></PartnersPage>;
  const cur = data.currency;

  const unstated = lines.filter((l: any) => !l.statement_id).reduce((sum: number, l: any) => sum + Number(l.amount), 0);
  const openTotal = allStatements.filter((x: any) => x.status === 'open').reduce((sum: number, x: any) => sum + Number(x.total), 0);
  const billedUnpaid = allStatements.filter((x: any) => x.status === 'billed' && x.bill_status !== 'paid').reduce((sum: number, x: any) => sum + Number(x.total), 0);

  const bill = (x: any) => run(async () => {
    try {
      await rpc('market', 'bill_statement', { p_statement: x.id });
      toast.success('Bill created', { detail: `A draft bill for ${cash(x.total, cur)} to ${x.partner} is waiting in Accounting` });
      await load();
    } catch (err: any) {
      toast.error('No bill created', { detail: err.message });
    }
  });
  const voidIt = (x: any) => run(async () => {
    if (!(await confirmDialog(`Void statement ${x.number}? Its commission goes back to be put on another statement${x.bill_id ? ', and its draft bill is voided' : ''}.`))) return;
    try {
      await rpc('market', 'void_statement', { p_statement: x.id });
      toast.success('Statement voided');
      await load();
    } catch (err: any) {
      toast.error('Statement wasn’t voided', { detail: err.message });
    }
  });

  return (
    <PartnersPage title="Commissions" line={line} actions={actions}>
      <Attention clear="All commission is on statements and every statement has been billed."
        items={[
          ...(unstated > 0 ? [{ key: 'unstated', badge: 'Not on a statement', tone: 'due', text: <>{cash(unstated, cur)} earned but not on a statement, so it can’t be paid yet.</>, action: canEdit ? 'New statement' : undefined, onClick: () => setMaking(true) }] : []),
          ...(openTotal > 0 ? [{ key: 'open', badge: 'To bill', tone: 'pending', text: <>{allStatements.filter((x: any) => x.status === 'open').length} open {allStatements.filter((x: any) => x.status === 'open').length === 1 ? 'statement' : 'statements'} for {cash(openTotal, cur)} {manager ? 'need' : 'are waiting for'} a bill.</>, action: 'Show open', onClick: () => setStState('open') }] : []),
          ...(billedUnpaid > 0 ? [{ key: 'unpaid', badge: 'Unpaid', tone: 'unpaid', text: <>{cash(billedUnpaid, cur)} billed to partners and not paid yet.</>, action: 'Open bills', href: '/dashboard/accounting/bills' }] : [])
        ]} />
      {unstated + openTotal + billedUnpaid > 0 && (
        <div className="card">
          <ShareBar title="Commission still to pay" total={unstated + openTotal + billedUnpaid} fmt={(n) => cash(n, cur)}
            parts={[{ label: 'Not on a statement', amount: unstated, tone: 'warn' }, { label: 'Open statements', amount: openTotal, tone: 'accent' }, { label: 'Billed, not paid', amount: billedUnpaid, tone: 'neutral' }]} />
        </div>
      )}
      <div className="stats">
        <Stat label="Not on a statement" value={cash(unstated, cur)} note="Earned, waiting for the next statement" />
        <Stat label="Open statements" value={cash(openTotal, cur)} note="Ready to turn into bills" tone={openTotal ? 'warn' : undefined} />
        <Stat label="Billed, not paid yet" value={cash(billedUnpaid, cur)} note="Approve and pay these in Bills" href="/dashboard/accounting/bills" />
      </div>

      <FilterBar active={!!partner || stState !== 'all'} onClear={() => { setPartner(''); setStState('all'); }} shown={statements.length} noun={['statement', 'statements']}>
        {(partners.data?.partners || []).length > 1 && (
          <label>Partner
            <select value={partner} onChange={(e) => setPartner(e.target.value)}>
              <option value="">Everyone</option>
              {partners.data.partners.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
        )}
        <Segmented label="Statements" value={stState} onChange={setStState}
          options={(['all', 'open', 'billed', 'void'] as const).map((st) => ({ value: st, label: `${st === 'all' ? 'All' : st[0].toUpperCase() + st.slice(1)} · ${allStatements.filter((x: any) => st === 'all' || x.status === st).length}` }))} />
      </FilterBar>

      <div className="card">
        <div className={s.cardHead}><h2>Statements</h2></div>
        {statements.length === 0 && allStatements.length > 0 ? <EmptyState compact icon="search" title={`No ${stState} statements`} action={{ label: 'Clear filters', onClick: () => { setPartner(''); setStState('all'); } }} />
          : statements.length === 0 ? <EmptyState compact icon="invoice" title="No statements yet" line="Make one per partner for a month or quarter. It lists their commission and becomes a bill to pay." action={canEdit ? { label: 'New statement', onClick: () => setMaking(true) } : undefined} /> : (
          <div className={`table-wrap ${s.touch}`}>
            <table>
              <thead><tr><th>Statement</th><th>Partner</th><th className={s.hideSm}>Period</th><th className={`num ${s.hideSm}`}>Lines</th><th className="num">Total</th><th>Status</th><th /></tr></thead>
              <tbody>
                {statements.map((x: any) => (
                  <tr key={x.id} {...rowOpener(() => setPeek(x))} tabIndex={0} aria-label={`Open ${x.number}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(x); } }}>
                    <td><strong>{x.number}</strong></td>
                    <td>{x.partner}</td>
                    <td className={s.hideSm}>{formatDate(x.period_start)} to {formatDate(x.period_end)}</td>
                    <td className={`num ${s.hideSm}`}>{x.lines}</td>
                    <td className="num">{cash(x.total, x.currency)}</td>
                    <td>
                      <Badge status={x.status === 'billed' && x.bill_status === 'paid' ? 'paid' : x.status} />
                      {x.bill_number && <div className={s.sub}><Link href="/dashboard/accounting/bills">{x.bill_number}</Link> · {x.bill_status}</div>}
                    </td>
                    <td>
                      <div className="row-actions">
                        {manager && x.status === 'open' && <button className="small" onClick={() => bill(x)} disabled={busy} aria-label={`Create a bill for ${x.number}`}>Create bill</button>}
                        {manager && x.status !== 'void' && (x.status === 'open' || ['draft', 'void'].includes(x.bill_status)) && <button className="small ghost danger" onClick={() => voidIt(x)} disabled={busy} aria-label={`Void ${x.number}`}>Void</button>}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            <Drawer open={!!peek} title={peek?.number} subtitle={peek?.partner} onClose={() => setPeek(null)}
              footer={peek && manager ? <>
                {peek.status !== 'void' && (peek.status === 'open' || ['draft', 'void'].includes(peek.bill_status)) && <button onClick={() => { voidIt(peek); setPeek(null); }} disabled={busy}>Void</button>}
                {peek.status === 'open' && <button className="primary" onClick={() => { bill(peek); setPeek(null); }} disabled={busy}>Create bill</button>}
              </> : undefined}>
              {peek && <Facts items={[
                ['Period', `${formatDate(peek.period_start)} to ${formatDate(peek.period_end)}`],
                ['Lines', String(peek.lines)],
                ['Total', cash(peek.total, peek.currency)],
                ['Status', <Badge status={peek.status === 'billed' && peek.bill_status === 'paid' ? 'paid' : peek.status} />],
                ['Bill', peek.bill_number ? <Link href="/dashboard/accounting/bills">{peek.bill_number} · {peek.bill_status}</Link> : null],
              ]} />}
            </Drawer>
          </div>
        )}
      </div>

      <div className="card">
        <div className={s.cardHead}><h2>Commission earned</h2><span className="muted small" role="status" aria-live="polite">{lines.length} {lines.length === 1 ? 'line' : 'lines'}</span></div>
        {lines.length === 0 ? <EmptyState compact icon="money" title="No commission yet" line="It appears here when an invoice for a customer on an approved partner deal is paid, or a deal paid on its value is won." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Earned</th><th>Partner</th><th className={s.hideSm}>Customer</th><th className={s.hideSm}>From</th><th className={`num ${s.hideSm}`}>Sales</th><th className={`num ${s.hideSm}`}>Rate</th><th className="num">Commission</th><th>Statement</th></tr></thead>
              <tbody>
                {lines.map((l: any) => (
                  <Fragment key={l.id}>
                    <tr>
                      <td>{formatDate(l.earned_on)}</td>
                      <td>{l.partner}</td>
                      <td className={s.hideSm}>{l.company_name}</td>
                      <td className={s.hideSm}>
                        {l.basis === 'invoice'
                          ? <Link href={`/dashboard/accounting/invoice/${l.invoice_id}`}>{l.invoice_number}</Link>
                          : <>Won deal{l.deal_id && <> <Link href={`/dashboard/crm/deal/${l.deal_id}`}>{l.deal_title}</Link></>}</>}
                        {l.detail?.length > 1 && <> · <button type="button" className="link small" onClick={() => setOpen(open === l.id ? null : l.id)}>{open === l.id ? 'Hide lines' : `${l.detail.length} lines`}</button></>}
                      </td>
                      <td className={`num ${s.hideSm}`}>{cash(l.base_amount, l.currency)}</td>
                      <td className={`num ${s.hideSm}`}>{pct(l.commission_pct)}</td>
                      <td className="num"><strong>{cash(l.amount, l.currency)}</strong></td>
                      <td>{l.statement_number || <span className="badge due">Not yet</span>}</td>
                    </tr>
                    {open === l.id && (
                      <tr>
                        <td />
                        <td colSpan={7}>
                          <table className={s.detail}><tbody>
                            {l.detail.map((d: any, i: number) => (
                              <tr key={i}><td>{d.description || 'Line'}</td><td className="num">{cash(d.base, l.currency)}</td><td className="num">{pct(d.pct)}</td><td className="num">{cash(d.commission, l.currency)}</td></tr>
                            ))}
                          </tbody></table>
                        </td>
                      </tr>
                    )}
                  </Fragment>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      {making && <StatementForm partners={partners.data?.partners || []} lines={data.lines} onClose={() => setMaking(false)} onSaved={load} />}
    </PartnersPage>
  );
}

function StatementForm({ partners, lines, onClose, onSaved }: { partners: any[]; lines: any[]; onClose: () => void; onSaved: () => void }) {
  const [start, end] = monthRange(-1);
  const waiting = (id: string) => lines.filter((l) => l.partner_id === id && !l.statement_id);
  const first = partners.find((p) => waiting(p.id).length) || partners[0];
  const [form, setForm] = useState({ partner: first?.id || '', from: start, to: end });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const included = waiting(form.partner).filter((l) => l.earned_on >= form.from && l.earned_on <= form.to);
  const total = included.reduce((sum, l) => sum + Number(l.amount), 0);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('market', 'create_statement', { p_partner: form.partner, p_from: form.from, p_to: form.to });
        toast.success('Statement made', { detail: 'Create its bill when you’re ready to pay' });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="New commission statement" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Partner
            <select required value={form.partner} onChange={(e) => setForm({ ...form, partner: e.target.value })}>
              {partners.map((p) => <option key={p.id} value={p.id}>{p.name}{waiting(p.id).length ? ` (${waiting(p.id).length} waiting)` : ''}</option>)}
            </select>
          </label>
          <label>From<input type="date" required value={form.from} onChange={(e) => setForm({ ...form, from: e.target.value })} /></label>
          <label>To<input type="date" required min={form.from} value={form.to} onChange={(e) => setForm({ ...form, to: e.target.value })} /></label>
        </div>
        <p className="muted small">{included.length ? `${included.length} ${included.length === 1 ? 'line' : 'lines'}, ${cash(total)}, earned in these dates and not on a statement yet.` : 'No commission waiting for these dates yet. Paid invoices are counted when you make it.'}</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !form.partner} aria-busy={busy || undefined}>{busy ? 'Making…' : 'Make statement'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
