import { FormEvent, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { CsvButton, Stat, useAccountingData, useAction } from '@/components/IndustryKit';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';

// Cheque clearing: cheques paid in wait to clear before the member can use the money; cheques members wrote are
// paid from their account when they come through clearing, or returned if there is not enough in it.
export default function Cheques() {
  return <AppShell><ChequesApp /></AppShell>;
}

const STATUS: Record<string, string> = { lodged: 'Waiting to present', presented: 'In clearing', cleared: 'Cleared', returned: 'Returned' };

function ChequesApp() {
  const { data, error, reload } = useAccountingData<any>('cheques_overview');
  const { busy, act } = useAction(reload);
  const [form, setForm] = useState<any | null>(null);
  const [present, setPresent] = useState<any | null>(null);

  if (!data) return <div className="stack"><AccountingNav />{error ? <p className="error">{error}</p> : <SkeletonTable rows={5} columns={6} />}</div>;
  const lodge = (e: FormEvent) => { e.preventDefault(); act(() => rpc('accounting', 'lodge_cheque', { p_data: form }), 'Cheque recorded').then((r) => r && setForm(null)); };
  const waiting = data.cheques.filter((c: any) => c.status === 'lodged').length;
  const openBatches = data.batches.filter((b: any) => b.status === 'presented');

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Cheque clearing" line="Record cheques, send them to clearing in a batch, then record what cleared and what came back.">
        <button onClick={() => setForm({ direction: 'inward', lodged_on: today() })}>Record a cheque</button>
        {data.is_manager && waiting > 0 && <button className="primary" onClick={() => setPresent({ bank: data.banks[0]?.id || '', date: today(), reference: '' })}>Present {waiting} to clearing</button>}
      </PageHead>
      <div className="stats">
        <Stat label="In clearing (paid in, not yet cleared)" value={money(data.in_clearing)} />
        <Stat label="Waiting to present" value={waiting} />
        <Stat label="Batches waiting for results" value={openBatches.length} />
      </div>

      {form && (
        <form className="card" onSubmit={lodge}>
          <div className="form-grid">
            <label>Which way<select value={form.direction} onChange={(e) => setForm({ ...form, direction: e.target.value })}>
              <option value="inward">Paid in by a member (held until it clears)</option><option value="outward">Written by a member, presented to us</option></select></label>
            <label>Member account<select required value={form.account_id || ''} onChange={(e) => setForm({ ...form, account_id: e.target.value })}>
              <option value="">Choose…</option>{data.accounts.map((a: any) => <option key={a.id} value={a.id}>{a.number} · {a.member} ({money(a.balance)})</option>)}</select></label>
            <label>Cheque number<input required value={form.cheque_number || ''} onChange={(e) => setForm({ ...form, cheque_number: e.target.value })} /></label>
            <label>Amount<input required type="number" min="0.01" step="0.01" value={form.amount || ''} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
            <label>{form.direction === 'inward' ? 'Drawn on (bank)' : 'Presenting bank'}<input value={form.drawer_bank || ''} onChange={(e) => setForm({ ...form, drawer_bank: e.target.value })} /></label>
            <label>{form.direction === 'inward' ? 'From' : 'Paid to'}<input value={form.party || ''} onChange={(e) => setForm({ ...form, party: e.target.value })} /></label>
            <label>Date<input type="date" max={today()} value={form.lodged_on} onChange={(e) => setForm({ ...form, lodged_on: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {present && (
        <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'present_cheques', { p_bank: present.bank, p_date: present.date, p_reference: present.reference }), 'Batch sent to clearing').then((r) => r && setPresent(null)); }}>
          <div className="form-grid">
            <label>Clearing bank account<select required value={present.bank} onChange={(e) => setPresent({ ...present, bank: e.target.value })}>{data.banks.map((b: any) => <option key={b.id} value={b.id}>{b.name}</option>)}</select></label>
            <label>Date<input type="date" value={present.date} onChange={(e) => setPresent({ ...present, date: e.target.value })} /></label>
            <label>Batch reference<input value={present.reference} onChange={(e) => setPresent({ ...present, reference: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setPresent(null)}>Cancel</button><button className="primary" disabled={busy}>Present</button></div>
        </form>
      )}

      {openBatches.map((b: any) => (
        <div key={b.id} className="card row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 8 }}>
          <span>Batch {b.reference || formatDate(b.batch_date)} · {b.count} cheques · {money(b.total)}</span>
          {data.is_manager && <CsvButton label="Load clearing results (CSV)" onRows={(rows) => act(() => rpc('accounting', 'cheque_import_results', { p_batch: b.id, p_rows: rows }), 'Results applied')} />}
        </div>
      ))}
      <p className="muted small">The results file needs the columns cheque_number, result (cleared or returned) and reason.</p>

      {data.cheques.length === 0 ? <EmptyState title="No cheques yet" line="Record a cheque a member pays in, or one they wrote that comes back through clearing." /> : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Date</th><th>Cheque</th><th>Account</th><th>Way</th><th className="num">Amount</th><th>Status</th><th /></tr></thead>
            <tbody>{data.cheques.map((c: any) => (
              <tr key={c.id}><td>{formatDate(c.lodged_on)}</td><td>{c.cheque_number}<div className="muted small">{c.drawer_bank} {c.party}</div></td><td>{c.account} · {c.member}</td>
                <td>{c.direction === 'inward' ? 'Paid in' : 'Written'}</td><td className="num">{money(c.amount)}</td>
                <td>{STATUS[c.status]}{c.return_reason && <div className="muted small">{c.return_reason}</div>}</td>
                <td>{data.is_manager && c.status === 'presented' && <span className="row" style={{ gap: 6 }}>
                  <button className="small" onClick={() => act(() => rpc('accounting', 'cheque_result', { p_cheque: c.id, p_result: 'cleared', p_reason: null }), 'Cheque cleared')}>Cleared</button>
                  <button className="small" onClick={() => { const why = window.prompt('Why was it returned?'); if (why) act(() => rpc('accounting', 'cheque_result', { p_cheque: c.id, p_result: 'returned', p_reason: why }), 'Cheque returned'); }}>Returned</button></span>}</td></tr>
            ))}</tbody>
          </table>
        </div>
      )}
    </div>
  );
}
