import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Expense policy checker (migration 5890): staff claims of the last 60 days that break policy, found by rules (over a spend
// policy limit, weekend or holiday, duplicate, split to stay under a limit, missing receipt). It only points; approving,
// declining and voiding stay with the claims list below. Owners, admins and accountants; hidden until 5890 is applied.

type Flag = { code: 'duplicate' | 'split' | 'over_limit' | 'missing_receipt' | 'weekend'; severity: number; text: string };
type Claim = { id: string; number: number; person: string; category: string | null; description: string; date: string; amount: number;
  status: string; merchant: string | null; has_receipt: boolean; flags: Flag[]; severity: number };
type Settings = { is_on: boolean; check_weekend: boolean; check_holidays: boolean; weekend_days: number[]; receipt_over: number;
  default_limit: number | null; split_window_days: number; split_band_pct: number; dup_window_days: number };
type Report = { currency: string; days: number; can_edit: boolean; settings: Settings; checked: number; flagged: number; open_flagged: number;
  by_code: Partial<Record<Flag['code'], number>>; claims: Claim[] };

const LABEL: Record<Flag['code'], string> = {
  duplicate: 'Possible duplicates', split: 'Split claims', over_limit: 'Over the limit', missing_receipt: 'No receipt', weekend: 'Weekend or holiday'
};
const ORDER: Flag['code'][] = ['duplicate', 'split', 'over_limit', 'missing_receipt', 'weekend'];
const STATUS: Record<string, string> = { submitted: 'Waiting', approved: 'Approved, to pay', paid: 'Paid' };
const DAYS = [[1, 'Mon'], [2, 'Tue'], [3, 'Wed'], [4, 'Thu'], [5, 'Fri'], [6, 'Sat'], [7, 'Sun']] as const;
const SHOWN = 8;

export default function ExpensePolicyCheck({ refresh }: { refresh?: unknown }) {
  const [r, setR] = useState<Report | null>(null);
  const [all, setAll] = useState(false);
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState<Settings | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => { rpc<Report>('analytics', 'expense_check').then(setR).catch(() => setR(null)); }, []);
  useEffect(load, [load, refresh]);
  if (!r) return null;

  const s = r.settings;
  const rows = all ? r.claims : r.claims.slice(0, SHOWN);

  const save = async () => {
    if (!draft) return;
    setBusy(true);
    try {
      await rpc('analytics', 'expense_check_save', { p_data: draft });
      setEditing(false);
      load();
      toast.success('Expense check rules saved');
    } catch (err: any) {
      toast.error('Could not save the rules', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };
  const num = (v: string) => (v === '' ? null : Number(v));

  return (
    <section className="card stack" id="policy-check" aria-label="Expense policy check">
      <div className="page-head">
        <h2><NewTag />Policy check {r.open_flagged > 0 && <span className="count-pill">{r.open_flagged}</span>}</h2>
        {r.can_edit && <button className="small" onClick={() => { setDraft(s); setEditing(!editing); }}>{editing ? 'Close rules' : 'Rules'}</button>}
      </div>
      {!s.is_on && <p className="muted">The check is switched off for this company.{r.can_edit ? ' Turn it on under Rules.' : ''}</p>}
      {s.is_on && r.flagged === 0 && <p className="muted">All {r.checked} claims from the last {r.days} days look fine.</p>}
      {s.is_on && r.flagged > 0 && (
        <>
          <p style={{ margin: 0 }}>
            {r.flagged} of {r.checked} claims from the last {r.days} days break policy
            {r.open_flagged > 0 ? `, ${r.open_flagged} still waiting for a decision.` : '.'}
          </p>
          <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
            {ORDER.filter((c) => r.by_code[c]).map((c) => <span key={c} className="chip">{LABEL[c]} {r.by_code[c]}</span>)}
          </div>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Claim</th><th>Person</th><th>Date</th><th className="num">Amount</th><th>Why</th><th>Status</th></tr></thead>
              <tbody>
                {rows.map((c) => (
                  <tr key={c.id}>
                    <td className="wrap">#{c.number} {c.description}{c.merchant ? <div className="muted small">{c.merchant}</div> : null}</td>
                    <td>{c.person}</td>
                    <td>{formatDate(c.date)}</td>
                    <td className="num"><strong>{money(c.amount, r.currency)}</strong></td>
                    <td className="wrap">{c.flags.map((f, i) => <div key={i} className="small">{f.text}</div>)}</td>
                    <td>{STATUS[c.status] || c.status}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {r.claims.length > SHOWN && <button className="small" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${r.claims.length}`}</button>}
        </>
      )}

      {editing && draft && (
        <form className="stack" onSubmit={(e) => { e.preventDefault(); save(); }}>
          <p className="muted small" style={{ margin: 0 }}>Limits per category, department or role come from your spend policies. These are the company-wide rules around them.</p>
          <label><input type="checkbox" checked={draft.is_on} onChange={(e) => setDraft({ ...draft, is_on: e.target.checked })} /> Check expense claims</label>
          <label><input type="checkbox" checked={draft.check_weekend} onChange={(e) => setDraft({ ...draft, check_weekend: e.target.checked })} /> Flag claims spent on weekend days, unless a reason is given</label>
          <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }} role="group" aria-label="Weekend days">
            {DAYS.map(([n, name]) => (
              <label key={n}><input type="checkbox" checked={draft.weekend_days.includes(n)}
                onChange={(e) => setDraft({ ...draft, weekend_days: e.target.checked ? [...draft.weekend_days, n] : draft.weekend_days.filter((d) => d !== n) })} /> {name}</label>
            ))}
          </div>
          <label><input type="checkbox" checked={draft.check_holidays} onChange={(e) => setDraft({ ...draft, check_holidays: e.target.checked })} /> Flag claims spent on a public holiday (from your HR holidays)</label>
          <label>Receipt needed over<input type="number" min={0} step="0.01" value={draft.receipt_over} onChange={(e) => setDraft({ ...draft, receipt_over: Number(e.target.value) })} /></label>
          <label>Limit for any claim with no spend policy (empty for none)
            <input type="number" min={0} step="0.01" value={draft.default_limit ?? ''} onChange={(e) => setDraft({ ...draft, default_limit: num(e.target.value) })} /></label>
          <label>Split claims: days apart<input type="number" min={0} max={14} value={draft.split_window_days} onChange={(e) => setDraft({ ...draft, split_window_days: Number(e.target.value) })} /></label>
          <label>Split claims: each at least this % of the limit<input type="number" min={50} max={99} value={draft.split_band_pct} onChange={(e) => setDraft({ ...draft, split_band_pct: Number(e.target.value) })} /></label>
          <label>Duplicates: same merchant or description within days<input type="number" min={0} max={30} value={draft.dup_window_days} onChange={(e) => setDraft({ ...draft, dup_window_days: Number(e.target.value) })} /></label>
          <div className="form-actions"><button className="primary always" disabled={busy}>Save rules</button></div>
        </form>
      )}
    </section>
  );
}
