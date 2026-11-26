import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ShareBar } from '@/components/ui/DataViz';
import k from '@/styles/accounting.module.css';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Restricted and unrestricted funds. Each fund is backed by its own cost center, so donations and
// programme costs are tagged on the invoice, bill or journal line itself and the books stay one set.
export default function Funds() {
  return <AppShell><FundsApp /></AppShell>;
}

type Fund = { id: string; name: string; kind: string; purpose: string | null; donor: string | null; is_active: boolean; code: string; opening: number; income: number; costs: number; closing: number; grants: number };
type Report = { can_edit: boolean; funds: Fund[]; untagged: { income: number; costs: number } };
const yearStart = () => `${new Date().getFullYear()}-01-01`;

function FundsApp() {
  const [range, setRange] = useState({ from: yearStart(), to: today() });
  const [report, setReport] = useState<Report | null>(null);
  const [untagged, setUntagged] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Partial<Fund> | null>(null);
  const [tagging, setTagging] = useState<any | null>(null);
  const [tagFund, setTagFund] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [r, u] = await Promise.all([
        rpc<Report>('accounting', 'fund_report', { p_from: range.from, p_to: range.to }),
        rpc<any[]>('accounting', 'fund_untagged', { p_from: range.from, p_to: range.to })
      ]);
      setReport(r);
      setUntagged(u);
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, [range.from, range.to]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'fund_save', { p_data: editing });
        toast.success(editing?.id ? 'Fund saved' : 'Fund added', { detail: editing?.id ? editing.name : `${editing?.name} has its own cost center. Pick it on invoices, bills and journal lines to tag them.` });
        setEditing(null);
        await load();
      } catch (err: any) { toast.error('Could not save the fund', { detail: err.message }); }
    });
  };

  const tag = async (event: FormEvent) => {
    event.preventDefault();
    const fund = report?.funds.find((f) => f.id === tagFund);
    if (!fund || !(await confirmDialog(`Post a moving entry that puts entry ${tagging.entry_number} on ${fund.name}? It nets to zero on every account; the original entry is not changed.`))) return;
    run(async () => {
      try {
        await rpc('accounting', 'fund_tag_entry', { p_entry: tagging.id, p_fund: tagFund });
        toast.success('Tagged to the fund', { detail: `Entry ${tagging.entry_number} now counts toward ${fund.name}.` });
        setTagging(null);
        await load();
      } catch (err: any) { toast.error('Could not tag the entry', { detail: err.message }); }
    });
  };

  const funds = report?.funds || [];
  const restricted = funds.filter((f) => f.kind === 'restricted').reduce((n, f) => n + Number(f.closing), 0);
  const unrestricted = funds.filter((f) => f.kind === 'unrestricted').reduce((n, f) => n + Number(f.closing), 0);
  const active = funds.filter((f) => f.is_active);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Funds" line="Keep restricted gifts apart from general money. Tag donations and programme costs to a fund, then see what each fund has left.">
        {report?.can_edit && <button className="primary" onClick={() => setEditing({ kind: 'restricted' })}>New fund</button>}
      </PageHead>
      {error && <ErrorNotice title="Funds didn’t load" message={error} onRetry={load} />}

      <div className="form-grid no-print">
        <label>From<input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
        <label>To<input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
        <div className="actions" style={{ alignItems: 'end' }}><button onClick={() => window.print()}>Print</button></div>
      </div>

      {!report ? (error ? null : <SkeletonTable rows={4} columns={6} />) : funds.length === 0 ? (
        <div className="card"><EmptyState icon="money" title="No funds yet" line="Add a fund for each restricted gift or grant, and one for general money."
          action={report.can_edit ? { label: 'New fund', onClick: () => setEditing({ kind: 'restricted' }) } : undefined} /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Restricted funds left</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={restricted} /></strong></div>
            <div className="card"><span className="muted small">Unrestricted funds left</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={unrestricted} /></strong></div>
            <div className="card"><span className="muted small">Not tagged to a fund this period</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}><Amount value={Number(report.untagged.income) - Number(report.untagged.costs)} /></strong><span className="muted small">Income <Amount value={report.untagged.income} /> · costs <Amount value={report.untagged.costs} /></span></div>
          </div>
          {(() => {
            const overspent = funds.filter((f) => f.kind === 'restricted' && Number(f.closing) < 0);
            const untaggedCount = untagged?.length || 0;
            if (!overspent.length && !untaggedCount) return null;
            return (
              <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
                <strong>Needs attention</strong>
                <ul>
                  {overspent.length > 0 && <li><b>{overspent.length}</b> restricted {overspent.length === 1 ? 'fund has' : 'funds have'} spent more than received: {overspent.map((f) => f.name).join(', ')}.</li>}
                  {untaggedCount > 0 && <li><b>{untaggedCount}</b> {untaggedCount === 1 ? 'entry is' : 'entries are'} not tagged to a fund this period. Tag them in the list below.</li>}
                </ul>
              </div>
            );
          })()}
          {funds.filter((f) => Number(f.closing) > 0).length > 1 && (
            <div className="card">
              <ShareBar title="Closing balances by fund" total={funds.reduce((n, f) => n + Math.max(0, Number(f.closing)), 0)}
                parts={funds.filter((f) => Number(f.closing) > 0).map((f, i) => ({ label: f.name, amount: Number(f.closing), tone: f.kind === 'restricted' ? (['accent', 'warn', 'neutral'] as const)[i % 3] : 'good' }))} />
            </div>
          )}
          <div className="card table-wrap">
            <h2>Fund balances, {formatDate(range.from)} to {formatDate(range.to)}</h2>
            <table className={k.collapse}>
              <thead><tr><th>Fund</th><th className={k.lo}>Type</th><th className={k.lo}>Opening</th><th>Donations and income</th><th>Programme costs</th><th>Closing balance</th><th /></tr></thead>
              <tbody>
                {funds.map((f) => (
                  <tr key={f.id}>
                    <td><strong>{f.name}</strong> <span className="muted small">{f.code}</span>{f.donor && <div className="muted small">From {f.donor}</div>}{!f.is_active && <span className="badge">Closed</span>}</td>
                    <td className={k.lo}><span className="badge">{f.kind === 'restricted' ? 'Restricted' : 'Unrestricted'}</span></td>
                    <td className={k.lo}><Amount value={f.opening} /></td>
                    <td><Amount value={f.income} /></td>
                    <td><Amount value={f.costs} /></td>
                    <td><Amount value={f.closing} strong />{f.kind === 'restricted' && Number(f.closing) < 0 && <span className="badge danger" style={{ marginLeft: 6 }}>Overspent</span>}</td>
                    <td className="no-print">{report.can_edit && <button className="ghost small" aria-label={`Edit ${f.name}`} onClick={() => setEditing(f)}>Edit</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            <p className="muted small">A negative closing balance on a restricted fund means it has spent more than it received.</p>
          </div>
        </>
      )}

      {report && funds.length > 0 && (
        <div className="card stack no-print">
          <div>
            <h2>Not yet tagged</h2>
            <p className="muted">Income and cost entries in this period with no fund. For new ones, pick the fund’s cost center on the <Link href="/dashboard/accounting">invoice</Link> or <Link href="/dashboard/accounting/bills">bill</Link> before you post. For older ones, tag them here.</p>
          </div>
          {!untagged ? <SkeletonTable rows={3} columns={5} /> : untagged.length === 0 ? <p className="muted">Everything in this period is tagged.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Entry</th><th>Date</th><th>Description</th><th>Accounts</th><th>Income</th><th>Costs</th><th /></tr></thead>
                <tbody>
                  {untagged.map((e) => (
                    <tr key={e.id}>
                      <td>{e.entry_number}</td><td>{formatDate(e.entry_date)}</td><td>{e.memo}</td><td className="small muted">{e.accounts}</td>
                      <td><Amount value={e.income} blankZero /></td><td><Amount value={e.costs} blankZero /></td>
                      <td>{report.can_edit && <button className="ghost" onClick={() => { setTagging(e); setTagFund(active[0]?.id || ''); }}>Tag to a fund</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      {editing && (
        <Modal title={editing.id ? `Edit ${editing.name}` : 'New fund'} onClose={() => setEditing(null)}>
          <form className="stack" onSubmit={save}>
            <label>Name<input required autoFocus value={editing.name || ''} onChange={(e) => setEditing({ ...editing, name: e.target.value })} placeholder="Clean water project" /></label>
            <label>Type
              <select value={editing.kind || 'restricted'} onChange={(e) => setEditing({ ...editing, kind: e.target.value })}>
                <option value="restricted">Restricted: can only be spent on its purpose</option>
                <option value="unrestricted">Unrestricted: general money</option>
              </select>
            </label>
            <label>Donor<input value={editing.donor || ''} onChange={(e) => setEditing({ ...editing, donor: e.target.value })} /></label>
            <label>Purpose<textarea value={editing.purpose || ''} onChange={(e) => setEditing({ ...editing, purpose: e.target.value })} placeholder="What the money may be spent on" /></label>
            {editing.id && <label className="checkbox"><input type="checkbox" checked={editing.is_active !== false} onChange={(e) => setEditing({ ...editing, is_active: e.target.checked })} /> Open for new tagging</label>}
            <div className="actions"><button type="button" onClick={() => setEditing(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
          </form>
        </Modal>
      )}

      {tagging && (
        <Modal title={`Tag entry ${tagging.entry_number}`} onClose={() => setTagging(null)}>
          <form className="stack" onSubmit={tag}>
            <p className="muted">Posted entries can’t be edited, so this posts a small moving entry on {formatDate(tagging.entry_date)} that moves its income and costs onto the fund. Every account nets to zero, so profit and balances don’t change.</p>
            <label>Fund<select value={tagFund} onChange={(e) => setTagFund(e.target.value)}>{active.map((f) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
            <div className="actions"><button type="button" onClick={() => setTagging(null)}>Cancel</button><button className="primary" disabled={busy || !tagFund}>Tag to fund</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
