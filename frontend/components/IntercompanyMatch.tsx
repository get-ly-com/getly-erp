import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Intercompany match (6090): what this company says another company of the same owner owes it, against what that company
// says it owes back, matched document by document. Only for a person who is owner or admin of both companies.
// Hides itself when there is no pair or before 6090 is applied.

type Balance = { currency: string; seller_says: number; buyer_says: number; difference: number };
type Doc = { number: string; date: string; amount: number; open: number; currency: string };
type Bad = { inum: string; bnum: string; icur: string; bcur: string; iamt: number; bamt: number; iopn: number; bopn: number; kind: 'amount' | 'settlement' };
type Dir = {
  seller: { id: string; name: string }; buyer: { id: string; name: string }; status: 'agree' | 'differs';
  counts: { matched: number; mismatched: number; seller_only: number; buyer_only: number };
  balances: Balance[]; mismatched: Bad[]; seller_only: Doc[]; buyer_only: Doc[];
};
type Pair = { other: { id: string; name: string }; link: 'group' | 'tax' | 'name'; status: 'agree' | 'differs'; directions: Dir[]; register: null | { status: string; difference: number; currency: string } };
type View = { self: { id: string; name: string }; pairs: Pair[]; pair_count: number; differing: number };

const LINK = { group: 'Same company group', tax: 'Linked by tax number', name: 'Linked by name' } as const;

export default function IntercompanyMatch() {
  const [v, setV] = useState<View | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  useEffect(() => { rpc<View>('analytics', 'intercompany_match').then(setV).catch(() => setV(null)); }, []);
  if (!v || !v.pair_count) return null;

  return (
    <div id="intercompany-match">
      <Card title={<><NewTag />Intercompany match</>} aside={<span className="muted small">
        {v.differing ? `${v.differing} of ${v.pair_count} pair${v.pair_count === 1 ? '' : 's'} do not agree` : 'All pairs agree'}
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          What {v.self.name} and your other companies each say is owed between them, from invoices and bills. Shown only because you are an owner or admin of both.
        </p>
        <div className="stack">
          {v.pairs.map((p) => (
            <div key={p.other.id} className="stack" style={{ gap: 6 }}>
              <div>
                <b>{v.self.name} and {p.other.name}</b>{' '}
                <span className={`badge ${p.status === 'differs' ? 'warn' : ''}`}>{p.status === 'differs' ? 'Does not agree' : 'Agrees'}</span>{' '}
                <span className="muted small">{LINK[p.link]}</span>
              </div>
              {p.directions.map((d) => (
                <div key={d.seller.id} className="stack" style={{ gap: 4 }}>
                  <span className="small"><b>{d.seller.name} invoices {d.buyer.name}</b></span>
                  {d.balances.map((b) => (
                    <span key={b.currency} className="small">
                      {d.seller.name} says {money(b.seller_says, b.currency, 2)} is owed, {d.buyer.name} says {money(b.buyer_says, b.currency, 2)}
                      {Math.abs(b.difference) >= 0.01 ? ` (difference ${money(b.difference, b.currency, 2)})` : ' (agree)'}
                    </span>
                  ))}
                  {d.status === 'differs' && (
                    <button type="button" className="btn ghost small" onClick={() => setOpen(open === `${p.other.id}${d.seller.id}` ? null : `${p.other.id}${d.seller.id}`)}>
                      {open === `${p.other.id}${d.seller.id}` ? 'Hide documents' : `Show the ${d.counts.mismatched + d.counts.seller_only + d.counts.buyer_only} documents that differ`}
                    </button>
                  )}
                  {open === `${p.other.id}${d.seller.id}` && (
                    <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                      {d.mismatched.map((x) => (
                        <li key={`m${x.inum}${x.bnum}`}>
                          {x.kind === 'amount'
                            ? `Invoice ${x.inum} is ${money(x.iamt, x.icur, 2)} but bill ${x.bnum} is ${money(x.bamt, x.bcur, 2)}`
                            : `Invoice ${x.inum} still open ${money(x.iopn, x.icur, 2)}, bill ${x.bnum} open ${money(x.bopn, x.bcur, 2)} (paid on one side only)`}
                        </li>
                      ))}
                      {d.seller_only.map((x) => <li key={`s${x.number}`}>Invoice {x.number} ({formatDate(x.date)}, {money(x.open || x.amount, x.currency, 2)}) has no bill in {d.buyer.name}</li>)}
                      {d.buyer_only.map((x) => <li key={`b${x.number}`}>Bill {x.number} ({formatDate(x.date)}, {money(x.open || x.amount, x.currency, 2)}) has no invoice in {d.seller.name}</li>)}
                    </ul>
                  )}
                </div>
              ))}
              {p.register && p.register.status !== 'matched' && (
                <span className="muted small">The intercompany register and ledger accounts for this pair also differ (see Group reporting).</span>
              )}
            </div>
          ))}
        </div>
      </Card>
    </div>
  );
}
