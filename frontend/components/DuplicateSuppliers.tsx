import { useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Duplicate suppliers (migration 7300): likely duplicate supplier records, matched on bank account, tax number, email,
// phone or name. Report only, nothing is merged. Owners, admins and accountants; for anyone else, or before 7300 is
// applied, nothing is drawn.

type Side = {
  id: string; name: string; email: string | null; phone: string | null; tax_number: string | null; active: boolean;
  bank_ending: string | null; bills: number; last_bill: string | null; spend_12m: number; open_balance: number;
};
type Pair = {
  a: Side; b: Side; reasons: string[]; score: number; confidence: 'high' | 'medium';
  different_tax_numbers: boolean; one_bank_two_tax: boolean; split: boolean; combined_open: number; combined_spend_12m: number;
};
type Result = {
  currency: string; pairs: number; likely: number; shared_bank: number; one_bank_two_tax: number; split: number;
  combined_open: number; combined_spend_12m: number; search: string; rows: Pair[];
};

const REASON: Record<string, string> = {
  bank_account: 'same bank account', tax_number: 'same tax number', email: 'same email',
  phone: 'same phone', name: 'same name', similar_name: 'similar name',
};

export default function DuplicateSuppliers() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const [r, setR] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    if (!tenant) return;
    rpc<Result>('analytics', 'dup_suppliers', { p_limit: 20 }).then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || !r.pairs) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, r.currency);
  const side = (s: Side) => (
    <span>
      <strong>{s.name}</strong>{!s.active ? ' (inactive)' : ''}
      <span className="muted"> · {s.bills} bill{s.bills === 1 ? '' : 's'}{s.open_balance ? ` · owed ${m(s.open_balance)}` : ''}
        {s.bank_ending ? ` · bank …${s.bank_ending}` : ''}</span>
    </span>
  );

  return (
    <section className="card stack" id="duplicate-suppliers" aria-label="Duplicate suppliers">
      <span className="muted">Duplicate suppliers</span>
      <strong style={{ fontSize: 24 }}>{r.pairs} possible pair{r.pairs === 1 ? '' : 's'}</strong>
      <p style={{ margin: 0 }}>
        {r.likely} likely{r.split ? ` · ${r.split} with bills on both records` : ''}
        {r.combined_open ? ` · ${m(r.combined_open)} still owed across them` : ''}
      </p>
      {r.one_bank_two_tax > 0 && (
        <p style={{ margin: 0, color: 'var(--danger, #b42318)' }}>
          {r.one_bank_two_tax} pair{r.one_bank_two_tax === 1 ? ' has' : 's have'} different tax numbers but one bank account. Check before the next payment.
        </p>
      )}
      <ul className="stack" style={{ margin: 0, paddingLeft: 18 }}>
        {r.rows.slice(0, 8).map((p) => (
          <li key={`${p.a.id}-${p.b.id}`}>
            {side(p.a)} <span className="muted">and</span> {side(p.b)}
            <div className="muted">
              {p.reasons.map((x) => REASON[x] || x).join(', ')} · {p.confidence === 'high' ? 'likely' : 'possible'} ({p.score})
              {p.one_bank_two_tax ? ' · different tax numbers, one bank account' : ''}
            </div>
          </li>
        ))}
      </ul>
      <p className="muted" style={{ margin: 0 }}>Report only: nothing is merged or changed. Matching uses {r.search}.</p>
    </section>
  );
}
