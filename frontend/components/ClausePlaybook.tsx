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

export type Limit = { what?: string; unit: 'days' | 'months' | 'years' | 'percent' | 'times' | 'amount'; better: 'lower' | 'higher'; preferred: number | string; fallback?: number | string };
export type PlaybookEntry = {
  fallback: string | null; red_lines: string | null; needs_approval: boolean; updated_at?: string; updated_by?: string | null;
  limits?: Limit[]; match_words?: string | null; required?: boolean; approver_id?: string | null;
};
const UNITS: Limit['unit'][] = ['days', 'months', 'years', 'percent', 'times', 'amount'];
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
  const parts = [entry.fallback && 'fallback wording', entry.red_lines && 'red lines', entry.limits?.length && 'number limits', entry.approver_id && 'named approver', entry.needs_approval && 'changes need approval'].filter(Boolean);
  return parts.length ? `Playbook: ${parts.join(', ')}` : null;
}

export function PlaybookModal({ clause, entry, members, onClose, onSaved }: {
  clause: { id: string; title: string; body: string }; entry?: PlaybookEntry; members?: { id: string; name: string; role: string }[]; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({ fallback: entry?.fallback || '', red_lines: entry?.red_lines || '', needs_approval: entry?.needs_approval || false });
  const [rules, setRules] = useState({ limits: (entry?.limits || []) as Limit[], match_words: entry?.match_words || '', required: entry?.required || false, approver_id: entry?.approver_id || '' });
  const hadRules = !!(entry?.limits?.length || entry?.match_words || entry?.required || entry?.approver_id);
  const hasRules = rules.limits.length > 0 || !!rules.match_words.trim() || rules.required || !!rules.approver_id;
  const setLimit = (i: number, patch: Partial<Limit>) => setRules({ ...rules, limits: rules.limits.map((l, k) => (k === i ? { ...l, ...patch } : l)) });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_clause_playbook', { p_clause: clause.id, p_data: form });
      if (hasRules || hadRules) await rpc('revenue', 'save_clause_limits', { p_clause: clause.id, p_data: rules });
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
        <fieldset style={{ border: 0, padding: 0, margin: 'var(--s-3) 0 0' }}>
          <legend className="small"><strong>Numbers to check</strong> <span className="muted">e.g. payment days, liability cap months, late interest %</span></legend>
          {rules.limits.map((l, i) => (
            <div key={i} className={r.row} style={{ flexWrap: 'wrap', alignItems: 'end', marginBottom: 6 }}>
              <label className="small">What<input value={l.what || ''} maxLength={80} onChange={(e) => setLimit(i, { what: e.target.value })} placeholder="Payment terms" /></label>
              <label className="small">Unit<select value={l.unit} onChange={(e) => setLimit(i, { unit: e.target.value as Limit['unit'] })}>{UNITS.map((u) => <option key={u}>{u}</option>)}</select></label>
              <label className="small">Better is<select value={l.better} onChange={(e) => setLimit(i, { better: e.target.value as Limit['better'] })}><option value="lower">lower</option><option value="higher">higher</option></select></label>
              <label className="small">Our position<input type="number" min={0} step="any" required value={l.preferred} onChange={(e) => setLimit(i, { preferred: e.target.value })} style={{ width: 90 }} /></label>
              <label className="small">Fallback<input type="number" min={0} step="any" value={l.fallback ?? ''} onChange={(e) => setLimit(i, { fallback: e.target.value })} style={{ width: 90 }} /></label>
              <button type="button" className="ghost small" onClick={() => setRules({ ...rules, limits: rules.limits.filter((_, k) => k !== i) })}>Remove</button>
            </div>
          ))}
          {rules.limits.length < 10 && <button type="button" className="small" onClick={() => setRules({ ...rules, limits: [...rules.limits, { unit: 'days', better: 'lower', preferred: '' }] })}>Add a number</button>}
          <p className="muted small">Within our position is green, up to the fallback is amber, past it is red.</p>
          <label className="small">Words that find this clause in the other side’s contract
            <input value={rules.match_words} maxLength={500} onChange={(e) => setRules({ ...rules, match_words: e.target.value })} placeholder="limitation of liability, liable" />
          </label>
          <label className={r.check}><input type="checkbox" checked={rules.required} onChange={(e) => setRules({ ...rules, required: e.target.checked })} /> Every contract must have this clause (red when missing)</label>
          {members && members.length > 0 && (
            <label className="small">When this clause is red, also ask
              <select value={rules.approver_id} onChange={(e) => setRules({ ...rules, approver_id: e.target.value })}>
                <option value="">No one extra</option>
                {members.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}
              </select>
            </label>
          )}
        </fieldset>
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
