// Clause playbook and clause check (migration 1598). Plain text comparison against the clause library, no AI.
import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';
import r from '@/styles/revenue.module.css';

export type PlaybookEntry = { fallback: string | null; red_lines: string | null; needs_approval: boolean; updated_at?: string; updated_by?: string | null };
export type Playbook = Record<string, PlaybookEntry>;

// The company's playbook, keyed by clause id. Null until it loads, and stays null if it can't
// (for example before the migration is applied), so callers can hide everything playbook-related.
export function usePlaybook() {
  const [playbook, setPlaybook] = useState<Playbook | null>(null);
  const load = () => rpc<Playbook>('revenue', 'clause_playbook').then(setPlaybook).catch(() => setPlaybook(null));
  useEffect(() => { load(); }, []);
  return { playbook, reload: load };
}

// One short line for the clause list.
export function playbookSummary(entry?: PlaybookEntry) {
  if (!entry) return null;
  const parts = [entry.fallback && 'fallback wording', entry.red_lines && 'red lines', entry.needs_approval && 'changes need approval'].filter(Boolean);
  return parts.length ? `Playbook: ${parts.join(', ')}` : null;
}

export function PlaybookModal({ clause, entry, onClose, onSaved }: {
  clause: { id: string; title: string; body: string }; entry?: PlaybookEntry; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({ fallback: entry?.fallback || '', red_lines: entry?.red_lines || '', needs_approval: entry?.needs_approval || false });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_clause_playbook', { p_clause: clause.id, p_data: form });
      toast.success('Playbook saved', { detail: clause.title });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title={`Playbook: ${clause.title}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small" style={{ marginTop: 0 }}>
          What your team may agree to when the other side asks to change this clause. The clause check on each contract uses it.
        </p>
        <details>
          <summary className="small">Your standard wording</summary>
          <pre className={r.paper} style={{ marginTop: 8 }}>{clause.body}</pre>
        </details>
        <label>Wording you can accept instead
          <textarea rows={5} maxLength={20000} value={form.fallback} onChange={(e) => setForm({ ...form, fallback: e.target.value })}
            placeholder="For example: Each party's total liability is capped at twice the fees paid in the last 12 months." />
        </label>
        <p className="muted small">You can use the same {'{{name}}'} values as the clause. If this wording is in a contract, the check shows “Fallback used” instead of “Changed”.</p>
        <label>Never accept
          <textarea rows={3} maxLength={5000} value={form.red_lines} onChange={(e) => setForm({ ...form, red_lines: e.target.value })}
            placeholder="For example: Unlimited liability. Indemnities without a cap." />
        </label>
        <label className={r.check}><input type="checkbox" checked={form.needs_approval} onChange={(e) => setForm({ ...form, needs_approval: e.target.checked })} /> Flag it when this clause is changed or removed, so an owner or admin looks before approving</label>
        <p className="muted small">Leave everything empty to remove the playbook for this clause.</p>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

type Status = 'standard' | 'fallback' | 'details' | 'changed' | 'missing';
type CheckedClause = {
  n: number; clause_id: string; title: string; category: string; status: Status; standard: string; current: string | null;
  fallback: string | null; red_lines: string | null; needs_approval: boolean; attention: boolean;
};
type Check = { template: string | null; clauses: CheckedClause[]; counts: Partial<Record<Status, number>>; attention: number };

const STATUS: Record<Status, { label: string; line: string; flag: string }> = {
  standard: { label: 'Standard', line: '', flag: d.flagGood },
  fallback: { label: 'Fallback used', line: 'Uses the wording your playbook accepts instead.', flag: d.flagGood },
  details: { label: 'Details differ', line: 'Standard wording, but a date, name or amount in the text is not the same as this contract’s details.', flag: d.flagWarn },
  changed: { label: 'Changed', line: 'The wording is not your standard clause.', flag: d.flagWarn },
  missing: { label: 'Missing', line: 'Neither the clause heading nor its wording is in the text.', flag: d.flagBad },
};

// Card on a contract made from a template: how its text compares with the standard clauses.
// Hidden for contracts without a template, and if the check can't load.
export function ClauseCheck({ contractId, version }: { contractId: string; version: number }) {
  const [data, setData] = useState<Check | null>(null);
  const [open, setOpen] = useState<number | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Check>('revenue', 'contract_clause_check', { p_contract: contractId })
      .then((res) => { if (live) setData(res); })
      .catch(() => { if (live) setData(null); });
    return () => { live = false; };
  }, [contractId, version]);

  if (!data || !data.template || data.clauses.length === 0) return null;
  const differ = data.clauses.filter((c) => c.status !== 'standard');
  const standard = data.counts.standard || 0;

  return (
    <section className={`card no-print ${data.attention ? d.attention : ''}`} aria-labelledby="clause-check">
      <div className={r.between}>
        <h3 id="clause-check" className={r.title}>Clause check <span className="muted small">Compared with the template {data.template}</span></h3>
      </div>
      {data.attention > 0 && (
        <p className={`${d.flag} ${d.flagWarn}`} style={{ margin: 0 }}><Icon name="warn" size={14} />
          {data.attention === 1 ? 'One clause your playbook flags was changed or removed.' : `${data.attention} clauses your playbook flags were changed or removed.`} An owner or admin should look before approving.</p>
      )}
      <p className="small" style={{ margin: 0 }}>
        {differ.length === 0 ? `All ${standard} clauses match your standard wording.` : `${standard} of ${data.clauses.length} clauses match your standard wording.`}
      </p>
      {differ.length > 0 && (
        <ul className={d.attentionList} style={{ marginTop: 'var(--s-2)' }}>
          {differ.map((c) => (
            <li key={c.clause_id} style={{ display: 'block' }}>
              <span className={`${d.flag} ${STATUS[c.status].flag}`}>{STATUS[c.status].label}</span>{' '}
              <strong>{c.n}. {c.title}</strong>
              {c.attention && <span className={`${d.flag} ${d.flagWarn}`}> · needs approval</span>}
              <div className="muted small">{STATUS[c.status].line}</div>
              <button type="button" className={`small ${d.linkButton}`} aria-expanded={open === c.n} onClick={() => setOpen(open === c.n ? null : c.n)}>
                {open === c.n ? 'Hide' : 'Compare'}
              </button>
              {open === c.n && (
                <div className={r.stack} style={{ marginTop: 6 }}>
                  <div><div className="muted small">Your standard wording</div><pre className={r.paper}>{c.standard}</pre></div>
                  {c.current && <div><div className="muted small">In this contract</div><pre className={r.paper}>{c.current}</pre></div>}
                  {c.fallback && c.status !== 'fallback' && <div><div className="muted small">Your playbook accepts instead</div><pre className={r.paper}>{c.fallback}</pre></div>}
                  {c.red_lines && <p className="small" style={{ margin: 0 }}><strong>Never accept:</strong> {c.red_lines}</p>}
                </div>
              )}
            </li>
          ))}
        </ul>
      )}
      <p className="muted small" style={{ margin: 0 }}>A plain text comparison with your clause library. Set fallback wording and red lines under Clauses and templates.</p>
    </section>
  );
}
