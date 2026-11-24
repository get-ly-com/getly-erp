import { FormEvent, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import type { Card, Option } from '@/lib/spend';
import useSubmit from '@/lib/useSubmit';

// Category rules for card charges: "merchant contains X → category", optionally on one card, within an amount
// range, and optionally posted straight away. Rules only; no AI.

export type Rule = { id: string; match_text: string; card_id: string | null; min_amount: number | null; max_amount: number | null;
  category_id: string; category: string; auto_post: boolean; hits: number };
export type RuleDraft = { id: string | null; match_text: string; card_id: string; min_amount: string; max_amount: string; category_id: string; auto_post: boolean };
export const NEW_RULE: RuleDraft = { id: null, match_text: '', card_id: '', min_amount: '', max_amount: '', category_id: '', auto_post: false };

// "UBER *TRIP 8812" → "uber trip": a sensible starting text for a rule made from a charge
export const ruleTextFor = (merchant: string) => merchant.toLowerCase().replace(/[^a-z]+/g, ' ').trim().split(' ').slice(0, 2).join(' ');

export default function SpendCategoryRules({ rules, cards, categories, draft, setDraft, onSaved }: {
  rules: Rule[]; cards: Card[]; categories: Option[]; draft: RuleDraft | null; setDraft: (d: RuleDraft | null) => void; onSaved: () => Promise<void>;
}) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  useEffect(() => setError(''), [draft?.id]);
  const cardName = Object.fromEntries(cards.map((c) => [c.id, `${c.name} ••${c.last4}`]));

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!draft) return;
    return run(async () => {
      try {
        const { id, ...data } = draft;
        const out = await rpc<{ applied: number; posted: number }>('spend', 'save_category_rule', { p_rule: id, p_data: data, p_apply: true });
        toast.success('Rule saved', { detail: out.applied ? `${out.applied} open charge${out.applied > 1 ? 's' : ''} categorised${out.posted ? `, ${out.posted} posted` : ''}` : undefined });
        setDraft(null);
        await onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = (r: Rule) => run(async () => {
    try { await rpc('spend', 'delete_category_rule', { p_rule: r.id }); toast.success('Rule deleted'); await onSaved(); } catch (err: any) { setError(err.message); }
  });

  return (
    <div className="card" id="category-rules">
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
        <h2 style={{ margin: 0 }}>Category rules</h2>
        {!draft && <button type="button" className="ghost small" onClick={() => setDraft(NEW_RULE)}>Add a rule</button>}
      </div>
      <p className="muted small">New charges get their category from a rule. With no rule, the category this merchant was posted to last time is suggested. You still post them, unless the rule says to post straight away.</p>
      {error && <p className="error" role="alert">{error}</p>}

      {draft && (
        <form onSubmit={save} style={{ display: 'grid', gap: 10, margin: '12px 0' }}>
          <div style={{ display: 'grid', gap: 10, gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))' }}>
            <label>Merchant contains<input required minLength={2} maxLength={80} value={draft.match_text} onChange={(e) => setDraft({ ...draft, match_text: e.target.value })} placeholder="uber" /></label>
            <label>Category
              <select required value={draft.category_id} onChange={(e) => setDraft({ ...draft, category_id: e.target.value })}>
                <option value="">Choose…</option>
                {categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </label>
            <label>Card
              <select value={draft.card_id} onChange={(e) => setDraft({ ...draft, card_id: e.target.value })}>
                <option value="">Any card</option>
                {cards.map((c) => <option key={c.id} value={c.id}>{c.name} ••{c.last4}</option>)}
              </select>
            </label>
            <label>From amount (optional)<input type="number" min="0" step="0.01" value={draft.min_amount} onChange={(e) => setDraft({ ...draft, min_amount: e.target.value })} /></label>
            <label>Up to amount (optional)<input type="number" min="0" step="0.01" value={draft.max_amount} onChange={(e) => setDraft({ ...draft, max_amount: e.target.value })} /></label>
          </div>
          <label className="check"><input type="checkbox" checked={draft.auto_post} onChange={(e) => setDraft({ ...draft, auto_post: e.target.checked })} /> Post these to the books straight away</label>
          <div style={{ display: 'flex', gap: 8 }}>
            <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save rule'}</button>
            <button type="button" className="ghost" onClick={() => setDraft(null)}>Cancel</button>
          </div>
        </form>
      )}

      {rules.length > 0 ? (
        <div className="table-wrap"><table>
          <thead><tr><th>Merchant contains</th><th>Category</th><th>Applies to</th><th className="num">Used</th><th /></tr></thead>
          <tbody>{rules.map((r) => (
            <tr key={r.id}>
              <td>“{r.match_text}”</td>
              <td>{r.category}{r.auto_post ? <div className="muted small">Posted straight away</div> : null}</td>
              <td className="small">{r.card_id ? cardName[r.card_id] || 'One card' : 'Any card'}
                {r.min_amount !== null || r.max_amount !== null ? <div className="muted">{r.min_amount !== null ? `from ${money(r.min_amount)}` : ''}{r.min_amount !== null && r.max_amount !== null ? ' ' : ''}{r.max_amount !== null ? `up to ${money(r.max_amount)}` : ''}</div> : null}</td>
              <td className="num">{r.hits}</td>
              <td className="num" style={{ whiteSpace: 'nowrap' }}>
                <button type="button" className="ghost small" disabled={busy} onClick={() => setDraft({ id: r.id, match_text: r.match_text, card_id: r.card_id || '', min_amount: r.min_amount === null ? '' : String(r.min_amount), max_amount: r.max_amount === null ? '' : String(r.max_amount), category_id: r.category_id, auto_post: r.auto_post })}>Edit</button>
                <button type="button" className="ghost small" disabled={busy} onClick={() => remove(r)}>Delete</button>
              </td>
            </tr>
          ))}</tbody>
        </table></div>
      ) : !draft && <p className="muted small">No rules yet. Use “Always” next to a charge to make one from it.</p>}
    </div>
  );
}
