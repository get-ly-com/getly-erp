import { useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { perHot } from '@/lib/discoveryFinder';
import useSubmit from '@/lib/useSubmit';
import { type Segment, message, money } from './types';

type Draft = { id: string | null; name: string; who: string };

export default function Segments({ segments, canEdit, busy, onFind, onChanged }: {
  segments: Segment[]; canEdit: boolean; busy: boolean; onFind: (ask: string, segment: string | null) => void; onChanged: () => void;
}) {
  const [draft, setDraft] = useState<Draft | null>(null);
  const work = useSubmit();
  const named = segments.some((s) => s.id);
  const shown = segments.filter((s) => s.id || (named && s.found > 0));

  const act = (what: () => Promise<unknown>, title: string) => work.run(async () => {
    try { await what(); setDraft(null); onChanged(); }
    catch (err) { toast.error(title, { detail: message(err) }); }
  });
  const save = (d: Draft, active?: boolean) => act(() => rpc('discovery', 'save_segment', { p_segment: d.id, p_data: { name: d.name, who: d.who, active } }), 'Not saved');
  const remove = async (s: Segment) => {
    if (await confirmDialog(`Remove ${s.name}? Its companies stay in Discovery without a segment.`)) act(() => rpc('discovery', 'remove_segment', { p_segment: s.id }), 'Not removed');
  };

  return (
    <Card title="Segments" aside="Which kind of customer answers, and what each one costs to reach">
      {shown.length === 0 ? (
        <EmptyState compact icon="lead" title="No segments yet" line="Read your website under Ideal customer to get suggestions, or add one yourself." />
      ) : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Segment</th><th className="num">Found</th><th className="num">With email</th><th className="num">Emailed</th><th className="num">Replied</th><th className="num">Interested</th><th className="num">Research cost</th><th className="num">Cost per interested</th></tr></thead>
            <tbody>
              {shown.map((s) => {
                const each = perHot(s.spent, s.hot);
                return (
                  <tr key={s.id || 'none'}>
                    <td className="wrap" style={{ minWidth: 220 }}><strong>{s.name}</strong> {!s.active && <span className="badge inactive">Paused</span>}<div className="muted small">{s.who}</div>
                      {canEdit && s.id && <div className="row-actions" style={{ flexWrap: 'wrap', justifyContent: 'flex-start', marginTop: 6 }}>
                      {s.active && <button className="small" disabled={busy || work.busy} onClick={() => onFind('', s.id)}>Find companies</button>}
                      <button className="small ghost" disabled={work.busy} onClick={() => setDraft({ id: s.id, name: s.name, who: s.who })}>Edit</button>
                      <button className="small ghost" disabled={work.busy} onClick={() => save(s, !s.active)}>{s.active ? 'Pause' : 'Resume'}</button>
                      <button className="small ghost" disabled={work.busy} onClick={() => remove(s)}>Remove</button>
                    </div>}
                    </td>
                    <td className="num">{s.found}</td><td className="num">{s.with_email}</td><td className="num">{s.emailed}</td><td className="num">{s.replied}</td><td className="num">{s.hot}</td>
                    <td className="num">{money(s.spent)}</td>
                    <td className="num">{each === null ? '–' : money(each)}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      {named && <p className="muted small">Interested counts replies that show interest or ask a question. Research cost is what the searches cost, not staff time or email.</p>}
      {canEdit && !draft && <div className="form-actions"><button onClick={() => setDraft({ id: null, name: '', who: '' })}>Add a segment</button></div>}
      {canEdit && draft && (
        <div className="stack" style={{ gap: 12, marginTop: 12 }}>
          <label style={{ maxWidth: 360 }}>Name<input maxLength={80} value={draft.name} onChange={(e) => setDraft({ ...draft, name: e.target.value })} placeholder="Dental clinics" /></label>
          <label>Which companies are in it<textarea rows={2} maxLength={600} value={draft.who} onChange={(e) => setDraft({ ...draft, who: e.target.value })} placeholder="Dental clinics in the UAE with 5 to 50 staff and two or more branches" /></label>
          <div className="form-actions">
            <button className="primary" disabled={work.busy || !draft.name.trim() || !draft.who.trim()} onClick={() => save(draft)}>Save segment</button>
            <button className="ghost" onClick={() => setDraft(null)}>Cancel</button>
          </div>
        </div>
      )}
    </Card>
  );
}
