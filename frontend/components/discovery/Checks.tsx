import { useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import type { Check } from '@/lib/discoveryFinder';
import useSubmit from '@/lib/useSubmit';
import { type Answer, message } from './types';

const MAX = 5;
const LOOK = { yes: ['approved', 'Yes'], no: ['inactive', 'No'], unknown: ['', 'Not found'] } as const;

// The company's own yes/no questions, asked of every prospect's website
export function CheckQuestions({ checks, canEdit, onSaved }: { checks: Check[]; canEdit: boolean; onSaved: () => void }) {
  const [rows, setRows] = useState<string[]>(checks.length ? checks.map((c) => c.question) : ['']);
  const saving = useSubmit();
  const save = () => saving.run(async () => {
    try {
      await rpc('discovery', 'save_checks', { p_questions: rows });
      toast.success('Questions saved', { detail: 'Press “Check websites” on Prospects to answer them.' });
      onSaved();
    } catch (err) { toast.error('Not saved', { detail: message(err) }); }
  });
  return (
    <Card title="Questions to check for every company" aside={`Up to ${MAX}`}>
      <p className="muted" style={{ marginTop: 0 }}>Ask yes or no questions a company’s own website can answer. Each answer links to the page it came from. Changing a question clears its old answers.</p>
      <div className="stack" style={{ gap: 8 }}>
        {rows.map((q, i) => (
          <div key={i} className="form-actions" style={{ marginTop: 0 }}>
            <input aria-label={`Question ${i + 1}`} maxLength={200} disabled={!canEdit} value={q} style={{ flex: 1, minWidth: 0, width: 'auto' }}
              placeholder="Do they have more than one branch?" onChange={(e) => setRows(rows.map((r, n) => (n === i ? e.target.value : r)))} />
            {canEdit && <button className="small ghost" onClick={() => setRows(rows.filter((_, n) => n !== i))}>Remove</button>}
          </div>
        ))}
      </div>
      {canEdit && (
        <div className="form-actions">
          <button className="primary" disabled={saving.busy} onClick={save}>Save questions</button>
          {rows.length < MAX && <button onClick={() => setRows([...rows, ''])}>Add a question</button>}
        </div>
      )}
    </Card>
  );
}

export function CheckResults({ checks, answers }: { checks: Check[]; answers?: Record<string, Answer> }) {
  if (!answers) return null;
  return (
    <div className="stack" style={{ gap: 4, marginTop: 6 }}>
      {checks.filter((c) => answers[c.id]).map((c) => {
        const a = answers[c.id];
        const [badge, label] = LOOK[a.answer];
        return (
          <div key={c.id}>
            <span className={`badge ${badge}`}>{label}</span> {c.question}
            {a.note && <span className="muted"> {a.note}</span>}
            {a.url && <> <a href={a.url} target="_blank" rel="noopener noreferrer nofollow">See page</a></>}
          </div>
        );
      })}
    </div>
  );
}

export const passesAll = (checks: Check[], answers?: Record<string, Answer>) => checks.length > 0 && checks.every((c) => answers?.[c.id]?.answer === 'yes');
