import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Donors: donor 360, pledges and recurring gifts, numbered donation receipts and UK Gift Aid.
// Gifts post to the books as a settled invoice on the fund's cost center, so Funds shows them as income.
export default function Donors() {
  return <AppShell><DonorsApp /></AppShell>;
}

const METHOD: Record<string, string> = { bank_transfer: 'Bank transfer', direct_debit: 'Direct debit', standing_order: 'Standing order', card: 'Card', cash: 'Cash', cheque: 'Cheque', payroll: 'Payroll giving' };
const FREQ: Record<string, string> = { once: 'One-off pledge', monthly: 'Monthly', quarterly: 'Quarterly', annually: 'Annually' };
const KIND: Record<string, string> = { individual: 'Individual', organisation: 'Organisation', trust: 'Trust or foundation', church: 'Church or faith group', company: 'Company' };

function DonorsApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [openId, setOpenId] = useState('');
  const [claim, setClaim] = useState<any[] | null>(null);
  const [gift, setGift] = useState<{ donor: any; pledge?: any } | null>(null);
  const { busy, run } = useSubmit();
  const load = () => rpc('accounting', 'donors_overview').then((d: any) => { setData(d); setError(''); }).catch((err) => { setError(err.message); });
  useEffect(() => { load(); }, []);

  const donors: any[] = (data?.donors || []).filter((d: any) => !search || `${d.name} ${d.email || ''} ${d.postcode || ''}`.toLowerCase().includes(search.toLowerCase()));

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'donor_save', { p_id: editing.id || null, p_data: editing });
        toast.success(editing.id ? 'Donor saved' : 'Donor added', { detail: editing.name });
        setEditing(null);
        await load();
      } catch (err: any) { toast.error('Could not save the donor', { detail: err.message }); }
    });
  };
  const openClaim = () => rpc<any[]>('accounting', 'gift_aid_claim', { p_mark: false }).then(setClaim).catch((err) => toast.error(err.message));
  const markClaimed = async () => {
    if (!(await confirmDialog('Mark every gift on this schedule as claimed? Do this after you submit the claim to HMRC.'))) return;
    run(async () => {
      try { await rpc('accounting', 'gift_aid_claim', { p_mark: true }); toast.success('Gift Aid marked as claimed'); setClaim(null); await load(); }
      catch (err: any) { toast.error(err.message); }
    });
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Donors" line="Everyone who gives, what they have pledged, their regular gifts, receipts and Gift Aid. Gifts land in the fund they were given to.">
        <button onClick={openClaim}>Gift Aid claim</button>
        <button className="primary" onClick={() => setEditing({ kind: 'individual', communication: 'email', uk_taxpayer: false })}>New donor</button>
      </PageHead>
      {error && <ErrorNotice title="Donors didn’t load" message={error} onRetry={load} />}
      {!data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Given this year</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={data.year.given} /></strong></div>
            <div className="card"><span className="muted small">Gift Aid to claim</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={data.year.gift_aid_unclaimed} /></strong></div>
            <div className="card"><span className="muted small">Pledged, not yet received</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={data.year.pledged_outstanding} /></strong></div>
          </div>
          {data.funds.length === 0 && <div className={`card ${k.attention}`} role="note"><strong>No funds yet.</strong> Add a fund on <Link href="/dashboard/accounting/funds">Funds</Link> so gifts can be kept apart by purpose.</div>}
          {data.due.length > 0 && (
            <div className="card table-wrap">
              <h2>Regular gifts and pledges due</h2>
              <table className={k.collapse}>
                <thead><tr><th>Donor</th><th>Due</th><th>Amount</th><th className={k.lo}>Fund</th><th className={k.lo}>How</th><th /></tr></thead>
                <tbody>{data.due.map((p: any) => (
                  <tr key={p.id}><td>{p.donor}</td><td>{formatDate(p.next_due)}{p.next_due < today() && <span className="badge warn" style={{ marginLeft: 6 }}>Overdue</span>}</td><td><Amount value={p.amount} /> <span className="muted small">{FREQ[p.frequency]}</span></td>
                    <td className={k.lo}>{p.fund || '—'}</td><td className={k.lo}>{METHOD[p.method]}</td>
                    <td><button className="ghost small" onClick={() => setGift({ donor: { id: p.donor_id, name: p.donor }, pledge: p })}>Record gift</button></td></tr>
                ))}</tbody>
              </table>
            </div>
          )}
          {data.donors.length === 0 ? (
            <div className="card"><EmptyState icon="money" title="No donors yet" line="Add the people, trusts and companies who give to you. Record their gifts and Gift Aid declarations here."
              action={{ label: 'New donor', onClick: () => setEditing({ kind: 'individual', communication: 'email' }) }} /></div>
          ) : (
            <div className="card table-wrap">
              <input type="search" aria-label="Search donors" placeholder="Name, email or postcode" value={search} onChange={(e) => setSearch(e.target.value)} />
              <table className={k.collapse}>
                <thead><tr><th>Donor</th><th className={k.lo}>Type</th><th>This year</th><th className={k.lo}>All time</th><th className={k.lo}>Last gift</th><th>Gift Aid</th><th /></tr></thead>
                <tbody>{donors.map((d) => (
                  <tr key={d.id}>
                    <td><button className="link" onClick={() => setOpenId(d.id)}><strong>{d.name}</strong></button>{d.recurring && <span className="badge" style={{ marginLeft: 6 }}>Regular giver</span>}<div className="muted small">{d.email || d.postcode}</div></td>
                    <td className={k.lo}>{KIND[d.kind]}</td>
                    <td><Amount value={d.given_year} blankZero /></td><td className={k.lo}><Amount value={d.given_total} blankZero /></td>
                    <td className={k.lo}>{d.last_gift ? formatDate(d.last_gift) : '—'}</td>
                    <td>{d.gift_aid ? <span className="badge good">Declared</span> : <span className="muted small">No</span>}</td>
                    <td><button className="ghost small" onClick={() => setGift({ donor: d })}>Record gift</button></td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          )}
        </>
      )}

      {editing && (
        <Modal title={editing.id ? `Edit ${editing.name}` : 'New donor'} onClose={() => setEditing(null)}>
          <form className="stack" onSubmit={save}>
            <div className="form-grid">
              <label>Type<select value={editing.kind} onChange={(e) => setEditing({ ...editing, kind: e.target.value })}>{Object.entries(KIND).map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
              {editing.kind === 'individual' && <label>Title<input value={editing.title || ''} onChange={(e) => setEditing({ ...editing, title: e.target.value })} placeholder="Mrs" maxLength={20} /></label>}
            </div>
            <label>Name<input required autoFocus value={editing.name || ''} onChange={(e) => setEditing({ ...editing, name: e.target.value })} placeholder="Eleanor Whitfield" /></label>
            <div className="form-grid">
              <label>Email<input type="email" value={editing.email || ''} onChange={(e) => setEditing({ ...editing, email: e.target.value })} /></label>
              <label>Phone<input value={editing.phone || ''} onChange={(e) => setEditing({ ...editing, phone: e.target.value })} /></label>
            </div>
            <div className="form-grid">
              <label>House name or number<input value={editing.house || ''} onChange={(e) => setEditing({ ...editing, house: e.target.value })} /></label>
              <label>Postcode<input value={editing.postcode || ''} onChange={(e) => setEditing({ ...editing, postcode: e.target.value })} /></label>
            </div>
            <label>Street and town<input value={editing.address || ''} onChange={(e) => setEditing({ ...editing, address: e.target.value })} /></label>
            <div className="form-grid">
              <label>Contact by<select value={editing.communication} onChange={(e) => setEditing({ ...editing, communication: e.target.value })}><option value="email">Email</option><option value="post">Post</option><option value="phone">Phone</option><option value="none">Do not contact</option></select></label>
              {editing.kind === 'individual' && <label className="checkbox"><input type="checkbox" checked={!!editing.uk_taxpayer} onChange={(e) => setEditing({ ...editing, uk_taxpayer: e.target.checked })} /> UK taxpayer</label>}
            </div>
            <label>Notes<textarea value={editing.notes || ''} onChange={(e) => setEditing({ ...editing, notes: e.target.value })} /></label>
            <div className="actions"><button type="button" onClick={() => setEditing(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
          </form>
        </Modal>
      )}
      {openId && <Donor360 id={openId} data={data} onClose={() => setOpenId('')} onEdit={(d) => { setOpenId(''); setEditing(d); }} onChanged={load} />}
      {gift && <GiftForm donor={gift.donor} pledge={gift.pledge} data={data} onClose={() => setGift(null)} onSaved={load} />}
      {claim && (
        <Modal title="Gift Aid claim schedule" onClose={() => setClaim(null)}>
          <div className="stack">
            {claim.length === 0 ? <p className="muted">No unclaimed Gift Aid. Gifts from donors with a live declaration show here.</p> : (
              <>
                <p className="muted">The donor details HMRC Charities Online asks for. Claim {claim.length} gifts worth <Amount value={claim.reduce((n, g) => n + Number(g.gift_aid), 0)} /> in Gift Aid.</p>
                <div className="table-wrap"><table><thead><tr><th>Title</th><th>Name</th><th>House</th><th>Postcode</th><th>Date</th><th>Donation</th><th>Gift Aid</th></tr></thead>
                  <tbody>{claim.map((g) => <tr key={g.gift_id}><td>{g.title || ''}</td><td>{g.name}</td><td>{g.house || ''}</td><td>{g.postcode || ''}</td><td>{formatDate(g.received_on)}</td><td><Amount value={g.amount} /></td><td><Amount value={g.gift_aid} /></td></tr>)}</tbody></table></div>
              </>
            )}
            <div className="actions"><button onClick={() => window.print()}>Print</button>{claim.length > 0 && <button className="primary" disabled={busy} onClick={markClaimed}>Mark as claimed</button>}</div>
          </div>
        </Modal>
      )}
    </div>
  );
}

function Donor360({ id, data, onClose, onEdit, onChanged }: { id: string; data: any; onClose: () => void; onEdit: (d: any) => void; onChanged: () => any }) {
  const [view, setView] = useState<any>(null);
  const [pledge, setPledge] = useState<any>(null);
  const [gift, setGift] = useState<any>(null);
  const [receipt, setReceipt] = useState<any>(null);
  const { busy, run } = useSubmit();
  const load = () => rpc('accounting', 'donor_360', { p_donor: id }).then(setView).catch((err) => toast.error(err.message));
  useEffect(() => { load(); }, [id]);
  const refresh = async () => { await load(); await onChanged(); };
  const act = async (name: string, params: any, done: string, ask?: string) => {
    if (ask && !(await confirmDialog(ask))) return;
    run(async () => { try { await rpc('accounting', name, params); toast.success(done); await refresh(); } catch (err: any) { toast.error(err.message); } });
  };
  const savePledge = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('accounting', 'donor_pledge_save', { p_donor: id, p_id: pledge.id || null, p_data: pledge }); toast.success('Pledge saved'); setPledge(null); await refresh(); }
      catch (err: any) { toast.error(err.message); }
    });
  };
  const d = view?.donor;
  return (
    <Modal title={d ? d.name : 'Donor'} onClose={onClose}>
      {!view ? <SkeletonTable rows={3} columns={3} /> : (
        <div className="stack">
          <div className="stats">
            <div className="card"><span className="muted small">Given in total</span><strong style={{ display: 'block' }}><Amount value={view.totals.given} /></strong><span className="muted small">{view.totals.gifts} gifts{view.totals.first_gift ? ` since ${formatDate(view.totals.first_gift)}` : ''}</span></div>
            <div className="card"><span className="muted small">Gift Aid</span><strong style={{ display: 'block' }}><Amount value={view.totals.gift_aid} /></strong><span className="muted small">{view.gift_aid_now ? 'Declaration live' : 'No live declaration'}</span></div>
          </div>
          <p className="muted small">{[KIND[d.kind], d.email, d.phone, [d.house, d.address, d.postcode].filter(Boolean).join(', ')].filter(Boolean).join(' · ')}</p>
          <div className="actions">
            <button onClick={() => onEdit(d)}>Edit details</button>
            <button onClick={() => setPledge({ frequency: 'monthly', method: 'direct_debit', pledged_on: today(), next_due: today(), fund_id: data.funds[0]?.id || '' })}>New pledge or regular gift</button>
            {d.kind === 'individual' && <button onClick={() => act('gift_aid_declare', { p_donor: id, p_data: { declared_on: today(), method: 'written', covers_past_years: true } }, 'Gift Aid declaration recorded', `Record a Gift Aid declaration from ${d.name} dated today, covering the past 4 years and future gifts? Only do this once you hold the signed or recorded declaration.`)}>Record Gift Aid declaration</button>}
            <button className="primary" onClick={() => setGift({})}>Record gift</button>
          </div>

          <h3>Gifts</h3>
          {view.gifts.length === 0 ? <p className="muted">No gifts yet.</p> : (
            <div className="table-wrap"><table><thead><tr><th>Receipt</th><th>Date</th><th>Amount</th><th className={k.lo}>Fund</th><th className={k.lo}>How</th><th>Gift Aid</th><th /></tr></thead>
              <tbody>{view.gifts.map((g: any) => (
                <tr key={g.id}><td>#{g.receipt_no}</td><td>{formatDate(g.received_on)}</td><td><Amount value={g.amount} /></td><td className={k.lo}>{g.fund || 'General'}</td><td className={k.lo}>{METHOD[g.method]}{g.invoice_number && <div className="muted small">Posted, {g.invoice_number}</div>}</td>
                  <td>{g.gift_aid_eligible ? <><Amount value={g.gift_aid_amount} />{g.gift_aid_claimed_on && <div className="muted small">Claimed {formatDate(g.gift_aid_claimed_on)}</div>}</> : '—'}</td>
                  <td><button className="ghost small" onClick={() => rpc('accounting', 'donor_receipt', { p_gift: g.id }).then(setReceipt).catch((err) => toast.error(err.message))}>Receipt</button></td></tr>
              ))}</tbody></table></div>
          )}

          <h3>Pledges and regular gifts</h3>
          {view.pledges.length === 0 ? <p className="muted">None.</p> : (
            <div className="table-wrap"><table><thead><tr><th>Pledge</th><th>Amount</th><th>Received</th><th>Next due</th><th>Status</th><th /></tr></thead>
              <tbody>{view.pledges.map((p: any) => (
                <tr key={p.id}><td>{FREQ[p.frequency]}<div className="muted small">{p.fund || 'General'} · {METHOD[p.method]}</div></td><td><Amount value={p.amount} />{p.total_pledged && p.frequency !== 'once' && <div className="muted small">of <Amount value={p.total_pledged} /></div>}</td>
                  <td><Amount value={p.paid} blankZero /></td><td>{p.next_due ? formatDate(p.next_due) : '—'}</td><td><span className="badge">{p.status}</span></td>
                  <td>{p.status === 'active' && <><button className="ghost small" onClick={() => setGift({ pledge: p })}>Record gift</button> <button className="ghost small" disabled={busy} onClick={() => act('donor_pledge_cancel', { p_pledge: p.id }, 'Pledge cancelled', 'Cancel this pledge? Gifts already received stay.')}>Cancel</button></>}</td></tr>
              ))}</tbody></table></div>
          )}

          <h3>Gift Aid declarations</h3>
          {view.declarations.length === 0 ? <p className="muted">None on file.</p> : (
            <ul>{view.declarations.map((g: any) => (
              <li key={g.id}>{g.method === 'oral' ? 'Spoken' : g.method === 'online' ? 'Online' : 'Written'} declaration on {formatDate(g.declared_on)}, covers gifts from {formatDate(g.valid_from)}
                {g.cancelled_on ? <span className="badge" style={{ marginLeft: 6 }}>Cancelled {formatDate(g.cancelled_on)}</span> : <button className="link" style={{ marginLeft: 6 }} disabled={busy} onClick={() => act('gift_aid_cancel', { p_declaration: g.id, p_on: today() }, 'Declaration cancelled', 'Cancel this declaration from today? Gifts after today will not get Gift Aid.')}>Cancel</button>}</li>
            ))}</ul>
          )}
        </div>
      )}
      {pledge && (
        <Modal title="Pledge or regular gift" onClose={() => setPledge(null)}>
          <form className="stack" onSubmit={savePledge}>
            <div className="form-grid">
              <label>Kind<select value={pledge.frequency} onChange={(e) => setPledge({ ...pledge, frequency: e.target.value })}>{Object.entries(FREQ).map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
              <label>{pledge.frequency === 'once' ? 'Amount pledged' : 'Each gift'}<input type="number" required min="0.01" step="0.01" value={pledge.amount || ''} onChange={(e) => setPledge({ ...pledge, amount: e.target.value })} /></label>
            </div>
            <div className="form-grid">
              <label>Fund<select value={pledge.fund_id || ''} onChange={(e) => setPledge({ ...pledge, fund_id: e.target.value })}><option value="">General, no fund</option>{data.funds.map((f: any) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
              <label>Paid by<select value={pledge.method} onChange={(e) => setPledge({ ...pledge, method: e.target.value })}>{Object.entries(METHOD).map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
            </div>
            <div className="form-grid">
              <label>Pledged on<input type="date" value={pledge.pledged_on || ''} onChange={(e) => setPledge({ ...pledge, pledged_on: e.target.value })} /></label>
              <label>{pledge.frequency === 'once' ? 'Expected by' : 'First gift due'}<input type="date" value={pledge.next_due || ''} onChange={(e) => setPledge({ ...pledge, next_due: e.target.value })} /></label>
            </div>
            {pledge.frequency !== 'once' && (
              <div className="form-grid">
                <label>Ends on (optional)<input type="date" value={pledge.ends_on || ''} onChange={(e) => setPledge({ ...pledge, ends_on: e.target.value })} /></label>
                <label>Total pledged (optional)<input type="number" min="0" step="0.01" value={pledge.total_pledged || ''} onChange={(e) => setPledge({ ...pledge, total_pledged: e.target.value })} /></label>
              </div>
            )}
            <label>Notes<textarea value={pledge.notes || ''} onChange={(e) => setPledge({ ...pledge, notes: e.target.value })} placeholder="Grant reference, mandate number" /></label>
            <div className="actions"><button type="button" onClick={() => setPledge(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
      {gift && d && <GiftForm donor={d} pledge={gift.pledge} data={data} onClose={() => setGift(null)} onSaved={refresh} />}
      {receipt && (
        <Modal title={`Donation receipt #${receipt.receipt_no}`} onClose={() => setReceipt(null)}>
          <div className="stack">
            <p><strong>{receipt.organisation}</strong></p>
            <p>{receipt.donor.name}<br />{[receipt.donor.house, receipt.donor.address].filter(Boolean).join(' ')}<br />{receipt.donor.postcode}</p>
            <p>Thank you for your gift of <strong><Amount value={receipt.amount} /></strong> received on {formatDate(receipt.received_on)} by {METHOD[receipt.method]?.toLowerCase()}{receipt.reference ? ` (${receipt.reference})` : ''}.</p>
            {receipt.fund && <p>Your gift goes to <strong>{receipt.fund}</strong>{receipt.fund_kind === 'restricted' && receipt.fund_purpose ? ` and will only be spent on: ${receipt.fund_purpose}` : ''}.</p>}
            {receipt.gift_aid_eligible && <p>Because you have made a Gift Aid declaration we can claim a further <Amount value={receipt.gift_aid_amount} /> from HMRC at no cost to you.</p>}
            <p className="muted small">No goods or services were provided in return for this donation.</p>
            <div className="actions"><button onClick={() => window.print()}>Print</button></div>
          </div>
        </Modal>
      )}
    </Modal>
  );
}

function GiftForm({ donor, pledge, data, onClose, onSaved }: { donor: any; pledge?: any; data: any; onClose: () => void; onSaved: () => any }) {
  const [form, setForm] = useState<any>({ received_on: today(), amount: pledge?.amount || '', method: pledge?.method || 'bank_transfer', fund_id: pledge?.fund_id || '', account_id: data.accounts[0]?.id || '', reference: '', gift_aid: true, notes: '' });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const r: any = await rpc('accounting', 'donor_gift_record', { p_donor: donor.id, p_data: { ...form, pledge_id: pledge?.id || null } });
        toast.success(`Receipt #${r.receipt_no} issued`, { detail: r.gift_aid ? 'Gift Aid applies to this gift.' : r.invoice_id ? 'Posted to the books.' : undefined });
        await onSaved();
        onClose();
      } catch (err: any) { toast.error('Could not record the gift', { detail: err.message }); }
    });
  };
  return (
    <Modal title={`Gift from ${donor.name}`} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Amount<input type="number" required min="0.01" step="0.01" autoFocus value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
          <label>Received on<input type="date" required max={today()} value={form.received_on} onChange={(e) => setForm({ ...form, received_on: e.target.value })} /></label>
        </div>
        <div className="form-grid">
          <label>Paid by<select value={form.method} onChange={(e) => setForm({ ...form, method: e.target.value })}>{Object.entries(METHOD).map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
          <label>Reference<input value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} placeholder="Bank reference or cheque number" /></label>
        </div>
        <div className="form-grid">
          <label>Fund<select value={form.fund_id} disabled={!!pledge?.fund_id} onChange={(e) => setForm({ ...form, fund_id: e.target.value })}><option value="">General, no fund</option>{data.funds.map((f: any) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
          <label>Paid into<select value={form.account_id} onChange={(e) => setForm({ ...form, account_id: e.target.value })}><option value="">Don’t post to the books</option>{data.accounts.map((a: any) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
        </div>
        <label className="checkbox"><input type="checkbox" checked={form.gift_aid} onChange={(e) => setForm({ ...form, gift_aid: e.target.checked })} /> Claim Gift Aid if the donor has a live declaration</label>
        <label>Notes<textarea value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></label>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Record gift'}</button></div>
      </form>
    </Modal>
  );
}
