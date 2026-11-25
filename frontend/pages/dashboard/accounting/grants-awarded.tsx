import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import { ShareBar } from '@/components/ui/DataViz';
import k from '@/styles/accounting.module.css';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Grants the organisation gives out. Payments are checked against the fund's budget and posted to the books.
// Awards marked public appear on a public register page anyone with the link can open.
export default function GrantsAwarded() {
  return <AppShell><AwardsApp /></AppShell>;
}

function AwardsApp() {
  const [data, setData] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any | null>(null);
  const [paying, setPaying] = useState<any | null>(null);
  const { busy, run } = useSubmit();
  const [filter, setFilter] = useState<string>('all');
  const [q, setQ] = useState('');

  const load = async () => {
    try { setData(await rpc('accounting', 'ps_awards_list')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const blank = () => ({ recipient_kind: 'organisation', fund_id: data?.funds[0]?.id || '', account_id: '', awarded_on: today(), is_public: true });

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'ps_award_save', { p_data: editing });
        toast.success(editing.id ? 'Grant saved' : 'Grant awarded', { detail: editing.recipient });
        setEditing(null);
        await load();
      } catch (err: any) { toast.error('Could not save the grant', { detail: err.message }); }
    });
  };

  const pay = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'ps_award_pay', { p_award: paying.id, p_amount: Number(paying.amount), p_bank: paying.bank, p_date: paying.date, p_reference: paying.reference || null });
        toast.success('Payment posted', { detail: `${paying.number} to ${paying.recipient}` });
        setPaying(null);
        await load();
      } catch (err: any) { toast.error('Could not pay the grant', { detail: err.message }); }
    });
  };

  const publish = (on: boolean) => run(async () => {
    try { await rpc('accounting', 'ps_settings_save', { p_data: { publish: on } }); toast.success(on ? 'Register published' : 'Register taken down'); await load(); }
    catch (err: any) { toast.error('Could not change the public register', { detail: err.message }); }
  });

  const link = data?.public_token && typeof window !== 'undefined' ? `${window.location.origin}/grants-register/${data.public_token}` : '';
  const awards: any[] = data?.awards || [];
  const total = awards.filter((a) => a.status !== 'cancelled').reduce((n, a) => n + Number(a.amount), 0);
  const paid = awards.reduce((n, a) => n + Number(a.paid), 0);
  const unpaid = awards.filter((a) => a.status === 'awarded');
  const count = (st: string) => st === 'all' ? awards.length : awards.filter((a) => a.status === st).length;
  const needle = q.trim().toLowerCase();
  const shown = awards.filter((a) => (filter === 'all' || a.status === filter)
    && (!needle || [a.number, a.recipient, a.purpose, a.programme, a.fund].some((v) => String(v || '').toLowerCase().includes(needle))));

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Grants we award" line="Grants paid out to community groups, businesses and residents. Each payment is checked against the fund’s budget and posted to the books.">
        {data?.can_edit && data.funds.length > 0 && <button className="primary" onClick={() => setEditing(blank())}>Award a grant</button>}
      </PageHead>
      {error && <ErrorNotice title="Grants didn’t load" message={error} onRetry={load} />}

      {data && (
        <div className="card stack">
          <div><h2>Public register</h2>
            <p className="muted">Shows awards marked public: number, recipient, purpose, fund and amount. People who received a grant as individuals are shown as “Individual recipient”.</p></div>
          {data.public_token ? (
            <div className="actions"><input readOnly value={link} onFocus={(e) => e.target.select()} style={{ flex: 1, minWidth: 0 }} aria-label="Public register link" />
              <button onClick={() => { navigator.clipboard?.writeText(link); toast.success('Link copied'); }}>Copy link</button>
              <a href={link} target="_blank" rel="noreferrer">Open</a>
              {data.can_edit && <button className="ghost" disabled={busy} onClick={() => publish(false)}>Take down</button>}</div>
          ) : data.can_edit ? <div className="actions"><button disabled={busy} onClick={() => publish(true)}>Publish the register</button></div> : <p className="muted small">Not published.</p>}
        </div>
      )}

      {!data ? (error ? null : <SkeletonTable rows={4} columns={7} />) : data.funds.length === 0 ? (
        <div className="card"><EmptyState icon="money" title="Add a fund first" line="Grants are paid from a fund, so the budget can be checked." action={{ label: 'Go to funds', href: '/dashboard/accounting/funds' }} /></div>
      ) : awards.length === 0 ? (
        <div className="card"><EmptyState icon="money" title="No grants awarded yet" line="Record each grant you award, then pay it in one go or in parts."
          action={data.can_edit ? { label: 'Award a grant', onClick: () => setEditing(blank()) } : undefined} /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Awarded</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={total} /></strong></div>
            <div className="card"><span className="muted small">Paid</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={paid} /></strong></div>
            <div className="card"><span className="muted small">Still to pay</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={total - paid} /></strong></div>
          </div>
          {total > 0 && <ShareBar title="Awarded grants" total={total} parts={[{ label: 'Paid', amount: paid, tone: 'good' }, { label: 'Still to pay', amount: Math.max(total - paid, 0), tone: 'warn' }]} fmt={(v) => v.toLocaleString(undefined, { maximumFractionDigits: 0 })} />}
          {unpaid.length > 0 && (
            <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul><li><b>{unpaid.length}</b> {unpaid.length === 1 ? 'grant is' : 'grants are'} awarded but not fully paid. <button type="button" className="link" onClick={() => setFilter('awarded')}>Show them</button></li></ul>
            </div>
          )}
          <div className="card table-wrap">
            <div className={k.listBar}>
              <label className={k.search}><span className="sr-only">Search grants</span>
                <input type="search" placeholder="Search number, recipient or purpose" value={q} onChange={(e) => setQ(e.target.value)} /></label>
              <Segmented label="Show grants" size="sm" value={filter} onChange={setFilter} options={[
                { value: 'all', label: `All ${count('all')}` }, { value: 'awarded', label: `To pay ${count('awarded')}` },
                { value: 'paid', label: `Paid ${count('paid')}` }, { value: 'cancelled', label: `Cancelled ${count('cancelled')}` }]} />
            </div>
            {shown.length === 0 ? <EmptyState compact icon="search" title="No grants match" line="Try another search or status." action={{ label: 'Clear filters', onClick: () => { setQ(''); setFilter('all'); } }} /> : (
            <table className={k.collapse}>
              <thead><tr><th>Number</th><th>Recipient</th><th className={k.lo}>Purpose</th><th className={k.lo}>Fund</th><th>Awarded</th><th className={k.lo}>Paid</th><th>Status</th><th /></tr></thead>
              <tbody>{shown.map((a) => (
                <tr key={a.id}>
                  <td><strong>{a.number}</strong><div className="muted small">{formatDate(a.awarded_on)}</div></td>
                  <td>{a.recipient}{a.recipient_kind === 'individual' && <div className="muted small">Individual</div>}</td>
                  <td className={k.lo}>{a.purpose}{a.programme && <div className="muted small">{a.programme}</div>}</td>
                  <td className={k.lo}>{a.fund}<div className="muted small">{a.account}</div></td>
                  <td><Amount value={a.amount} /></td>
                  <td className={k.lo}><Amount value={a.paid} blankZero /></td>
                  <td><span className={`badge ${a.status === 'paid' ? 'success' : a.status === 'cancelled' ? 'danger' : ''}`}>{a.status === 'paid' ? 'Paid' : a.status === 'cancelled' ? 'Cancelled' : 'Awarded'}</span>{!a.is_public && <div className="muted small">Not public</div>}</td>
                  <td>{data.can_edit && <div className="actions">
                    {a.status === 'awarded' && <button className="ghost" aria-label={`Pay ${a.number}`} onClick={() => setPaying({ id: a.id, number: a.number, recipient: a.recipient, amount: String(Number(a.amount) - Number(a.paid)), bank: data.banks[0]?.id || '', date: today() })}>Pay</button>}
                    <button className="ghost" onClick={() => setEditing({ ...a })}>Edit</button></div>}</td>
                </tr>
              ))}</tbody>
            </table>
            )}
          </div>
        </>
      )}

      {editing && data && (
        <Modal title={editing.id ? `Edit ${editing.number}` : 'Award a grant'} onClose={() => setEditing(null)}>
          <form className="stack" onSubmit={save}>
            <div className="form-grid">
              <label>Recipient<input required autoFocus value={editing.recipient || ''} onChange={(e) => setEditing({ ...editing, recipient: e.target.value })} /></label>
              <label>Recipient is<select value={editing.recipient_kind} onChange={(e) => setEditing({ ...editing, recipient_kind: e.target.value })}><option value="organisation">An organisation</option><option value="individual">A person (name kept private)</option></select></label>
              <label>Programme<input value={editing.programme || ''} onChange={(e) => setEditing({ ...editing, programme: e.target.value })} placeholder="Community fund 2026" /></label>
              <label>Amount<input required type="number" min="0.01" step="0.01" value={editing.amount ?? ''} onChange={(e) => setEditing({ ...editing, amount: e.target.value })} /></label>
              <label>Paid from fund<select required value={editing.fund_id} onChange={(e) => setEditing({ ...editing, fund_id: e.target.value })}>{data.funds.map((f: any) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
              <label>Cost account<select required value={editing.account_id} onChange={(e) => setEditing({ ...editing, account_id: e.target.value })}><option value="">Pick an account</option>{data.accounts.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</select></label>
              <label>Awarded on<input type="date" value={editing.awarded_on || ''} onChange={(e) => setEditing({ ...editing, awarded_on: e.target.value })} /></label>
            </div>
            <label>Purpose<input required value={editing.purpose || ''} onChange={(e) => setEditing({ ...editing, purpose: e.target.value })} /></label>
            <label>Notes (not public)<textarea value={editing.notes || ''} onChange={(e) => setEditing({ ...editing, notes: e.target.value })} /></label>
            <label className="checkbox"><input type="checkbox" checked={editing.is_public !== false} onChange={(e) => setEditing({ ...editing, is_public: e.target.checked })} /> Show on the public register</label>
            {editing.id && Number(editing.paid) === 0 && <label className="checkbox"><input type="checkbox" checked={editing.status === 'cancelled'} onChange={(e) => setEditing({ ...editing, status: e.target.checked ? 'cancelled' : 'awarded' })} /> Cancel this grant</label>}
            <div className="actions"><button type="button" onClick={() => setEditing(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
          </form>
        </Modal>
      )}

      {paying && data && (
        <Modal title={`Pay ${paying.number}`} onClose={() => setPaying(null)}>
          <form className="stack" onSubmit={pay}>
            <p className="muted">This posts the payment to the books straight away: the grant cost on the fund, and the money out of the bank account. It can’t be undone here.</p>
            <div className="form-grid">
              <label>Amount<input required type="number" min="0.01" step="0.01" value={paying.amount} onChange={(e) => setPaying({ ...paying, amount: e.target.value })} /></label>
              <label>Paid on<input required type="date" value={paying.date} onChange={(e) => setPaying({ ...paying, date: e.target.value })} /></label>
              <label>From bank account<select required value={paying.bank} onChange={(e) => setPaying({ ...paying, bank: e.target.value })}>{data.banks.map((b: any) => <option key={b.id} value={b.id}>{b.code} {b.name}</option>)}</select></label>
              <label>Reference<input value={paying.reference || ''} onChange={(e) => setPaying({ ...paying, reference: e.target.value })} /></label>
            </div>
            <div className="actions"><button type="button" onClick={() => setPaying(null)}>Cancel</button><button className="primary" disabled={busy || !paying.bank}>{busy ? 'Posting…' : `Pay ${paying.recipient}`}</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
