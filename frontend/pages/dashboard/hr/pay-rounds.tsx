import Link from 'next/link';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Pill, Stat, day, hasText, num } from '@/components/GovKit';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Pay rounds: the yearly pay rise round. HR opens a review cycle in Compensation, then sets a budget per manager here.
// Each manager proposes rises for their own team inside that budget, sees where each person sits in their pay band,
// and sends them up the chain. Each manager above approves or sends back. HR then saves the approved rises as dated
// pay changes (hr.employment_change_save). Server side: supabase/migrations/7010_hr_pay_rounds.sql.
export default function PayRounds() {
  return <AppShell><PayRoundsApp /></AppShell>;
}

type Round = { id: string; name: string; status: string; budget_pct: number; effective_date: string; due_date: string | null };
type Budget = { manager_id: string; manager: string; amount: number; spent: number };
type Row = {
  id: string; employee: string; job_title: string | null; manager_id: string | null; status: string; pay_type: string;
  current_amount: number; new_amount: number; merit_pct: number; comment: string | null; rating: number | null;
  grade: string | null; band_min: number | null; band_mid: number | null; band_max: number | null;
  position_now: number | null; position_new: number | null; approver: string | null;
  can_edit: boolean; can_decide: boolean; history: { at: string; step: string; note?: string | null }[]; last_error: string | null;
};
type Board = { cycle: Round; is_hr: boolean; me: string | null; budgets: Budget[]; rows: Row[] };

const STATUS: Record<string, [string, 'good' | 'warn' | 'bad' | 'info' | 'muted']> = {
  draft: ['Not sent', 'muted'], submitted: ['Waiting for approval', 'warn'], approved: ['Approved', 'good'],
  applied: ['Saved to pay', 'good'], rejected: ['Left out', 'bad']
};
const ROUND: Record<string, string> = { planning: 'Open', approved: 'Partly saved', closed: 'Done' };

function Page({ children }: { children: ReactNode }) {
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div><h1>Pay rounds</h1><p className="muted">The yearly pay rise round. Managers propose rises inside their budget, the chain approves, and HR saves them as dated pay changes.</p></div>
      </div>
      {children}
    </div>
  );
}

function PayRoundsApp() {
  const [rounds, setRounds] = useState<Round[] | null>(null);
  const [selected, setSelected] = useState<string | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      const list = await rpc<Round[]>('hr', 'pay_round_list');
      setRounds(list); setError('');
      setSelected((s) => s ?? list[0]?.id ?? null);
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  if (!rounds) return <Page>{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={6} />}</Page>;
  if (rounds.length === 0) {
    return (
      <Page>
        <div className="card">
          <EmptyState icon="users" title="No pay round is open"
            line="HR starts a round from a review cycle in Compensation. Once it is started it shows up here." />
          <p><Link href="/dashboard/compensation/reviews">Go to review cycles</Link></p>
        </div>
      </Page>
    );
  }
  return (
    <Page>
      {rounds.length > 1 && (
        <label>Round{' '}
          <select value={selected ?? ''} onChange={(e) => setSelected(e.target.value)}>
            {rounds.map((r) => <option key={r.id} value={r.id}>{r.name} ({ROUND[r.status] ?? r.status})</option>)}
          </select>
        </label>
      )}
      {selected && <RoundBoard key={selected} id={selected} onChanged={load} />}
    </Page>
  );
}

