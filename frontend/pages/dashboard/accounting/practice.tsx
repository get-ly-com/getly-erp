import { useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { styles } from '@/components/AccountingKit';
import Segmented from '@/components/ui/Segmented';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, openCompany, savedCompanyId } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';

// One login across client companies: every company this person is already a member of, with the
// numbers an accountant checks first. Switching uses the normal company switch, so each company's
// data stays behind its own membership check.
export default function Practice() {
  return <AppShell><PracticeApp /></AppShell>;
}

type Company = { id: string; name: string; role: string; receivable: number | null; overdue: number | null; payable: number | null; cash: number | null; draft_invoices: number; last_entry: string | null };

const ROLE: Record<string, string> = { owner: 'Owner', admin: 'Admin', member: 'Member', viewer: 'Viewer' };

function PracticeApp() {
  const [list, setList] = useState<Company[] | null>(null);
  const [current, setCurrent] = useState('');
  const [search, setSearch] = useState('');
  const [error, setError] = useState('');
  const [show, setShow] = useState<'all' | 'overdue' | 'drafts'>('all');

  const load = () => {
    setError('');
    rpc<Company[]>('public', 'practice_companies', {}, false).then(setList).catch((err) => setError(err.message));
  };

  useEffect(() => {
    load();
    currentTenantId().then((id) => setCurrent(savedCompanyId() || id)).catch(() => undefined);
  }, []);

  const shown = useMemo(() => (list || []).filter((c) => c.name.toLowerCase().includes(search.trim().toLowerCase())
    && (show === 'all' || (show === 'overdue' ? Number(c.overdue) > 0 : c.draft_invoices > 0))), [list, search, show]);
  const withOverdue = (list || []).filter((c) => Number(c.overdue) > 0).length;
  const withDrafts = (list || []).filter((c) => c.draft_invoices > 0).length;
  const totals = useMemo(() => (list || []).reduce((t, c) => ({
    receivable: t.receivable + Number(c.receivable || 0), payable: t.payable + Number(c.payable || 0), overdue: t.overdue + Number(c.overdue || 0)
  }), { receivable: 0, payable: 0, overdue: 0 }), [list]);

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>Practice</h1>
          <p className="muted">All the client companies you can open with this login. Pick one to switch straight into its books.</p>
        </div>
      </div>

      {error && <ErrorNotice title="Client companies didn’t load" message={error} onRetry={load} />}

      {list && (withOverdue > 0 || withDrafts > 0) && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {withOverdue > 0 && <li>{withOverdue} {withOverdue === 1 ? 'client has' : 'clients have'} overdue invoices ({totals.overdue} in all). <button type="button" className="small" onClick={() => setShow('overdue')}>Show them</button></li>}
            {withDrafts > 0 && <li>{withDrafts} {withDrafts === 1 ? 'client has' : 'clients have'} draft invoices not yet sent. <button type="button" className="small" onClick={() => setShow('drafts')}>Show them</button></li>}
          </ul>
        </div>
      )}

      {!list ? (error ? null : <SkeletonTable rows={4} columns={7} />) : list.length === 0 ? (
        <div className="card"><EmptyState icon="company" title="No companies yet" line="When a client invites you to their company, it shows up here." /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">Companies</span><strong>{list.length}</strong></div>
            <div className="card"><span className="muted">Owed to clients</span><strong>{money(totals.receivable)}</strong></div>
            <div className="card"><span className="muted">Clients owe suppliers</span><strong>{money(totals.payable)}</strong></div>
            <div className="card"><span className="muted">Overdue invoices</span><strong>{totals.overdue}</strong></div>
          </div>
          <div className="card table-wrap">
            <div className={styles.listBar}>
              <label className={styles.search}><span className="sr-only">Find a company</span>
                <input type="search" placeholder="Find a company" value={search} onChange={(e) => setSearch(e.target.value)} />
              </label>
              <Segmented size="sm" label="Show companies" value={show} onChange={setShow} options={[
                { value: 'all', label: `All ${list.length}` },
                { value: 'overdue', label: `Overdue ${withOverdue}` },
                { value: 'drafts', label: `Drafts ${withDrafts}` }
              ]} />
            </div>
            {shown.length === 0 ? (
              <EmptyState compact icon="search" title="No companies match" line="Try another name or filter."
                action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } }} />
            ) : (
            <table className={styles.collapse}>
              <thead>
                <tr><th>Company</th><th className={styles.lo}>Your role</th><th className="num">Cash</th><th className="num">Receivable</th><th className="num">Overdue</th><th className={`num ${styles.lo}`}>Payable</th><th className={`num ${styles.lo}`}>Drafts</th><th className={styles.lo}>Last entry</th><th /></tr>
              </thead>
              <tbody>
                {shown.map((c) => (
                  <tr key={c.id}>
                    <td><strong>{c.name}</strong>{c.id === current && <> <span className="badge">Open now</span></>}</td>
                    <td className={styles.lo}>{ROLE[c.role] || c.role}</td>
                    <td className="num">{c.cash === null ? '—' : money(c.cash)}</td>
                    <td className="num">{c.receivable === null ? '—' : money(c.receivable)}</td>
                    <td className="num">{c.overdue === null ? '—' : Number(c.overdue) > 0 ? <span className="badge overdue">{c.overdue} overdue</span> : c.overdue}</td>
                    <td className={`num ${styles.lo}`}>{c.payable === null ? '—' : money(c.payable)}</td>
                    <td className={`num ${styles.lo}`}>{c.draft_invoices}</td>
                    <td className={styles.lo}>{c.last_entry ? formatDate(c.last_entry) : <span className="muted">Nothing yet</span>}</td>
                    <td className="num">
                      {c.id === current ? <span className="muted">Open</span> : <button className="small" onClick={() => openCompany(c.id)} aria-label={`Open ${c.name}`}>Open</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            )}
          </div>
          <p className="muted small">Money figures are hidden for companies where you only have view access. Amounts are in each company&apos;s own currency.</p>
        </>
      )}
    </div>
  );
}
