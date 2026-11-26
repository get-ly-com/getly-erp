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

// Member deposits for banks, co-ops and savings groups. Savings and fixed deposit products carry
// a yearly rate the institution sets. Money in or out above the approval limit waits for a
// second person (maker-checker). Interest accrues day by day and is credited in a separate,
// also checked, posting.

export default function Deposits() {
  return <AppShell><DepositsApp /></AppShell>;
}

type Option = { id: string; name: string };
type Product = { id: string; name: string; kind: 'savings' | 'fixed'; annual_rate: number; term_months: number | null; min_balance: number; active: boolean };
type Account = { id: string; number: number; member: string; product: string; kind: 'savings' | 'fixed'; annual_rate: number; opened_on: string;
  maturity_date: string | null; status: 'open' | 'closed'; balance: number; accrued_unposted: number; accrued_through: string | null };
type Pending = { id: string; kind: string; amount: number; txn_date: string; account: number; member: string; reference: string | null; made_by: string; maker: string; till: boolean };
type Run = { id: string; kind: 'accrual' | 'posting'; run_date: string; accounts: number; total: number; status: string; made_by: string; created_at: string };
type Data = { settings: { approval_limit: number; claim_approval_limit: number; day_basis: number }; is_manager: boolean; me: string;
  products: Product[]; accounts: Account[]; pending: Pending[]; runs: Run[]; cash_accounts: Option[]; contacts: Option[];
  ledger: { deposits: number; interest_payable: number } };
type Statement = { txns: { id: string; kind: string; amount: number; txn_date: string; status: string; reference: string | null; running: number | null }[];
  accruals: { from_date: string; to_date: string; rate: number; amount: number }[] };

const KIND: Record<string, string> = { savings: 'Savings', fixed: 'Fixed deposit' };

function DepositsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [settings, setSettings] = useState<null | { approval_limit: string; claim_approval_limit: string; day_basis: string }>(null);
  const [product, setProduct] = useState<null | { name: string; kind: string; annual_rate: string; term_months: string; min_balance: string }>(null);
  const [account, setAccount] = useState<null | { product_id: string; contact_id: string; opened_on: string }>(null);
  const [txn, setTxn] = useState<null | { account: Account; kind: 'deposit' | 'withdrawal'; amount: string; txn_date: string; cash_account_id: string; reference: string }>(null);
  const [interest, setInterest] = useState<null | { mode: 'accrue' | 'post'; date: string }>(null);
  const [open, setOpen] = useState<{ id: string; st: Statement | null } | null>(null);
  const [show, setShow] = useState<'open' | 'closed' | 'all'>('open');
  const [q, setQ] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc<Data>('accounting', 'deposits_overview')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);
  const act = (fn: () => Promise<void>) => run(async () => {
    try { setError(''); await fn(); await load(); if (open) setOpen({ id: open.id, st: await rpc<Statement>('accounting', 'deposit_statement', { p_account: open.id }) }); }
    catch (err: any) { setError(err.message); }
  });

  const saveSettings = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'save_fin_settings', { p_data: settings }); toast.success('Settings saved'); setSettings(null);
  }); };
  const saveProduct = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'save_deposit_product', { p_id: null, p_data: product }); toast.success('Deposit product added'); setProduct(null);
  }); };
  const saveAccount = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'open_deposit_account', { p_data: account }); toast.success('Account opened'); setAccount(null);
  }); };
  const saveTxn = async (e: FormEvent) => { e.preventDefault(); if (!txn) return;
    if (!(await confirmDialog(`Record a ${txn.kind} of ${money(Number(txn.amount))} on account ${txn.account.number}? This posts to your books unless it needs approval.`))) return;
    act(async () => {
      const r = await rpc<{ status: string }>('accounting', 'request_deposit_txn', { p_data: { account_id: txn.account.id, kind: txn.kind, amount: txn.amount,
        txn_date: txn.txn_date, cash_account_id: txn.cash_account_id, reference: txn.reference } });
      if (r.status === 'pending') toast.success('Waiting for approval', { detail: 'It is above your approval limit, so someone else must approve it' });
      else toast.success(txn.kind === 'deposit' ? 'Deposit posted' : 'Withdrawal posted');
      setTxn(null);
    });
  };
  const check = async (p: Pending, approve: boolean) => {
    if (!(await confirmDialog(`${approve ? 'Approve' : 'Reject'} the ${p.kind} of ${money(p.amount)} on account ${p.account}?`))) return;
    act(async () => { await rpc('accounting', 'check_deposit_txn', { p_txn: p.id, p_approve: approve, p_note: null }); toast.success(approve ? 'Approved and posted' : 'Rejected'); });
  };
  const saveInterest = async (e: FormEvent) => { e.preventDefault(); if (!interest) return;
    if (!(await confirmDialog(interest.mode === 'accrue' ? `Work out interest through ${formatDate(interest.date)} and post it to your books?` : 'Credit all accrued interest to member accounts?'))) return;
    act(async () => {
      if (interest.mode === 'accrue') {
        const r = await rpc<{ accounts: number; total: number }>('accounting', 'accrue_deposit_interest', { p_through: interest.date });
        toast.success(`Interest accrued: ${money(r.total)}`, { detail: `${r.accounts} accounts` });
      } else {
        const r = await rpc<{ status: string; total: number }>('accounting', 'post_deposit_interest', { p_date: interest.date });
        toast.success(r.status === 'pending' ? 'Interest credit waiting for approval' : `Interest credited: ${money(r.total)}`);
      }
      setInterest(null);
    });
  };
  const checkRun = async (r: Run, approve: boolean) => {
    if (!(await confirmDialog(`${approve ? 'Approve' : 'Reject'} crediting ${money(r.total)} of interest to ${r.accounts} accounts?`))) return;
    act(async () => { await rpc('accounting', 'check_interest_posting', { p_run: r.id, p_approve: approve }); toast.success(approve ? 'Interest credited' : 'Rejected'); });
  };
  const closeAccount = async (a: Account) => {
    if (!(await confirmDialog(`Close account ${a.number}?`))) return;
    act(async () => { await rpc('accounting', 'close_deposit_account', { p_account: a.id }); toast.success('Account closed'); });
  };
  const showStatement = async (id: string) => {
    if (open?.id === id) { setOpen(null); return; }
    setOpen({ id, st: null });
    try { setOpen({ id, st: await rpc<Statement>('accounting', 'deposit_statement', { p_account: id }) }); } catch (err: any) { setError(err.message); setOpen(null); }
  };

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Deposits didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={5} columns={6} />}</div>;

  const products = data.products.filter((p) => p.active);
  const cash = data.cash_accounts[0]?.id || '';
  const openAccts = data.accounts.filter((a) => a.status === 'open');
  const total = openAccts.reduce((n, a) => n + Number(a.balance), 0);
  const accrued = openAccts.reduce((n, a) => n + Number(a.accrued_unposted), 0);
  const pendingRuns = data.runs.filter((r) => r.kind === 'posting' && r.status === 'pending');
  const forMe = data.is_manager ? data.pending.filter((p) => p.made_by !== data.me).length + pendingRuns.filter((r) => r.made_by !== data.me).length : 0;
  const soon = new Date(Date.now() + 30 * 86400000).toISOString().slice(0, 10);
  const maturing = openAccts.filter((a) => a.maturity_date && a.maturity_date <= soon).length;
  const ledgerOff = Math.abs(total - Number(data.ledger.deposits)) >= 0.005;
  const needle = q.trim().toLowerCase();
  const shown = data.accounts.filter((a) => (show === 'all' || a.status === show)
    && (!needle || `${a.number} ${a.member} ${a.product}`.toLowerCase().includes(needle)));

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Deposits" line={`Member savings and fixed deposits. Money in or out above ${money(data.settings.approval_limit)} waits for a second person to approve it.`}>
        {data.is_manager && <button onClick={() => setSettings({ approval_limit: String(data.settings.approval_limit), claim_approval_limit: String(data.settings.claim_approval_limit), day_basis: String(data.settings.day_basis) })}>Settings</button>}
        {data.is_manager && <button onClick={() => setProduct({ name: '', kind: 'savings', annual_rate: '', term_months: '12', min_balance: '0' })}>Add product</button>}
        {data.is_manager && openAccts.length > 0 && <button onClick={() => setInterest({ mode: 'accrue', date: today() })}>Interest</button>}
        {products.length > 0 && <button className="primary" onClick={() => setAccount({ product_id: products[0].id, contact_id: '', opened_on: today() })}>Open account</button>}
      </PageHead>
      {error && <ErrorNotice message={error} onRetry={load} />}

      {(forMe > 0 || maturing > 0 || ledgerOff) && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {forMe > 0 && <li>{forMe} {forMe === 1 ? 'item waits' : 'items wait'} for your approval in the list below.</li>}
            {maturing > 0 && <li>{maturing} fixed {maturing === 1 ? 'deposit matures' : 'deposits mature'} within 30 days or {maturing === 1 ? 'has' : 'have'} matured.</li>}
            {ledgerOff && <li>Member balances ({money(total)}) don’t match the Member Deposits account ({money(data.ledger.deposits)}).</li>}
          </ul>
        </div>
      )}

      <div className="stats">
        <div className="card"><span className="muted small">Open accounts</span><strong>{openAccts.length}</strong></div>
        <div className="card"><span className="muted small">Member balances</span><strong>{money(total)}</strong>
          <span className="muted small">{Math.abs(total - Number(data.ledger.deposits)) < 0.005 ? 'Matches Member Deposits' : `Member Deposits shows ${money(data.ledger.deposits)}`}</span></div>
        <div className="card"><span className="muted small">Interest accrued, not yet credited</span><strong>{money(accrued)}</strong></div>
        <div className="card"><span className="muted small">Waiting for approval</span><strong>{data.pending.length + pendingRuns.length}</strong></div>
      </div>

      {settings && (
        <form className="card" onSubmit={saveSettings}>
          <h2>Limits and interest basis</h2>
          <p className="muted small">These are your own rules. Enter what your board or regulator requires.</p>
          <div className="form-grid">
            <label>Approval limit for deposits, withdrawals and interest credits<input type="number" min="0" step="0.01" value={settings.approval_limit} onChange={(e) => setSettings({ ...settings, approval_limit: e.target.value })} /></label>
            <label>Claim approval limit (insurance)<input type="number" min="0" step="0.01" value={settings.claim_approval_limit} onChange={(e) => setSettings({ ...settings, claim_approval_limit: e.target.value })} /></label>
            <label>Days in the interest year<select value={settings.day_basis} onChange={(e) => setSettings({ ...settings, day_basis: e.target.value })}>
              <option value="365">365</option><option value="360">360</option></select></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setSettings(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {product && (
        <form className="card" onSubmit={saveProduct}>
          <h2>Add a deposit product</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="Ordinary savings" value={product.name} onChange={(e) => setProduct({ ...product, name: e.target.value })} /></label>
            <label>Type<select value={product.kind} onChange={(e) => setProduct({ ...product, kind: e.target.value })}>
              <option value="savings">Savings (money in and out any time)</option><option value="fixed">Fixed deposit (one placement, paid out at maturity)</option></select></label>
            <label>Interest you pay (% a year)<input required type="number" min="0" max="100" step="0.01" value={product.annual_rate} onChange={(e) => setProduct({ ...product, annual_rate: e.target.value })} /></label>
            {product.kind === 'fixed'
              ? <label>Term (months)<input required type="number" min="1" max="600" value={product.term_months} onChange={(e) => setProduct({ ...product, term_months: e.target.value })} /></label>
              : <label>Minimum balance to keep<input type="number" min="0" step="0.01" value={product.min_balance} onChange={(e) => setProduct({ ...product, min_balance: e.target.value })} /></label>}
          </div>
          <div className="form-actions"><button type="button" onClick={() => setProduct(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {account && (
        <form className="card" onSubmit={saveAccount}>
          <h2>Open a deposit account</h2>
          <div className="form-grid">
            <label>Product<select value={account.product_id} onChange={(e) => setAccount({ ...account, product_id: e.target.value })}>
              {products.map((p) => <option key={p.id} value={p.id}>{p.name} ({KIND[p.kind]}, {Number(p.annual_rate)}%)</option>)}</select></label>
            <label>Member<select required value={account.contact_id} onChange={(e) => setAccount({ ...account, contact_id: e.target.value })}>
              <option value="">Choose a contact</option>{data.contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
            <label>Opened on<input required type="date" max={today()} value={account.opened_on} onChange={(e) => setAccount({ ...account, opened_on: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setAccount(null)}>Cancel</button><button className="primary" disabled={busy}>Open account</button></div>
        </form>
      )}

      {txn && (
        <form className="card" onSubmit={saveTxn}>
          <h2>{txn.kind === 'deposit' ? 'Deposit into' : 'Withdraw from'} account {txn.account.number} ({txn.account.member})</h2>
          <p className="muted">Balance {money(txn.account.balance)}{txn.account.maturity_date ? ` · matures ${formatDate(txn.account.maturity_date)}` : ''}</p>
          <div className="form-grid">
            <label>Amount<input required type="number" min="0.01" step="0.01" value={txn.amount} onChange={(e) => setTxn({ ...txn, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={txn.txn_date} onChange={(e) => setTxn({ ...txn, txn_date: e.target.value })} /></label>
            <label>{txn.kind === 'deposit' ? 'Into' : 'From'} cash or bank account<select required value={txn.cash_account_id} onChange={(e) => setTxn({ ...txn, cash_account_id: e.target.value })}>
              {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
            <label>Reference<input maxLength={120} value={txn.reference} onChange={(e) => setTxn({ ...txn, reference: e.target.value })} /></label>
          </div>
          <p className="muted small">Cash at a counter? Use the Teller page so it counts in the till.</p>
          <div className="form-actions"><button type="button" onClick={() => setTxn(null)}>Cancel</button><button className="primary" disabled={busy}>Record</button></div>
        </form>
      )}

      {interest && (
        <form className="card" onSubmit={saveInterest}>
          <h2>Interest</h2>
          <div className="form-grid">
            <label>Step<select value={interest.mode} onChange={(e) => setInterest({ ...interest, mode: e.target.value as 'accrue' | 'post' })}>
              <option value="accrue">Accrue: work out interest day by day through a date</option>
              <option value="post">Credit: add accrued interest to member balances</option></select></label>
            <label>{interest.mode === 'accrue' ? 'Through' : 'Credit date'}<input required type="date" max={today()} value={interest.date} onChange={(e) => setInterest({ ...interest, date: e.target.value })} /></label>
          </div>
          <p className="muted small">Accrual posts Interest on Deposits against Deposit Interest Payable. Crediting moves it into Member Deposits; above your approval limit it needs a second person.</p>
          <div className="form-actions"><button type="button" onClick={() => setInterest(null)}>Cancel</button><button className="primary" disabled={busy}>{interest.mode === 'accrue' ? 'Accrue' : 'Credit interest'}</button></div>
        </form>
      )}

      {(data.pending.length > 0 || pendingRuns.length > 0) && (
        <div className="card table-wrap">
          <strong>Waiting for approval</strong>
          <table>
            <thead><tr><th>What</th><th>Account</th><th className="num">Amount</th><th>Entered by</th><th></th></tr></thead>
            <tbody>
              {data.pending.map((p) => (
                <tr key={p.id}>
                  <td>{p.kind === 'deposit' ? 'Deposit' : 'Withdrawal'} · {formatDate(p.txn_date)}{p.till ? ' · till' : ''}{p.reference ? <div className="muted small">{p.reference}</div> : null}</td>
                  <td>{p.account} · {p.member}</td><td className="num">{money(p.amount)}</td><td>{p.maker}</td>
                  <td className="num">{data.is_manager && p.made_by !== data.me ? <>
                    <button type="button" className="ghost small" onClick={() => check(p, true)}>Approve</button>
                    <button type="button" className="ghost small" onClick={() => check(p, false)}>Reject</button></> : <span className="muted small">Needs someone else</span>}</td>
                </tr>
              ))}
              {pendingRuns.map((r) => (
                <tr key={r.id}>
                  <td>Interest credit · {formatDate(r.run_date)}</td><td>{r.accounts} accounts</td><td className="num">{money(r.total)}</td><td>—</td>
                  <td className="num">{data.is_manager && r.made_by !== data.me ? <>
                    <button type="button" className="ghost small" onClick={() => checkRun(r, true)}>Approve</button>
                    <button type="button" className="ghost small" onClick={() => checkRun(r, false)}>Reject</button></> : <span className="muted small">Needs someone else</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {data.products.length > 0 && (
        <div className="card">
          <strong>Products</strong>
          {data.products.map((p) => <div key={p.id} className="small">{p.name} · {KIND[p.kind]} · {Number(p.annual_rate)}% a year{p.kind === 'fixed' ? ` · ${p.term_months} months` : Number(p.min_balance) > 0 ? ` · keep at least ${money(p.min_balance)}` : ''}{p.active ? '' : ' · retired'}</div>)}
        </div>
      )}

      {data.accounts.length === 0 ? (
        <EmptyState icon="bank" title={products.length ? 'No deposit accounts yet' : 'Add a deposit product first'} line="A product sets the type (savings or fixed deposit) and the yearly rate you pay. Then open an account for a member from your contacts." />
      ) : (
        <div className="card table-wrap">
          <div className={styles.listBar}>
            <label className={styles.search}><span className="sr-only">Search deposit accounts</span>
              <input type="search" placeholder="Search number, member or product" value={q} onChange={(e) => setQ(e.target.value)} />
            </label>
            <Segmented size="sm" label="Account status" value={show} onChange={setShow} options={[
              { value: 'open', label: `Open ${openAccts.length}` },
              { value: 'closed', label: `Closed ${data.accounts.length - openAccts.length}` },
              { value: 'all', label: `All ${data.accounts.length}` }
            ]} />
          </div>
          {shown.length === 0 ? (
            <EmptyState compact icon="search" title="No accounts match" line="Try another search or status."
              action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} />
          ) : (
          <table className={styles.collapse}>
            <thead><tr><th>Account</th><th>Member</th><th className="num">Balance</th><th className={`num ${styles.lo}`}>Interest accrued</th><th className={styles.lo}>Matures</th><th></th></tr></thead>
            <tbody>
              {shown.map((a) => (
                <Fragment key={a.id}>
                  <tr className={a.status === 'closed' ? 'muted' : ''}>
                    <td><strong>{a.number}</strong> <span className="muted small">{a.product}</span><div className="muted small">{KIND[a.kind]} · {Number(a.annual_rate)}%{a.accrued_through ? ` · accrued to ${formatDate(a.accrued_through)}` : ''}</div></td>
                    <td>{a.member}</td>
                    <td className="num">{money(a.balance)}</td>
                    <td className={`num ${styles.lo}`}>{Number(a.accrued_unposted) > 0 ? money(a.accrued_unposted) : '—'}</td>
                    <td className={styles.lo}>{a.status === 'closed' ? 'Closed' : a.maturity_date ? formatDate(a.maturity_date) : '—'}</td>
                    <td className="num">
                      <button type="button" className="ghost small" onClick={() => showStatement(a.id)}>{open?.id === a.id ? 'Hide' : 'Statement'}</button>
                      {a.status === 'open' && <>
                        <button type="button" className="ghost small" onClick={() => setTxn({ account: a, kind: 'deposit', amount: '', txn_date: today(), cash_account_id: cash, reference: '' })}>Deposit</button>
                        <button type="button" className="ghost small" onClick={() => setTxn({ account: a, kind: 'withdrawal', amount: a.kind === 'fixed' ? String(a.balance) : '', txn_date: today(), cash_account_id: cash, reference: '' })}>Withdraw</button>
                        {data.is_manager && Number(a.balance) === 0 && Number(a.accrued_unposted) === 0 && <button type="button" className="ghost small" onClick={() => closeAccount(a)}>Close</button>}
                      </>}
                    </td>
                  </tr>
                  {open?.id === a.id && (
                    <tr><td colSpan={6}>
                      {!open.st ? <p className="muted">Loading…</p> : open.st.txns.length === 0 ? <p className="muted">No movements yet.</p> : (
                        <div className="table-wrap">
                          <table>
                            <thead><tr><th>Date</th><th>What</th><th className="num">Amount</th><th className="num">Balance</th></tr></thead>
                            <tbody>
                              {open.st.txns.map((t) => (
                                <tr key={t.id} className={t.status !== 'posted' ? 'muted' : ''}>
                                  <td>{formatDate(t.txn_date)}</td>
                                  <td>{t.kind === 'deposit' ? 'Deposit' : t.kind === 'withdrawal' ? 'Withdrawal' : 'Interest'}{t.status !== 'posted' ? <span className="badge"> {t.status === 'pending' ? 'Waiting' : 'Rejected'}</span> : null}{t.reference ? <span className="muted small"> {t.reference}</span> : null}</td>
                                  <td className="num">{t.kind === 'withdrawal' ? '-' : ''}{money(t.amount)}</td>
                                  <td className="num">{t.running == null ? '—' : money(t.running)}</td>
                                </tr>
                              ))}
                            </tbody>
                          </table>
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
