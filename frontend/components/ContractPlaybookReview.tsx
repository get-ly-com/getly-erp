// Playbook review (migration 8530): each clause graded green / amber / red against the company's playbook,
// on the contract's current text. "Use our wording" adds a tracked change (8520) instead of editing the text.
// Rules only: wording, "never accept" phrases and number limits (days, months, %, amounts). No AI.
import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { errorText } from '@/lib/revenue';
import d from '@/styles/docs.module.css';
import r from '@/styles/revenue.module.css';

type Grade = 'green' | 'amber' | 'red';
type Item = {
  clause_id: string; title: string; grade: Grade; reason: string | null; passage: string | null; ours: string | null; fallback: string | null;
  numbers: { what: string | null; unit: string; found: number; preferred: number; fallback: number | null; grade: Grade }[];
  approver: string | null; can_fix: boolean;
};
type Review = { items: Item[]; counts: Record<Grade, number> };

const GRADE: Record<Grade, { label: string; flag: string }> = {
  green: { label: 'Our position', flag: d.flagGood },
  amber: { label: 'Fallback', flag: d.flagWarn },
  red: { label: 'Off playbook', flag: d.flagBad },
};
const ORDER: Grade[] = ['red', 'amber', 'green'];

export default function ContractPlaybookReview({ contractId, version, status, canEdit, refresh, onChange }: {
  contractId: string; version: number; status: string; canEdit: boolean; refresh: number; onChange: () => void;
}) {
  const [data, setData] = useState<Review | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [busy, setBusy] = useState<string | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Review>('revenue', 'contract_playbook_review', { p_contract: contractId })
      .then((res) => { if (live) setData(res); })
      .catch(() => { if (live) setData(null); });
    return () => { live = false; };
  }, [contractId, version, refresh]);

  if (!data || data.items.length === 0) return null;
  const off = data.items.filter((i) => i.grade !== 'green').sort((a, b) => ORDER.indexOf(a.grade) - ORDER.indexOf(b.grade));
  const ended = ['terminated', 'expired'].includes(status);

  const fix = async (item: Item, which: 'ours' | 'fallback') => {
    setBusy(item.clause_id + which);
    try {
      await rpc('revenue', 'contract_playbook_fix', { p_contract: contractId, p_clause: item.clause_id, p_which: which });
      toast.success(which === 'ours' ? 'Our wording suggested' : 'Our fallback suggested',
        { detail: `${item.title}: shown as a tracked change to accept or reject.` });
      onChange();
    } catch (e) { toast.error('Couldn’t suggest that', { detail: errorText(e) }); }
    setBusy(null);
  };

  return (
    <section className={`card no-print ${data.counts.red ? d.attention : ''}`} aria-labelledby="playbook-review">
      <h3 id="playbook-review" className={r.title}>Playbook review</h3>
      <p className="small" style={{ margin: 0 }}>
        {ORDER.filter((g) => data.counts[g]).map((g) => <span key={g} className={`${d.flag} ${GRADE[g].flag}`} style={{ marginRight: 8 }}>{data.counts[g]} {GRADE[g].label.toLowerCase()}</span>)}
      </p>
      {off.length === 0 && <p className="small" style={{ marginBottom: 0 }}>Every clause your playbook covers is at your position.</p>}
      {off.length > 0 && (
        <ul className={d.attentionList} style={{ marginTop: 'var(--s-2)' }}>
          {off.map((i) => (
            <li key={i.clause_id} style={{ display: 'block' }}>
              <span className={`${d.flag} ${GRADE[i.grade].flag}`}>{GRADE[i.grade].label}</span> <strong>{i.title}</strong>
              <div className="small">{i.reason}</div>
              {i.grade === 'red' && i.approver && <div className="muted small">{i.approver} will be added to the approvals when this is sent.</div>}
              <div className={r.row} style={{ marginTop: 4, flexWrap: 'wrap' }}>
                {canEdit && !ended && i.can_fix && <button className="small primary" disabled={!!busy} onClick={() => fix(i, 'ours')}>Use our wording</button>}
                {canEdit && !ended && i.fallback && i.grade === 'red' && <button className="small" disabled={!!busy} onClick={() => fix(i, 'fallback')}>Use our fallback</button>}
                <button type="button" className={`small ${d.linkButton}`} aria-expanded={open === i.clause_id} onClick={() => setOpen(open === i.clause_id ? null : i.clause_id)}>
                  {open === i.clause_id ? 'Hide' : 'Compare'}
                </button>
              </div>
              {open === i.clause_id && (
                <div className={r.stack} style={{ marginTop: 6 }}>
                  {i.passage ? <div><div className="muted small">In this contract</div><pre className={r.paper}>{i.passage}</pre></div>
                    : <p className="small" style={{ margin: 0 }}>Not in this contract. Our wording would be added at the end.</p>}
                  {i.ours && <div><div className="muted small">Our wording</div><pre className={r.paper}>{i.ours}</pre></div>}
                  {i.fallback && <div><div className="muted small">Our fallback</div><pre className={r.paper}>{i.fallback}</pre></div>}
                  {i.numbers.length > 0 && (
                    <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                      {i.numbers.map((n, k) => <li key={k}>{n.what || n.unit}: {n.found} {n.unit} (ours {n.preferred}{n.fallback != null ? `, fallback ${n.fallback}` : ''})</li>)}
                    </ul>
                  )}
                </div>
              )}
            </li>
          ))}
        </ul>
      )}
      <p className="muted small" style={{ margin: 0 }}>Checked by rules against your clause playbook: wording, phrases you never accept and number limits. Set them under Clauses and templates.</p>
    </section>
  );
}