function RoundBoard({ id, onChanged }: { id: string; onChanged: () => void }) {
  const account = useAccount();
  const canWrite = account?.canEdit !== false;
  const [board, setBoard] = useState<Board | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [editing, setEditing] = useState<Row | null>(null);
  const [deciding, setDeciding] = useState<Row | null>(null);
  const [budgetFor, setBudgetFor] = useState<Budget | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setBoard(await rpc<Board>('hr', 'pay_round_board', { p_cycle: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  const act = (done: string, fn: () => Promise<unknown>) => run(async () => {
    try { await fn(); toast.success(done); await load(); onChanged(); }
    catch (err: any) { toast.error('That did not go through', { detail: err.message }); }
  });

  if (!board) return error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={8} />;
  const open = board.cycle.status === 'planning';
  const mine = board.rows.filter((r) => r.manager_id === board.me);
  const myDrafts = mine.filter((r) => r.status === 'draft').length;
  const toDecide = board.rows.filter((r) => r.can_decide).length;
  const waiting = board.rows.filter((r) => r.status === 'draft' || r.status === 'submitted').length;
  const myBudget = board.budgets.find((b) => b.manager_id === board.me);
  const shown = board.rows.filter((r) => hasText(q, r.employee, r.job_title, r.grade));

  return (
    <>
      <div className="card">
        <h2>{board.cycle.name} <Pill tone={open ? 'info' : 'muted'}>{ROUND[board.cycle.status] ?? board.cycle.status}</Pill></h2>
        <p className="muted">New pay starts on {day(board.cycle.effective_date)}. Budget guide: {num(board.cycle.budget_pct, 1)}% of the team's yearly pay.</p>
        <div className="stats">
          {myBudget && <Stat label="Your team budget" value={num(myBudget.amount, 0)} note={`${num(myBudget.spent, 0)} used`}
            tone={myBudget.spent > myBudget.amount ? 'bad' : undefined} />}
          {mine.length > 0 && <Stat label="Your rises not sent yet" value={myDrafts} />}
          <Stat label="Waiting for you" value={toDecide} tone={toDecide > 0 ? 'warn' : undefined} />
          {board.is_hr && <Stat label="Still open in the round" value={waiting} />}
        </div>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          {open && myDrafts > 0 && (
            <button className="primary" disabled={busy || !canWrite}
              onClick={async () => (await confirmDialog(`Send ${myDrafts} rise${myDrafts === 1 ? '' : 's'} for approval? You cannot change them while they are waiting.`))
                && act('Sent for approval', () => rpc('hr', 'pay_round_submit', { p_cycle: id }))}>
              Send my team's rises for approval
            </button>
          )}
          {board.is_hr && open && (
            <button disabled={busy || !canWrite} onClick={() => act('Budgets set', () => rpc('hr', 'pay_round_budgets_fill', { p_cycle: id }))}>
              Set budgets for every manager
            </button>
          )}
          {board.is_hr && open && (
            <button className="primary" disabled={busy || !canWrite || waiting > 0}
              title={waiting > 0 ? 'Every rise must be approved or left out first' : undefined}
              onClick={async () => (await confirmDialog('Save every approved rise as a pay change dated ' + day(board.cycle.effective_date) + '?'))
                && act('Rises saved to pay', () => rpc('hr', 'pay_round_apply', { p_cycle: id }))}>
              Save approved rises to pay
            </button>
          )}
        </div>
      </div>

      {board.budgets.length > 0 && (
        <div className="card">
          <h2>Budgets</h2>
          <table>
            <thead><tr><th>Manager</th><th className="num">Budget</th><th className="num">Used</th><th className="num">Left</th><th /></tr></thead>
            <tbody>
              {board.budgets.map((b) => (
                <tr key={b.manager_id}>
                  <td>{b.manager}</td>
                  <td className="num">{num(b.amount, 0)}</td>
                  <td className="num">{num(b.spent, 0)}</td>
                  <td className="num">{b.amount - b.spent < 0 ? <Pill tone="bad">{num(b.amount - b.spent, 0)}</Pill> : num(b.amount - b.spent, 0)}</td>
                  <td>{board.is_hr && open && <button className="small" disabled={busy || !canWrite} onClick={() => setBudgetFor(b)}>Change</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      <div className="card">
        <div className="row" style={{ justifyContent: 'space-between' }}>
          <h2>Rises</h2>
          <input type="search" placeholder="Search people" value={q} onChange={(e) => setQ(e.target.value)} />
        </div>
        {shown.length === 0 ? (
          <EmptyState icon="users" title="Nobody to show" line="You see rises for your own team, for teams below you, and rises waiting for you." />
        ) : (
          <table>
            <thead><tr>
              <th>Person</th><th>Grade and band</th><th className="num">Pay now</th><th className="num">Rise</th><th className="num">New pay</th>
              <th>Place in band</th><th>Status</th><th />
            </tr></thead>
            <tbody>
              {shown.map((r) => (
                <tr key={r.id}>
                  <td>{r.employee}{r.job_title && <div className="muted small">{r.job_title}</div>}</td>
                  <td>{r.grade ?? <span className="muted">No grade</span>}
                    {r.band_min !== null && <div className="muted small">{num(r.band_min, 0)} to {num(r.band_max, 0)}</div>}</td>
                  <td className="num">{num(r.current_amount, 2)}</td>
                  <td className="num">{num(r.merit_pct, 1)}%</td>
                  <td className="num">{num(r.new_amount, 2)}</td>
                  <td><BandPlace now={r.position_now} next={r.position_new} /></td>
                  <td>
                    <Pill tone={STATUS[r.status]?.[1] ?? 'muted'}>{STATUS[r.status]?.[0] ?? r.status}</Pill>
                    {r.status === 'submitted' && r.approver && <div className="muted small">With {r.approver}</div>}
                    {r.last_error && <div className="small" style={{ color: 'var(--danger, #b42318)' }}>{r.last_error}</div>}
                  </td>
                  <td>
                    {r.can_edit && <button className="small" disabled={busy || !canWrite} onClick={() => setEditing(r)}>Propose</button>}
                    {r.can_decide && <button className="small primary" disabled={busy || !canWrite} onClick={() => setDeciding(r)}>Review</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {editing && <ProposeModal row={editing} budget={board.budgets.find((b) => b.manager_id === editing.manager_id) ?? null}
        onClose={() => setEditing(null)}
        onSave={(pct, note) => act('Rise saved', () => rpc('hr', 'pay_round_propose', { p_proposal: editing.id, p_pct: pct, p_comment: note })).then(() => setEditing(null))} busy={busy} />}
      {deciding && <DecideModal row={deciding} onClose={() => setDeciding(null)} busy={busy}
        onDecide={(ok, note) => act(ok ? 'Approved' : 'Sent back', () => rpc('hr', 'pay_round_decide', { p_proposal: deciding.id, p_approve: ok, p_note: note })).then(() => setDeciding(null))} />}
      {budgetFor && <BudgetModal budget={budgetFor} onClose={() => setBudgetFor(null)} busy={busy}
        onSave={(amount) => act('Budget saved', () => rpc('hr', 'pay_round_budget_save', { p_cycle: id, p_manager: budgetFor.manager_id, p_amount: amount })).then(() => setBudgetFor(null))} />}
    </>
  );
}

// 0 = bottom of the band, 100 = top
function BandPlace({ now, next }: { now: number | null; next: number | null }) {
  if (now === null) return <span className="muted">No band</span>;
  const tone = (n: number) => (n < 0 || n > 100 ? 'bad' : n < 25 ? 'warn' : 'good');
  return (
    <span>
      <Pill tone={tone(now)}>{now}%</Pill>
      {next !== null && next !== now && <> to <Pill tone={tone(next)}>{next}%</Pill></>}
    </span>
  );
}

function ProposeModal({ row, budget, onClose, onSave, busy }: {
  row: Row; budget: Budget | null; onClose: () => void; onSave: (pct: number, note: string) => void; busy: boolean;
}) {
  const [pct, setPct] = useState(String(row.merit_pct ?? 0));
  const [note, setNote] = useState(row.comment ?? '');
  const p = Number(pct) || 0;
  const newPay = Math.round(row.current_amount * (1 + p / 100) * 100) / 100;
  const extra = newPay - row.new_amount;
  const left = budget ? budget.amount - budget.spent - (row.pay_type === 'hourly' ? 0 : extra) : null;
  const submit = (e: FormEvent) => { e.preventDefault(); onSave(p, note); };
  return (
    <Modal title={`Rise for ${row.employee}`} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <p className="muted">Pay now {num(row.current_amount, 2)}.{row.band_min !== null && ` Band ${num(row.band_min, 0)} to ${num(row.band_max, 0)}, middle ${num(row.band_mid, 0)}.`}</p>
        <label>Rise in percent
          <input type="number" min={0} max={50} step={0.1} value={pct} onChange={(e) => setPct(e.target.value)} required />
        </label>
        <p>New pay: <strong>{num(newPay, 2)}</strong>{left !== null && <> · Budget left after this: <strong>{num(left, 0)}</strong></>}</p>
        {left !== null && left < 0 && <p className="notice">This goes over your team budget. It will not be saved.</p>}
        <label>Note for the approver (optional)
          <textarea maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} />
        </label>
        <div className="row" style={{ gap: 8 }}>
          <button className="primary" type="submit" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function DecideModal({ row, onClose, onDecide, busy }: { row: Row; onClose: () => void; onDecide: (ok: boolean, note: string) => void; busy: boolean }) {
  const [note, setNote] = useState('');
  return (
    <Modal title={`Rise for ${row.employee}`} onClose={onClose}>
      <div className="stack">
        <p>{num(row.current_amount, 2)} to <strong>{num(row.new_amount, 2)}</strong> ({num(row.merit_pct, 1)}%).</p>
        {row.position_now !== null && <p>Place in band: <BandPlace now={row.position_now} next={row.position_new} /></p>}
        {row.comment && <p className="muted">Manager's note: {row.comment}</p>}
        {row.history.length > 0 && (
          <ul className={g.list}>
            {row.history.map((h, i) => <li key={i} className="small">{day(h.at)}: {h.step === 'sent' ? 'Sent for approval' : h.step === 'approved' ? 'Approved' : 'Sent back'}{h.note ? ` (${h.note})` : ''}</li>)}
          </ul>
        )}
        <label>Note (needed if you send it back)
          <textarea maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} />
        </label>
        <div className="row" style={{ gap: 8 }}>
          <button className="primary" disabled={busy} onClick={() => onDecide(true, note)}>Approve</button>
          <button disabled={busy || !note.trim()} onClick={() => onDecide(false, note)}>Send back</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}

function BudgetModal({ budget, onClose, onSave, busy }: { budget: Budget; onClose: () => void; onSave: (n: number) => void; busy: boolean }) {
  const [amount, setAmount] = useState(String(budget.amount));
  return (
    <Modal title={`Budget for ${budget.manager}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); onSave(Number(amount)); }}>
        <p className="muted">Already used: {num(budget.spent, 0)}. The budget cannot go below that.</p>
        <label>Yearly rise budget
          <input type="number" min={0} step={1} value={amount} onChange={(e) => setAmount(e.target.value)} required />
        </label>
        <div className="row" style={{ gap: 8 }}>
          <button className="primary" type="submit" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
