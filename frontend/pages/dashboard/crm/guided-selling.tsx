import { useRouter } from 'next/router';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import GuideSetup, { Guide } from '@/components/GuideSetup';
import QuoteForm from '@/components/QuoteForm';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Selling guide (migration 8261): ask the customer a few questions, get the items that fit with the reasons,
// and start a draft quote with the ones you pick. Rules only: each answer adds or takes away points from items.

export default function GuidedSelling() {
  return <AppShell><GuidedSellingApp /></AppShell>;
}

type Why = { question: string; answer: string; points: number; reason: string };
type Pick = { item_id: string; name: string; price: number | null; score: number; why: Why[] };

function GuidedSellingApp() {
  const router = useRouter();
  const [guide, setGuide] = useState<Guide | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'ask' | 'setup'>('ask');
  const [answers, setAnswers] = useState<Record<string, string>>({});
  const [picks, setPicks] = useState<Pick[] | null>(null);
  const [chosen, setChosen] = useState<Record<string, boolean>>({});
  const [quoting, setQuoting] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setGuide(await rpc<Guide>('crm', 'guide_get'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const recommend = () => run(async () => {
    const given = Object.fromEntries(Object.entries(answers).filter(([, v]) => v));
    if (!Object.keys(given).length) { toast.error('Answer at least one question'); return; }
    try {
      const r = await rpc<{ items: Pick[] }>('crm', 'guide_recommend', { p_answers: given });
      setPicks(r.items);
      setChosen(Object.fromEntries(r.items.slice(0, 5).map((p) => [p.item_id, true])));
    } catch (err: any) { toast.error(err.message); }
  });

  const startOver = () => { setAnswers({}); setPicks(null); setChosen({}); };

  const head = (
    <div className="page-head"><div>
      <h1>Selling guide</h1>
      <p className="muted">Ask the customer a few questions and see which items fit them, with the reason for each. Pick the ones you want and start a quote.</p>
    </div></div>
  );
  if (error) return <div className="stack"><CrmNav />{head}<ErrorNotice title="The selling guide didn’t load" message={error} onRetry={load} /></div>;
  if (!guide) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={5} columns={3} /></div>;

  const selected = (picks || []).filter((p) => chosen[p.item_id]);
  const lines = selected.map((p) => ({ item_id: p.item_id, description: p.name, quantity: '1', unit_price: p.price == null ? '' : String(p.price), discount: '0', tax_rate_id: '' }));

  return (
    <div className="stack">
      <CrmNav />
      {head}
      {guide.can_edit && (
        <div className="row" role="tablist" style={{ gap: 8 }}>
          <button role="tab" aria-selected={tab === 'ask'} className={tab === 'ask' ? 'primary' : ''} onClick={() => setTab('ask')}>Ask the customer</button>
          <button role="tab" aria-selected={tab === 'setup'} className={tab === 'setup' ? 'primary' : ''} onClick={() => setTab('setup')}>Set up questions and rules</button>
        </div>
      )}

      {tab === 'setup' && guide.can_edit ? <GuideSetup guide={guide} onChanged={load} /> : guide.questions.length === 0 ? (
        <EmptyState title="No questions yet"
          line={guide.can_edit ? 'Open “Set up questions and rules” to write the questions you ask customers and which items each answer points to.'
            : 'An owner or admin needs to set up the questions first.'} />
      ) : (
        <>
          <div className="card stack">
            <h2>Questions</h2>
            {guide.questions.map((q) => (
              <label key={q.id}>{q.question}{' '}
                <select value={answers[q.id] || ''} onChange={(e) => setAnswers({ ...answers, [q.id]: e.target.value })}>
                  <option value="">Not asked</option>
                  {q.answers.map((a) => <option key={a} value={a}>{a}</option>)}
                </select>
              </label>
            ))}
            <div className="row" style={{ gap: 8 }}>
              <button className="primary" disabled={busy} aria-busy={busy || undefined} onClick={recommend}>{busy ? 'Working it out…' : 'Show what fits'}</button>
              <button onClick={startOver}>Start over</button>
            </div>
          </div>

          {picks && (picks.length === 0 ? (
            <EmptyState title="Nothing matches these answers" line="No rule points to an item for these answers. Try other answers, or add rules in the set-up." />
          ) : (
            <div className="card stack">
              <h2>What fits this customer</h2>
              <div className="table-wrap"><table>
                <thead><tr><th>Add</th><th>Item</th><th className="num">Price</th><th className="num">Fit</th><th>Why?</th></tr></thead>
                <tbody>{picks.map((p) => (
                  <tr key={p.item_id}>
                    <td><input type="checkbox" aria-label={`Add ${p.name}`} checked={!!chosen[p.item_id]}
                      onChange={(e) => setChosen({ ...chosen, [p.item_id]: e.target.checked })} /></td>
                    <td>{p.name}</td>
                    <td className="num">{p.price == null ? '—' : money(p.price)}</td>
                    <td className="num">{p.score} points</td>
                    <td><ul className="small" style={{ margin: 0, paddingLeft: 16 }}>{p.why.map((w, i) => (
                      <li key={i}><span className={w.points < 0 ? 'text-danger' : ''}>{w.points > 0 ? '+' : ''}{w.points}</span>{' '}
                        {w.reason} <span className="muted">({w.question}: {w.answer})</span></li>
                    ))}</ul></td>
                  </tr>
                ))}</tbody>
              </table></div>
              <div><button className="primary" disabled={!selected.length} onClick={() => setQuoting(true)}>
                Start a quote with {selected.length} item{selected.length === 1 ? '' : 's'}
              </button></div>
            </div>
          ))}
        </>
      )}

      {quoting && (
        <QuoteForm initial={{ line_items: lines }} onClose={() => setQuoting(false)}
          onSaved={(saved: any) => {
            const id = typeof saved === 'string' ? saved : saved?.id;
            toast.success('Draft quote saved');
            if (id) router.push(`/dashboard/crm/quote/${id}`);
          }} />
      )}
    </div>
  );
}
