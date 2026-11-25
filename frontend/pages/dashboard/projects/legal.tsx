import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import ps from '@/styles/projects.module.css';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Legal practice: client trust money per matter, conflict checks before a new matter, and court dates.
// Matters are projects; parties are CRM contacts.
export default function Legal() {
  return <AppShell><LegalApp /></AppShell>;
}

type Tab = 'trust' | 'conflicts' | 'court';
const num = (v: any) => Number(v || 0);

function LegalApp() {
  const router = useRouter();
  const [tab, setTabState] = useState<Tab>('trust');
  const setTab = (next: Tab) => {
    setTabState(next);
    router.replace({ pathname: router.pathname, query: next === 'trust' ? {} : { tab: next } }, undefined, { shallow: true });
  };
  const [matters, setMatters] = useState<any[] | null>(null);
  const [contacts, setContacts] = useState<any[]>([]);

  useEffect(() => {
    const q = router.query.tab;
    if (q === 'trust' || q === 'conflicts' || q === 'court') setTabState(q);
  }, [router.query.tab]);

  useEffect(() => {
    rpc<any[]>('projects', 'list_projects').then((d) => setMatters([...(d || [])].sort((a, b) => String(a.name).localeCompare(String(b.name))))).catch(() => setMatters([]));
    rows('crm', 'contacts', (q) => q.select('id,name').order('name').limit(1000)).then(setContacts).catch(() => setContacts([]));
  }, []);

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Legal</h1>
          <p className="muted">Client trust money, conflict checks and court dates for each matter.</p>
        </div>
      </div>
      <Segmented label="Legal section" value={tab} onChange={setTab}
        options={[{ value: 'trust', label: 'Client trust' }, { value: 'conflicts', label: 'Conflict check' }, { value: 'court', label: 'Court dates' }]} />
      {!matters ? <SkeletonTable rows={4} columns={5} /> : (
        <>
          {tab === 'trust' && <TrustTab matters={matters} contacts={contacts} />}
          {tab === 'conflicts' && <ConflictTab matters={matters} />}
          {tab === 'court' && <CourtTab matters={matters} />}
        </>
      )}
    </div>
  );
}

// ---------- Client trust ----------

