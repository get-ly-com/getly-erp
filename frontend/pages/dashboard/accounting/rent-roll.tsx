import { FormEvent, Fragment, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, styles } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Rent roll: every rental unit, who lives there, the rent, the deposit held and what is overdue.
// Rent invoices are normal invoices (they show in Invoices, statements and follow-ups). Deposits are
// held for the tenant, so they sit in 2350 Tenant Deposits, a liability, until refunded or kept.

export default function RentRoll() {
  return <AppShell><RentRollApp /></AppShell>;
}

type Option = { id: string; name: string };
type Lease = { id: string; tenant: string; contact_id: string; rent: number; due_day: number; start_date: string; end_date: string | null;
  deposit_required: number; deposit_held: number; balance: number; arrears: number; days_late: number | null; has_link: boolean };
type Unit = { id: string; property_id: string; property: string; name: string; unit_type: string | null; market_rent: number | null; lease: Lease | null };
type Data = {
  properties: (Option & { address: string | null; kind: string; units: number })[];
  units: Unit[];
  totals: { units: number; occupied: number; monthly_rent: number; deposits_held: number; arrears: number };
  deposit_ledger: number; cash_accounts: Option[]; contacts: Option[];
};
type Detail = { invoices: { id: string; number: string; period: string; due_date: string; amount: number; open: number; status: string }[];
  deposits: { kind: string; amount: number; date: string; note: string | null }[];
  repairs: { job_id: string; number: number; title: string; status: string; created_at: string }[] };

const DEPOSIT: Record<string, string> = { receive: 'Received', refund: 'Refunded', keep: 'Kept' };

function RentRollApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [property, setProperty] = useState<null | { name: string; address: string }>(null);
  const [unit, setUnit] = useState<null | { property_id: string; name: string; unit_type: string; market_rent: string }>(null);
  const [lease, setLease] = useState<null | { unit: Unit; contact_id: string; rent: string; due_day: string; start_date: string; end_date: string; deposit_required: string }>(null);
  const [deposit, setDeposit] = useState<null | { lease: Lease; kind: string; amount: string; date: string; cash: string; note: string }>(null);
  const [month, setMonth] = useState(today().slice(0, 7));
  const [open, setOpen] = useState<{ id: string; detail: Detail | null } | null>(null);
  const [show, setShow] = useState<'all' | 'let' | 'vacant' | 'overdue'>('all');
  const [q, setQ] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'rent_roll'));
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<void>) => run(async () => {
    try { setError(''); await fn(); await load(); } catch (err: any) { setError(err.message); }
  });

  const saveProperty = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'save_rental_property', { p_id: null, p_data: { ...property, kind: 'rental' } });
    toast.success('Property added'); setProperty(null);
  }); };
  const saveUnit = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'save_rental_unit', { p_id: null, p_data: unit });
    toast.success('Unit added'); setUnit(null);
  }); };
  const saveLease = (e: FormEvent) => { e.preventDefault(); if (!lease) return; act(async () => {
    const { unit: u, ...rest } = lease;
    await rpc('accounting', 'create_rental_lease', { p_data: { ...rest, unit_id: u.id } });
    toast.success(`Lease started for ${u.property} ${u.name}`); setLease(null);
  }); };
  const saveDeposit = (e: FormEvent) => { e.preventDefault(); if (!deposit) return; act(async () => {
    await rpc('accounting', 'move_rental_deposit', { p_lease: deposit.lease.id, p_kind: deposit.kind, p_amount: Number(deposit.amount),
      p_date: deposit.date, p_cash_account: deposit.kind === 'keep' ? null : deposit.cash, p_note: deposit.note });
    toast.success(`Deposit ${DEPOSIT[deposit.kind].toLowerCase()}: ${money(Number(deposit.amount))}`, { detail: 'Posted to Tenant Deposits' });
    setDeposit(null);
  }); };
  const bill = async () => {
    if (!(await confirmDialog(`Send rent invoices for ${month} to every current tenant? Each lease is billed once a month, and the invoices post to your books.`))) return;
    act(async () => {
      const r = await rpc<{ invoices: number; total: number }>('accounting', 'run_rent_invoices', { p_month: `${month}-01` });
      toast.success(r.invoices ? `${r.invoices} rent invoices sent` : 'Everyone is already billed for that month', { detail: r.invoices ? `Total ${money(r.total)}` : undefined });
    });
  };
  const endLease = (l: Lease) => {
    const end = window.prompt(`Last day of ${l.tenant}'s lease (YYYY-MM-DD)`, today());
    if (!end) return;
    act(async () => { await rpc('accounting', 'end_rental_lease', { p_lease: l.id, p_end: end }); toast.success('Lease ended. The tenant link no longer works.'); });
  };
  const copyLink = (l: Lease) => act(async () => {
    const token = await rpc<string>('accounting', 'rental_portal_link', { p_lease: l.id });
    const url = `${window.location.origin}/tenant/${token}`;
    try { await navigator.clipboard.writeText(url); toast.success('Tenant link copied', { detail: 'Send it to the tenant. Anyone with the link can see this lease.' }); }
    catch { window.prompt('Copy the tenant link', url); }
  });
  const showDetail = async (id: string) => {
    if (open?.id === id) { setOpen(null); return; }
    setOpen({ id, detail: null });
    try { setOpen({ id, detail: await rpc<Detail>('accounting', 'lease_detail', { p_lease: id }) }); } catch (err: any) { setError(err.message); setOpen(null); }
  };

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Rent roll didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={5} columns={6} />}</div>;

  const rentals = data.properties.filter((p) => p.kind === 'rental');
  const t = data.totals;
  const occupancy = Number(t.units) ? Math.round((Number(t.occupied) / Number(t.units)) * 100) : 0;
  const late = data.units.filter((u) => u.lease && Number(u.lease.arrears) > 0);
  const shortDeposit = data.units.filter((u) => u.lease && Number(u.lease.deposit_held) < Number(u.lease.deposit_required)).length;
  const monthOut = new Date(Date.now() + 30 * 86400000).toISOString().slice(0, 10);
  const ending = data.units.filter((u) => u.lease?.end_date && u.lease.end_date <= monthOut).length;
  const depositOff = Math.abs(Number(t.deposits_held) - Number(data.deposit_ledger)) >= 0.005;
  const letCount = data.units.filter((u) => u.lease).length;
  const needle = q.trim().toLowerCase();
  const shownUnits = data.units.filter((u) => (show === 'all' || (show === 'let' ? !!u.lease : show === 'vacant' ? !u.lease : !!u.lease && Number(u.lease.arrears) > 0))
    && (!needle || `${u.property} ${u.name} ${u.lease?.tenant || ''}`.toLowerCase().includes(needle)));

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Rent roll" line="Your rental units, tenants, rent, deposits held and anything overdue. Tenant deposits are money you hold for the tenant, so they sit in Tenant Deposits until you refund or keep them.">
        <button onClick={() => setProperty({ name: '', address: '' })}>Add property</button>
        {rentals.length > 0 && <button className="primary" onClick={() => setUnit({ property_id: rentals[0].id, name: '', unit_type: '', market_rent: '' })}>Add unit</button>}
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {(late.length > 0 || shortDeposit > 0 || ending > 0 || depositOff) && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {late.length > 0 && <li>{late.length} {late.length === 1 ? 'tenant is' : 'tenants are'} behind on rent, {money(t.arrears)} in all. <button type="button" className="small" onClick={() => { setShow('overdue'); setQ(''); }}>Show them</button></li>}
            {shortDeposit > 0 && <li>{shortDeposit} {shortDeposit === 1 ? 'lease has' : 'leases have'} less deposit held than asked for.</li>}
            {ending > 0 && <li>{ending} {ending === 1 ? 'lease ends' : 'leases end'} within 30 days. Renew or plan the move-out.</li>}
            {depositOff && <li>Deposits held ({money(t.deposits_held)}) don’t match the Tenant Deposits account ({money(data.deposit_ledger)}).</li>}
          </ul>
        </div>
      )}

      <div className="stats">
        <div className="card"><span className="muted small">Occupancy</span><strong>{occupancy}%</strong><span className="muted small">{t.occupied} of {t.units} units let</span></div>
        <div className="card"><span className="muted small">Rent a month</span><strong>{money(t.monthly_rent)}</strong></div>
        <div className="card"><span className="muted small">Overdue rent</span><strong>{money(t.arrears)}</strong></div>
        <div className="card"><span className="muted small">Deposits held</span><strong>{money(t.deposits_held)}</strong>
          <span className="muted small">{Number(t.deposits_held) === Number(data.deposit_ledger) ? 'Matches the Tenant Deposits account' : `Tenant Deposits account shows ${money(data.deposit_ledger)}`}</span></div>
      </div>

      {data.units.some((u) => u.lease) && (
        <div className="card report-filters">
          <label>Bill rent for<input type="month" value={month} onChange={(e) => setMonth(e.target.value)} /></label>
          <button className="small" disabled={busy} onClick={bill}>Send rent invoices</button>
          <span className="muted">One invoice per tenant per month. Running it twice never bills anyone twice.</span>
        </div>
      )}

      {property && (
        <form className="card" onSubmit={saveProperty}>
          <h2>Add a rental property</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="Riverside House" value={property.name} onChange={(e) => setProperty({ ...property, name: e.target.value })} /></label>
            <label>Address<input maxLength={500} value={property.address} onChange={(e) => setProperty({ ...property, address: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setProperty(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {unit && (
        <form className="card" onSubmit={saveUnit}>
          <h2>Add a unit</h2>
          <div className="form-grid">
            <label>Property<select value={unit.property_id} onChange={(e) => setUnit({ ...unit, property_id: e.target.value })}>
              {rentals.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
            <label>Unit name or number<input required maxLength={80} placeholder="Flat 2B" value={unit.name} onChange={(e) => setUnit({ ...unit, name: e.target.value })} /></label>
            <label>Type<input maxLength={60} placeholder="2 bedroom" value={unit.unit_type} onChange={(e) => setUnit({ ...unit, unit_type: e.target.value })} /></label>
            <label>Asking rent a month<input type="number" min="0" step="0.01" value={unit.market_rent} onChange={(e) => setUnit({ ...unit, market_rent: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setUnit(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {lease && (
        <form className="card" onSubmit={saveLease}>
          <h2>New lease: {lease.unit.property} {lease.unit.name}</h2>
          <div className="form-grid">
            <label>Tenant<select required value={lease.contact_id} onChange={(e) => setLease({ ...lease, contact_id: e.target.value })}>
              <option value="">Choose a contact</option>
              {data.contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
            <label>Rent a month<input required type="number" min="0.01" step="0.01" value={lease.rent} onChange={(e) => setLease({ ...lease, rent: e.target.value })} /></label>
            <label>Rent due on day<input required type="number" min="1" max="28" value={lease.due_day} onChange={(e) => setLease({ ...lease, due_day: e.target.value })} /></label>
            <label>Start<input required type="date" value={lease.start_date} onChange={(e) => setLease({ ...lease, start_date: e.target.value })} /></label>
            <label>End (optional)<input type="date" value={lease.end_date} onChange={(e) => setLease({ ...lease, end_date: e.target.value })} /></label>
            <label>Deposit asked for<input type="number" min="0" step="0.01" value={lease.deposit_required} onChange={(e) => setLease({ ...lease, deposit_required: e.target.value })} /></label>
          </div>
          <p className="muted small">Not in your contacts yet? Add them in CRM first. Record the deposit once it arrives.</p>
          <div className="form-actions"><button type="button" onClick={() => setLease(null)}>Cancel</button><button className="primary" disabled={busy}>Start lease</button></div>
        </form>
      )}

      {deposit && (
        <form className="card" onSubmit={saveDeposit}>
          <h2>Deposit for {deposit.lease.tenant}</h2>
          <p className="muted">Held now {money(deposit.lease.deposit_held)} of {money(deposit.lease.deposit_required)} asked for</p>
          <div className="form-grid">
            <label>What happened<select value={deposit.kind} onChange={(e) => setDeposit({ ...deposit, kind: e.target.value })}>
              <option value="receive">Received from the tenant</option>
              <option value="refund">Refunded to the tenant</option>
              <option value="keep">Kept (damage or unpaid rent)</option></select></label>
            <label>Amount<input required type="number" min="0.01" step="0.01" value={deposit.amount} onChange={(e) => setDeposit({ ...deposit, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={deposit.date} onChange={(e) => setDeposit({ ...deposit, date: e.target.value })} /></label>
            {deposit.kind !== 'keep' && <label>Bank account<select required value={deposit.cash} onChange={(e) => setDeposit({ ...deposit, cash: e.target.value })}>
              {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>}
            <label>Note<input maxLength={300} value={deposit.note} onChange={(e) => setDeposit({ ...deposit, note: e.target.value })} /></label>
          </div>
          <p className="muted small">{deposit.kind === 'receive' ? 'Posts: bank up, Tenant Deposits up.' : deposit.kind === 'refund' ? 'Posts: Tenant Deposits down, bank down.' : 'Posts: Tenant Deposits down, Other Income up.'}</p>
          <div className="form-actions"><button type="button" onClick={() => setDeposit(null)}>Cancel</button><button className="primary" disabled={busy}>Record</button></div>
        </form>
      )}

      {data.units.length === 0 ? (
        <EmptyState icon="company" title={rentals.length ? 'Add your first unit' : 'Add your first rental property'}
          line="Add a property, then its units. Start a lease on a unit to bill rent and hold a deposit." />
      ) : (
        <div className="card table-wrap">
          <div className={styles.listBar}>
            <label className={styles.search}><span className="sr-only">Search units</span>
              <input type="search" placeholder="Search property, unit or tenant" value={q} onChange={(e) => setQ(e.target.value)} />
            </label>
            <Segmented size="sm" label="Show units" value={show} onChange={setShow} options={[
              { value: 'all', label: `All ${data.units.length}` },
              { value: 'let', label: `Let ${letCount}` },
              { value: 'vacant', label: `Vacant ${data.units.length - letCount}` },
              { value: 'overdue', label: `Overdue ${late.length}` }
            ]} />
          </div>
          {shownUnits.length === 0 ? (
            <EmptyState compact icon="search" title="No units match" line="Try another search or filter."
              action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} />
          ) : (
          <table className={styles.collapse}>
            <thead><tr><th>Unit</th><th>Tenant</th><th className="num">Rent</th><th className={`num ${styles.lo}`}>Deposit held</th><th className={`num ${styles.lo}`}>Owed</th><th className="num">Overdue</th><th></th></tr></thead>
            <tbody>
              {shownUnits.map((u) => (
                <Fragment key={u.id}>
                  <tr>
                    <td><strong>{u.property} {u.name}</strong>{u.unit_type && <div className="muted small">{u.unit_type}</div>}</td>
                    <td>{u.lease ? <>{u.lease.tenant}<div className="muted small">Since {formatDate(u.lease.start_date)}{u.lease.end_date ? ` · ends ${formatDate(u.lease.end_date)}` : ''}</div></> : <span className="badge">Vacant</span>}</td>
                    <td className="num">{u.lease ? money(u.lease.rent) : u.market_rent ? <span className="muted">asking {money(u.market_rent)}</span> : '—'}</td>
                    <td className={`num ${styles.lo}`}>{u.lease ? <>{money(u.lease.deposit_held)}{Number(u.lease.deposit_held) < Number(u.lease.deposit_required) && <div className="muted small">of {money(u.lease.deposit_required)}</div>}</> : '—'}</td>
                    <td className={`num ${styles.lo}`}>{u.lease ? money(u.lease.balance) : '—'}</td>
                    <td className="num">{u.lease && Number(u.lease.arrears) > 0 ? <><strong>{money(u.lease.arrears)}</strong><div className="muted small">{u.lease.days_late} days late</div></> : '—'}</td>
                    <td className="num">
                      {u.lease ? (
                        <>
                          <button type="button" className="ghost small" onClick={() => showDetail(u.lease!.id)}>{open?.id === u.lease.id ? 'Hide' : 'History'}</button>
                          <button type="button" className="ghost small" onClick={() => setDeposit({ lease: u.lease!, kind: Number(u.lease!.deposit_held) > 0 ? 'refund' : 'receive', amount: '', date: today(), cash: data.cash_accounts[0]?.id || '', note: '' })}>Deposit</button>
                          <button type="button" className="ghost small" disabled={busy} onClick={() => copyLink(u.lease!)}>{u.lease.has_link ? 'Copy tenant link' : 'Tenant link'}</button>
                          <button type="button" className="ghost small" disabled={busy} onClick={() => endLease(u.lease!)}>End</button>
                        </>
                      ) : <button type="button" className="ghost small" onClick={() => setLease({ unit: u, contact_id: '', rent: u.market_rent ? String(u.market_rent) : '', due_day: '1', start_date: today(), end_date: '', deposit_required: '' })}>Start lease</button>}
                    </td>
                  </tr>
                  {open?.id === u.lease?.id && (
                    <tr><td colSpan={7}>
                      {!open?.detail ? <p className="muted">Loading…</p> : (
                        <div className="form-grid">
                          <div><strong>Rent invoices</strong>{open.detail.invoices.length === 0 ? <p className="muted small">None yet</p> : open.detail.invoices.map((i) => (
                            <div key={i.id} className="small">{i.number} · {formatDate(i.period).replace(/^\d+\s/, '')} · {money(i.amount)} {Number(i.open) > 0 ? <span className="badge">{money(i.open)} open</span> : <span className="muted">paid</span>}</div>))}</div>
                          <div><strong>Deposit</strong>{open.detail.deposits.length === 0 ? <p className="muted small">Nothing recorded</p> : open.detail.deposits.map((d, k) => (
                            <div key={k} className="small">{formatDate(d.date)} {DEPOSIT[d.kind]} {money(d.amount)}{d.note ? ` · ${d.note}` : ''}</div>))}</div>
                          <div><strong>Repair requests</strong>{open.detail.repairs.length === 0 ? <p className="muted small">None</p> : open.detail.repairs.map((r) => (
                            <div key={r.job_id} className="small"><a href={`/dashboard/field/jobs/${r.job_id}`}>Job {r.number}</a> · {r.title} · {r.status.replace('_', ' ')}</div>))}</div>
                        </div>
                      )}
                    </td></tr>
                  )}
                </Fragment>
              ))}
            </tbody>
          </table>
          )}
        </div>
      )}
    </div>
  );
}
