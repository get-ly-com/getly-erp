import { useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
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

  useEffect(() => {
    rpc<Company[]>('public', 'practice_companies', {}, false).then(setList).catch((err) => setError(err.message));
    currentTenantId().then((id) => setCurrent(savedCompanyId() || id)).catch(() => undefined);
  }, []);

  const shown = useMemo(() => (list || []).filter((c) => c.name.toLowerCase().includes(search.trim().toLowerCase())), [list, search]);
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
        {list && list.length > 6 && <input type="search" placeholder="Find a company" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Find a company" style={{ minWidth: 220 }} />}
      </div>

      {error && <p className="error">{error}</p>}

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
            <table>
              <thead>
                <tr><th>Company</th><th>Your role</th><th style={{ textAlign: 'right' }}>Cash</th><th style={{ textAlign: 'right' }}>Receivable</th><th style={{ textAlign: 'right' }}>Overdue</th><th style={{ textAlign: 'right' }}>Payable</th><th style={{ textAlign: 'right' }}>Drafts</th><th>Last entry</th><th /></tr>
              </thead>
              <tbody>
                {shown.map((c) => (
                  <tr key={c.id}>
                    <td><strong>{c.name}</strong>{c.id === current && <> <span className="badge">Open now</span></>}</td>
                    <td>{ROLE[c.role] || c.role}</td>
                    <td style={{ textAlign: 'right' }}>{c.cash === null ? '—' : money(c.cash)}</td>
                    <td style={{ textAlign: 'right' }}>{c.receivable === null ? '—' : money(c.receivable)}</td>
                    <td style={{ textAlign: 'right' }} className={Number(c.overdue) > 0 ? 'error' : ''}>{c.overdue === null ? '—' : c.overdue}</td>
                    <td style={{ textAlign: 'right' }}>{c.payable === null ? '—' : money(c.payable)}</td>
                    <td style={{ textAlign: 'right' }}>{c.draft_invoices}</td>
                    <td>{c.last_entry ? formatDate(c.last_entry) : <span className="muted">Nothing yet</span>}</td>
                    <td style={{ textAlign: 'right' }}>
                      {c.id === current ? <span className="muted">Open</span> : <button className="primary" onClick={() => openCompany(c.id)}>Open</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className="muted" style={{ margin: 0 }}>Money figures are hidden for companies where you only have view access. Amounts are in each company&apos;s own currency.</p>
        </>
      )}
    </div>
  );
}