function TrustTab({ matters, contacts }: { matters: any[]; contacts: any[] }) {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [moving, setMoving] = useState<'deposit' | 'withdrawal' | null>(null);
  const [ledgerFor, setLedgerFor] = useState<any>(null);
  const [reconciling, setReconciling] = useState<any>(null);

  const load = async () => {
    try { setData(await rpc('projects', 'trust_overview')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={4} columns={4} />;
  const accounts: any[] = data.accounts;
  const unbalanced = accounts.filter((a) => a.last_reconciled && !a.last_reconciled.balanced);
  const stale = accounts.filter((a) => !a.last_reconciled || (Date.now() - Date.parse(a.last_reconciled.date)) > 31 * 86400000);
  const negative = (data.matters || []).filter((m: any) => num(m.balance) < 0);
  const heldTotal = accounts.reduce((sum, a) => sum + num(a.balance), 0);
  const notes = [
    ...(unbalanced.length ? [`${unbalanced.length} account${unbalanced.length === 1 ? ' is' : 's are'} out of balance`] : []),
    ...(negative.length ? [`${negative.length} client ledger${negative.length === 1 ? ' is' : 's are'} below zero`] : []),
    ...(stale.length ? [`${stale.length} account${stale.length === 1 ? ' has' : 's have'} not been reconciled this month`] : [])
  ];

  return (
    <div className="stack">
      {accounts.length > 0 && (
        <p className={ps.headline}>
          {accounts.length === 1 ? <span className="num">{money(heldTotal, accounts[0].currency)}</span> : <span className="num">{money(heldTotal)}</span>} held in trust for {(data.matters || []).length} matter{(data.matters || []).length === 1 ? '' : 's'}.
        </p>
      )}
      {notes.length > 0 ? (
        <p className={`${ps.callout} ${unbalanced.length || negative.length ? ps.calloutDanger : ''}`} role="status"><b>Needs attention:</b> {notes.join('; ')}.</p>
      ) : accounts.length > 0 && <p className={`${ps.callout} ${ps.calloutGood}`} role="status">Every trust account is reconciled and balanced.</p>}
      {data.can_move && (
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end', flexWrap: 'wrap' }}>
          <button type="button" onClick={() => setAdding(true)}>Add trust bank account</button>
          {accounts.length > 0 && <button type="button" onClick={() => setMoving('withdrawal')}>Pay out of trust</button>}
          {accounts.length > 0 && <button type="button" className="primary" onClick={() => setMoving('deposit')}>Receive into trust</button>}
        </div>
      )}
      {accounts.length === 0 ? (
        <div className="card"><EmptyState icon="bank" title="No trust bank account yet" line="Client money is kept in its own bank account, apart from the firm's money. Add that account to start a ledger for each matter."
          action={data.can_move ? { label: 'Add trust bank account', onClick: () => setAdding(true) } : undefined} /></div>
      ) : (
        <>
          <div className="card table-wrap">
            <table>
              <thead><tr><th scope="col">Trust bank account</th><th scope="col" className={ps.hideSm}>Bank</th><th scope="col" className="num">Held for clients</th><th scope="col">Last reconciled</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {accounts.map((a) => (
                  <tr key={a.id}>
                    <td><strong>{a.name}</strong>{a.account_last4 && <span className="muted"> ····{a.account_last4}</span>}</td>
                    <td className={ps.hideSm}>{a.bank_name || '—'}</td>
                    <td className="num">{money(a.balance, a.currency)}</td>
                    <td>{a.last_reconciled ? <>{formatDate(a.last_reconciled.date)} <span className={`badge ${a.last_reconciled.balanced ? 'success' : 'danger'}`}>{a.last_reconciled.balanced ? 'Balanced' : 'Out of balance'}</span></> : <span className="muted">Never</span>}</td>
                    <td className="num"><button type="button" className="link" onClick={() => setReconciling(a)} aria-label={`Reconcile ${a.name}`}>Reconcile</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <h2 style={{ margin: 0 }}>Client ledgers</h2>
          {data.matters.length === 0 ? (
            <div className="card"><EmptyState icon="projects" title="No client money held yet" line="Receive a retainer into trust and the matter's ledger starts here." compact /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th scope="col">Matter</th><th scope="col" className={ps.hideSm}>Trust account</th><th scope="col" className="num">Balance</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {data.matters.map((m: any) => {
                    const acc = accounts.find((a) => a.id === m.trust_account_id);
                    return (
                      <tr key={`${m.project_id}-${m.trust_account_id}`}>
                        <td>{m.number} {m.name}</td>
                        <td className={ps.hideSm}>{acc?.name}</td>
                        <td className={`num ${num(m.balance) < 0 ? ps.late : ''}`}>{money(m.balance, acc?.currency)}{num(m.balance) < 0 ? ' below zero' : ''}</td>
                        <td className="num"><button type="button" className="link" onClick={() => setLedgerFor(m)} aria-label={`Ledger for ${m.name}`}>Ledger</button></td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
      {!data.can_move && <p className="muted" style={{ margin: 0 }}>Only an owner or admin can receive or pay out client trust money.</p>}
      {adding && <TrustAccountForm onClose={() => setAdding(false)} onSaved={load} />}
      {moving && <TrustMoveForm kind={moving} accounts={accounts} matters={matters} contacts={contacts} balances={data.matters} onClose={() => setMoving(null)} onSaved={load} />}
      {ledgerFor && <TrustLedger matter={ledgerFor} onClose={() => setLedgerFor(null)} />}
      {reconciling && <Reconcile account={reconciling} canSave={data.can_move} onClose={() => setReconciling(null)} onSaved={load} />}
    </div>
  );
}

function TrustAccountForm({ onClose, onSaved }: { onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ name: 'Client trust account', bank: '', last4: '', currency: 'USD' });
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'trust_account_save', { p_name: form.name, p_bank_name: form.bank, p_last4: form.last4, p_currency: form.currency });
        toast.success('Trust account added');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title="Add trust bank account" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>Name<input value={form.name} onChange={set('name')} required maxLength={120} /></label>
        <div className="form-grid">
          <label>Bank<input value={form.bank} onChange={set('bank')} maxLength={120} /></label>
          <label>Last 4 digits<input value={form.last4} onChange={set('last4')} inputMode="numeric" pattern="[0-9]{0,4}" maxLength={4} /></label>
        </div>
        <label>Currency<input value={form.currency} onChange={set('currency')} maxLength={3} required /></label>
        <p className="muted" style={{ margin: 0 }}>This must be a separate bank account that holds only client money.</p>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add'}</button>
        </div>
      </form>
    </Modal>
  );
}

function TrustMoveForm({ kind, accounts, matters, contacts, balances, onClose, onSaved }: { kind: 'deposit' | 'withdrawal'; accounts: any[]; matters: any[]; contacts: any[]; balances: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ account: accounts[0]?.id || '', matter: '', contact: '', amount: '', date: today(), reference: '', memo: '' });
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const held = num(balances.find((b) => b.project_id === form.matter && b.trust_account_id === form.account)?.balance);
  const currency = accounts.find((a) => a.id === form.account)?.currency;
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const amount = Number(form.amount);
    const matter = matters.find((m) => m.id === form.matter);
    const verb = kind === 'deposit' ? 'Receive' : 'Pay out';
    if (!(await confirmDialog(`${verb} ${money(amount, currency)} ${kind === 'deposit' ? 'into' : 'from'} trust for ${matter?.name}? Trust entries are permanent; a mistake is fixed with an opposite entry.`))) return;
    run(async () => {
      try {
        await rpc('projects', 'trust_record', {
          p_account: form.account, p_project: form.matter, p_kind: kind, p_amount: amount, p_date: form.date,
          p_contact: form.contact || null, p_reference: form.reference, p_memo: form.memo
        });
        toast.success(kind === 'deposit' ? 'Money received into trust' : 'Payment out of trust recorded');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={kind === 'deposit' ? 'Receive into trust' : 'Pay out of trust'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Trust account<select value={form.account} onChange={set('account')} required>{accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
          <label>Matter<select value={form.matter} onChange={set('matter')} required><option value="">Choose a matter</option>{matters.map((m) => <option key={m.id} value={m.id}>{m.number} {m.name}</option>)}</select></label>
        </div>
        <div className="form-grid">
          <label>Amount<input type="number" min="0.01" step="0.01" value={form.amount} onChange={set('amount')} required /></label>
          <label>Date<input type="date" value={form.date} onChange={set('date')} required /></label>
        </div>
        <label>{kind === 'deposit' ? 'Received from' : 'Paid to'}<select value={form.contact} onChange={set('contact')}><option value="">Not linked to a contact</option>{contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
        <div className="form-grid">
          <label>Reference<input value={form.reference} onChange={set('reference')} maxLength={120} placeholder="Cheque or transfer number" /></label>
          <label>Note<input value={form.memo} onChange={set('memo')} maxLength={500} /></label>
        </div>
        {form.matter && <p className="muted" style={{ margin: 0 }}>This matter holds {money(held, currency)} in this account.{kind === 'withdrawal' && ' You cannot pay out more than that.'}</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || (kind === 'withdrawal' && Number(form.amount) > held)} aria-busy={busy || undefined}>{busy ? 'Saving…' : kind === 'deposit' ? 'Receive' : 'Pay out'}</button>
        </div>
      </form>
    </Modal>
  );
}

function TrustLedger({ matter, onClose }: { matter: any; onClose: () => void }) {
  const [list, setList] = useState<any[] | null>(null);
  useEffect(() => { rpc('projects', 'trust_ledger', { p_project: matter.project_id }).then(setList).catch((err) => { toast.error(err.message); setList([]); }); }, [matter.project_id]);
  return (
    <Modal title={`Trust ledger: ${matter.name}`} onClose={onClose}>
      {!list ? <SkeletonTable rows={3} columns={5} /> : list.length === 0 ? <p className="muted">No entries.</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th scope="col">Date</th><th scope="col">Account</th><th scope="col">Detail</th><th scope="col" className="num">In</th><th scope="col" className="num">Out</th><th scope="col" className="num">Balance</th></tr></thead>
            <tbody>
              {list.map((e) => (
                <tr key={e.id}>
                  <td>{formatDate(e.entry_date)}</td>
                  <td>{e.account}</td>
                  <td>{[e.contact, e.reference, e.memo].filter(Boolean).join(' · ') || '—'}</td>
                  <td className="num">{e.kind === 'deposit' ? money(e.amount) : ''}</td>
                  <td className="num">{e.kind === 'withdrawal' ? money(e.amount) : ''}</td>
                  <td className="num">{money(e.running)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Modal>
  );
}

function Reconcile({ account, canSave, onClose, onSaved }: { account: any; canSave: boolean; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ date: today(), bank: '', notes: '' });
  const [report, setReport] = useState<any>(null);
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const check = (save: boolean) => run(async () => {
    try {
      const r = await rpc('projects', 'trust_reconcile', { p_account: account.id, p_statement_date: form.date, p_bank_balance: Number(form.bank), p_save: save, p_notes: form.notes });
      setReport(r);
      if (save) { toast.success('Reconciliation saved'); await onSaved(); }
    } catch (err: any) { toast.error(err.message); }
  });
  const c = account.currency;
  return (
    <Modal title={`Three-way reconciliation: ${account.name}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); check(false); }}>
        <div className="form-grid">
          <label>Bank statement date<input type="date" value={form.date} onChange={set('date')} required /></label>
          <label>Balance on the statement<input type="number" step="0.01" value={form.bank} onChange={set('bank')} required /></label>
        </div>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Checking…' : 'Check'}</button>
        </div>
      </form>
      {report && (
        <div className="stack" style={{ marginTop: 12 }}>
          <div className="table-wrap">
            <table>
              <tbody>
                <tr><td>1. Bank statement</td><td className="num">{money(report.bank_balance, c)}</td></tr>
                <tr><td>2. Trust account ledger</td><td className="num">{money(report.ledger_balance, c)}</td></tr>
                <tr><td>3. Total of client ledgers</td><td className="num">{money(report.client_total, c)}</td></tr>
                <tr><td>Bank less ledger</td><td className={`num ${num(report.bank_vs_ledger) ? 'error' : ''}`}>{money(report.bank_vs_ledger, c)}</td></tr>
                <tr><td>Ledger less clients</td><td className={`num ${num(report.ledger_vs_clients) ? 'error' : ''}`}>{money(report.ledger_vs_clients, c)}</td></tr>
              </tbody>
            </table>
          </div>
          <p style={{ margin: 0 }}><span className={`badge ${report.balanced ? 'success' : 'danger'}`}>{report.balanced ? 'All three agree' : 'Out of balance'}</span>{report.negative_clients > 0 && <span className="error"> {report.negative_clients} client ledger(s) below zero.</span>}</p>
          {!report.balanced && num(report.bank_vs_ledger) !== 0 && <p className="muted" style={{ margin: 0 }}>Look for deposits or payments on the statement that are not recorded here yet, or the other way round.</p>}
          {report.clients.length > 0 && (
            <details><summary>Client balances on {formatDate(report.statement_date)}</summary>
              <ul>{report.clients.map((m: any) => <li key={m.project_id}>{m.number} {m.name}: {money(m.balance, c)}</li>)}</ul>
            </details>
          )}
          {canSave && (
            <div className="stack">
              <label>Note<input value={form.notes} onChange={set('notes')} maxLength={500} /></label>
              <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button className="primary" disabled={busy} onClick={() => check(true)}>Save this reconciliation</button></div>
            </div>
          )}
          {report.history.length > 0 && (
            <details><summary>Past reconciliations</summary>
              <ul>{report.history.map((h: any) => <li key={h.created_at}>{formatDate(h.statement_date)}: bank {money(h.bank_balance, c)}, ledger {money(h.ledger_balance, c)}, clients {money(h.client_total, c)} {h.balanced ? '(balanced)' : '(out of balance)'}</li>)}</ul>
            </details>
          )}
        </div>
      )}
    </Modal>
  );
}

// ---------- Conflict check ----------

function ConflictTab({ matters }: { matters: any[] }) {
  const [text, setText] = useState('');
  const [result, setResult] = useState<any>(null);
  const [history, setHistory] = useState<any[] | null>(null);
  const [decision, setDecision] = useState({ notes: '', matter: '' });
  const { busy, run } = useSubmit();

  const [q, setQ] = useState('');
  const [show, setShow] = useState<'all' | 'pending' | 'conflict'>('all');
  const loadHistory = () => rpc('projects', 'conflict_checks_list').then(setHistory).catch(() => setHistory([]));
  const pending = (history || []).filter((h) => h.decision === 'pending');
  const shownHistory = (history || [])
    .filter((h) => show === 'all' || h.decision === show)
    .filter((h) => !q.trim() || `${h.parties.join(' ')} ${h.matter || ''}`.toLowerCase().includes(q.trim().toLowerCase()));
  useEffect(() => { loadHistory(); }, []);

  const search = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const parties = text.split(/[\n,;]/).map((s) => s.trim()).filter(Boolean);
        setResult(await rpc('projects', 'conflict_check_run', { p_parties: parties }));
        setDecision({ notes: '', matter: '' });
        loadHistory();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  const decide = (value: 'cleared' | 'conflict') => run(async () => {
    try {
      await rpc('projects', 'conflict_check_decide', { p_check: result.id, p_decision: value, p_notes: decision.notes, p_project: decision.matter || null });
      toast.success(value === 'cleared' ? 'Marked as cleared' : 'Marked as a conflict');
      setResult(null);
      setText('');
      loadHistory();
    } catch (err: any) { toast.error(err.message); }
  });

  return (
    <div className="stack">
      <form className="card stack" onSubmit={search}>
        <label>Parties to check<textarea rows={3} value={text} onChange={(e) => setText(e.target.value)} placeholder="One name per line: the client, the other side, related companies" required /></label>
        <p className="muted" style={{ margin: 0 }}>Searches every contact, every matter and every trust entry. Each check is saved with who ran it and when.</p>
        <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Checking…' : 'Run conflict check'}</button></div>
      </form>
      {result && (
        <div className="card stack" aria-live="polite">
          <h2 style={{ margin: 0 }}>{result.matches.length === 0 ? 'No matches found' : `${result.matches.length} possible match${result.matches.length === 1 ? '' : 'es'}`}</h2>
          {result.matches.length > 0 && (
            <div className="table-wrap">
              <table>
                <thead><tr><th scope="col">Searched for</th><th scope="col">Found</th><th scope="col">Where</th><th scope="col" className={ps.hideSm}>Detail</th></tr></thead>
                <tbody>{result.matches.map((m: any) => <tr key={`${m.kind}-${m.id}`}><td>{m.party}</td><td><strong>{m.name}</strong></td><td>{m.kind === 'contact' ? 'Contact' : m.kind === 'matter' ? 'Matter' : 'Trust entry'}</td><td className={ps.hideSm}>{m.detail || '—'}</td></tr>)}</tbody>
              </table>
            </div>
          )}
          <div className="form-grid">
            <label>Matter this check is for<select value={decision.matter} onChange={(e) => setDecision({ ...decision, matter: e.target.value })}><option value="">Not opened yet</option>{matters.map((m) => <option key={m.id} value={m.id}>{m.number} {m.name}</option>)}</select></label>
            <label>Reason<input value={decision.notes} onChange={(e) => setDecision({ ...decision, notes: e.target.value })} maxLength={500} placeholder="Why it is clear, or what the conflict is" /></label>
          </div>
          <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
            <button type="button" className="danger" disabled={busy} onClick={() => decide('conflict')}>Conflict, do not act</button>
            <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={() => decide('cleared')}>{busy ? 'Saving…' : 'Cleared to open'}</button>
          </div>
        </div>
      )}
      <h2 style={{ margin: 0 }}>Check log</h2>
      {pending.length > 0 && <p className={ps.callout} role="status"><b>{pending.length} check{pending.length === 1 ? ' has' : 's have'} no decision.</b> Record cleared or conflict so the file shows why a matter was opened.</p>}
      {history && history.length > 0 && (
        <div className={ps.toolbar}>
          <input type="search" aria-label="Search check log" placeholder="Search parties or matter" value={q} onChange={(e) => setQ(e.target.value)} />
          <Segmented label="Show checks" size="sm" value={show} onChange={setShow}
            options={[{ value: 'all', label: `All ${history.length}` }, { value: 'pending', label: `Not decided ${pending.length}` }, { value: 'conflict', label: `Conflicts ${history.filter((h) => h.decision === 'conflict').length}` }]} />
          {(show !== 'all' || q) && <button type="button" className="small ghost always" onClick={() => { setShow('all'); setQ(''); }}>Clear filters</button>}
        </div>
      )}
      {!history ? <SkeletonTable rows={3} columns={4} /> : history.length === 0 ? <div className="card"><EmptyState compact icon="search" title="No checks run yet" line="Run one above before opening a new matter." /></div> : shownHistory.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No checks match" action={{ label: 'Clear filters', onClick: () => { setShow('all'); setQ(''); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th scope="col">When</th><th scope="col">Parties</th><th scope="col" className={`num ${ps.hideSm}`}>Matches</th><th scope="col">Decision</th><th scope="col" className={ps.hideSm}>Matter</th></tr></thead>
            <tbody>{shownHistory.map((h) => (
              <tr key={h.id}>
                <td>{formatDate(h.created_at)}</td>
                <td className="wrap">{h.parties.join(', ')}</td>
                <td className={`num ${ps.hideSm}`}>{h.match_count}</td>
                <td><span className={`badge ${h.decision === 'cleared' ? 'success' : h.decision === 'conflict' ? 'danger' : ''}`}>{h.decision === 'pending' ? 'Not decided' : h.decision === 'cleared' ? 'Cleared' : 'Conflict'}</span>{h.decision_notes && <span className="muted"> {h.decision_notes}</span>}</td>
                <td className={ps.hideSm}>{h.matter || '—'}</td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}
    </div>
  );
}

// ---------- Court dates ----------

const STATUS: Record<string, string> = { scheduled: 'Scheduled', held: 'Held', adjourned: 'Adjourned', cancelled: 'Cancelled' };

function CourtTab({ matters }: { matters: any[] }) {
  const [list, setList] = useState<any[] | null>(null);
  const [editing, setEditing] = useState<any>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [show, setShow] = useState<'upcoming' | 'soon' | 'all'>('upcoming');
  const load = () => rpc('projects', 'court_dates_list').then((d: any) => { setList(d); setError(''); }).catch((err) => { toast.error(err.message); setError(err.message); setList([]); });
  useEffect(() => { load(); }, []);
  const soon = (list || []).filter((d) => d.due_soon);
  const upcoming = (list || []).filter((d) => d.status === 'scheduled' && Date.parse(d.starts_at) >= Date.now() - 86400000);
  const shown = (show === 'all' ? list || [] : show === 'soon' ? soon : upcoming)
    .filter((d) => !q.trim() || `${d.title} ${d.matter} ${d.number} ${d.court || ''} ${d.judge || ''}`.toLowerCase().includes(q.trim().toLowerCase()));
  const clear = () => { setShow('all'); setQ(''); };

  return (
    <div className="stack">
      <div style={{ display: 'flex', justifyContent: 'flex-end' }}>
        <button type="button" className="primary" disabled={matters.length === 0} onClick={() => setEditing({ remind_days: 3, status: 'scheduled' })}>Add hearing</button>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {list && list.length > 0 && <p className={ps.headline}>{upcoming.length} hearing{upcoming.length === 1 ? '' : 's'} scheduled{upcoming[0] ? `; next on ${new Date(upcoming.slice().sort((a, b) => Date.parse(a.starts_at) - Date.parse(b.starts_at))[0].starts_at).toLocaleDateString([], { dateStyle: 'medium' })}` : ''}.</p>}
      {soon.length > 0 && <p className={ps.callout} role="status"><b>Coming up soon:</b> {soon.map((d) => `${d.title} (${d.matter}) on ${new Date(d.starts_at).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' })}`).join('; ')}</p>}
      {list && list.length > 0 && (
        <div className={ps.toolbar}>
          <input type="search" aria-label="Search hearings" placeholder="Search matter, hearing, court or judge" value={q} onChange={(e) => setQ(e.target.value)} />
          <Segmented label="Show hearings" size="sm" value={show} onChange={setShow}
            options={[{ value: 'upcoming', label: `Upcoming ${upcoming.length}` }, { value: 'soon', label: `Soon ${soon.length}` }, { value: 'all', label: `All ${list.length}` }]} />
          {(show !== 'upcoming' || q) && <button type="button" className="small ghost always" onClick={() => { setShow('upcoming'); setQ(''); }}>Clear filters</button>}
        </div>
      )}
      {!list ? <SkeletonTable rows={4} columns={5} /> : list.length === 0 ? (
        <div className="card"><EmptyState icon="calendar" title="No hearings yet" line={matters.length ? 'Add each hearing to its matter. Everyone on the team gets a reminder before the day.' : 'Create a matter in Projects first.'}
          action={matters.length ? { label: 'Add hearing', onClick: () => setEditing({ remind_days: 3, status: 'scheduled' }) } : { label: 'Go to Projects', href: '/dashboard/projects' }} /></div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No hearings match" action={{ label: 'Show all', onClick: clear }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th scope="col">When</th><th scope="col">Matter</th><th scope="col" className={ps.hideSm}>Hearing</th><th scope="col" className={ps.hideSm}>Court</th><th scope="col">Status</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{shown.map((d) => (
              <tr key={d.id}>
                <td style={{ whiteSpace: 'nowrap' }}>{new Date(d.starts_at).toLocaleString([], { dateStyle: 'medium', timeStyle: 'short' })}</td>
                <td>{d.number} {d.matter}</td>
                <td className={ps.hideSm}>{d.title}{d.judge && <span className="muted"> · {d.judge}</span>}</td>
                <td className={ps.hideSm}>{d.court || '—'}</td>
                <td><span className={`badge ${d.due_soon ? 'warning' : ''}`}>{STATUS[d.status]}{d.due_soon ? ' · soon' : ''}</span>{d.outcome && <span className="muted"> {d.outcome}</span>}</td>
                <td className="num"><button type="button" className="link" onClick={() => setEditing(d)} aria-label={`Edit ${d.title}`}>Edit</button></td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}
      {editing && <CourtForm row={editing} matters={matters} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

const localInput = (iso?: string) => {
  if (!iso) return '';
  const d = new Date(iso);
  return new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
};

function CourtForm({ row, matters, onClose, onSaved }: { row: any; matters: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const [form, setForm] = useState({
    matter: row.project_id || matters[0]?.id || '', title: row.title || '', when: localInput(row.starts_at), court: row.court || '', judge: row.judge || '',
    remind: String(row.remind_days ?? 3), status: row.status || 'scheduled', outcome: row.outcome || ''
  });
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'court_date_save', {
          p_id: row.id || null, p_project: form.matter, p_title: form.title, p_starts_at: new Date(form.when).toISOString(),
          p_court: form.court, p_judge: form.judge, p_remind_days: Number(form.remind), p_status: form.status, p_outcome: form.outcome
        });
        toast.success('Hearing saved');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? 'Edit hearing' : 'Add hearing'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>Matter<select value={form.matter} onChange={set('matter')} required>{matters.map((m) => <option key={m.id} value={m.id}>{m.number} {m.name}</option>)}</select></label>
        <label>Hearing<input value={form.title} onChange={set('title')} required maxLength={200} placeholder="First hearing, trial, mention" /></label>
        <div className="form-grid">
          <label>Date and time<input type="datetime-local" value={form.when} onChange={set('when')} required /></label>
          <label>Remind days before<input type="number" min="0" max="60" value={form.remind} onChange={set('remind')} /></label>
        </div>
        <div className="form-grid">
          <label>Court<input value={form.court} onChange={set('court')} maxLength={200} /></label>
          <label>Judge<input value={form.judge} onChange={set('judge')} maxLength={200} /></label>
        </div>
        {row.id && (
          <div className="form-grid">
            <label>Status<select value={form.status} onChange={set('status')}>{Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            <label>Outcome<input value={form.outcome} onChange={set('outcome')} maxLength={500} /></label>
          </div>
        )}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}
