import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Petty Cash Control (migration 6410): cash boxes and till floats side by side over the last 90 days - counts that came up short,
// vouchers without a receipt, boxes not counted, top-ups more often than usual, tills short or never cashed up.
// Owners, admins and accountants only; for anyone else, or before 6410 is applied, nothing is drawn. Flags are a reason to look, not proof.

type BoxEvidence = {
  vouchers: { ref: string; on: string; payee: string | null; what: string; amount: number; reason: string | null }[];
  counts: { on: string; difference: number; note: string | null; by: string | null }[];
  topups: { on: string; amount: number }[];
};
type Box = {
  id: string; name: string; location: string | null; custodian: string | null; flags: string[]; reasons: string[];
  float: number; balance: number; vouchers: number; no_receipt: number; no_receipt_amount: number;
  short_amount: number; last_count_on: string | null; days_since_count: number | null; evidence: BoxEvidence;
};
type Till = {
  register: string; flags: string[]; reasons: string[]; shifts: number; short_shifts: number; short_amount: number;
  short_pct: number | null; most_short_person: string | null; most_short_person_shifts: number | null;
  evidence: { ref: string; when: string; amount: number; by: string | null }[];
};
type Control = {
  currency: string; days: number; has_data: boolean; flagged: number; sentence: string;
  till_short: number; box_short: number; no_receipt_count: number; no_receipt_amount: number; boxes: Box[]; tills: Till[];
};

const day = (iso: string) => new Date(iso).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });

export default function PettyCashControl({ tenant }: { tenant: string }) {
  const [c, setC] = useState<Control | null>(null);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Control>('analytics', 'petty_cash_control').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenant]);

  if (!c || !c.has_data) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, c.currency);
  const boxes = c.boxes.filter((b) => b.flags.length > 0);
  const tills = c.tills.filter((t) => t.flags.length > 0);
  const ok = c.flagged === 0;

  return (
    <section className="card stack" id="petty-control" aria-label="Petty cash control">
      <span><NewTag /><span className="muted">Petty cash and till floats, last {c.days} days</span></span>
      <strong style={{ fontSize: 20, color: ok ? undefined : 'var(--warn, #b54708)' }}>
        {ok ? 'Nothing unusual' : `${c.flagged} ${c.flagged === 1 ? 'place needs' : 'places need'} a look`}
      </strong>
      <p style={{ margin: 0 }}>{c.sentence}</p>
      <p className="muted" style={{ margin: 0 }}>
        Short in till cash-ups {m(c.till_short)} · Short in petty cash counts {m(c.box_short)} · {c.no_receipt_count} {c.no_receipt_count === 1 ? 'voucher' : 'vouchers'} without a receipt ({m(c.no_receipt_amount)})
      </p>

      {boxes.map((b) => (
        <div key={b.id} className="stack" style={{ borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
          <strong>{b.name}{b.location ? ` · ${b.location}` : ''}</strong>
          <span className="muted">Custodian {b.custodian || 'not set'} · Float {m(b.float)} · In the box (books) {m(b.balance)} · Last count {b.last_count_on ? day(b.last_count_on) : 'never'}</span>
          <ul style={{ margin: 0 }}>{b.reasons.map((r) => <li key={r}>{r}</li>)}</ul>
          {b.evidence.counts.length > 0 && (
            <span className="muted">Short counts: {b.evidence.counts.map((e) => `${day(e.on)} ${m(e.difference)}${e.by ? ` (counted by ${e.by})` : ''}`).join(', ')}</span>
          )}
          {b.evidence.vouchers.length > 0 && (
            <span className="muted">Without receipt: {b.evidence.vouchers.map((e) => `${day(e.on)} ${m(e.amount)}${e.payee ? ` to ${e.payee}` : ''}${e.reason ? ` - ${e.reason}` : ''}`).join('; ')}</span>
          )}
          {b.evidence.topups.length > 0 && (
            <span className="muted">Recent top-ups: {b.evidence.topups.map((e) => `${day(e.on)} ${m(e.amount)}`).join(', ')}</span>
          )}
        </div>
      ))}

      {tills.map((t) => (
        <div key={t.register} className="stack" style={{ borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
          <strong>Register: {t.register}</strong>
          <ul style={{ margin: 0 }}>{t.reasons.map((r) => <li key={r}>{r}</li>)}</ul>
          {t.most_short_person && (
            <span className="muted">Most often short on this register: {t.most_short_person} ({t.most_short_person_shifts} shifts). See the leak report for how staff compare.</span>
          )}
          {t.evidence.length > 0 && (
            <span className="muted">Largest: {t.evidence.map((e) => `${e.ref} ${day(e.when)} ${m(e.amount)}${e.by ? ` (${e.by})` : ''}`).join(', ')}</span>
          )}
        </div>
      ))}
    </section>
  );
}
