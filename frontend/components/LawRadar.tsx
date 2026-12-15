import NewTag from '@/components/NewTag';
import { Fragment, useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Tax and law radar (5480): dated rules from the verified country packs for every country the company works in
// (e-invoicing phases and waves, provider deadlines, start dates, tax rates that change), for the next 3 years and the
// last 90 days, with whether each applies from the company's own revenue. Owners are warned 90, 30 and 7 days before.
// Nothing is invented: a planned mandate with no date on file is shown as exactly that. Hides until 5480 is applied.

type Applies = 'yes' | 'no' | 'check' | 'optional';
type Item = {
  key: string; country: string; country_name: string; area: string; date: string | null; days: number | null;
  title: string; detail: string; applies: Applies; why: string; source?: string; penalties?: string[] | null; acked: boolean;
};
type Country = { country: string; name: string; status: string; verified_by: string | null; updated_at: string; sources: number };
type View = { can_act: boolean; base: string; items: Item[]; countries: Country[] };

const APPLIES: Record<Applies, { label: string; badge: string }> = {
  yes: { label: 'Applies to you', badge: 'failed' },
  check: { label: 'Check', badge: 'pending' },
  optional: { label: 'Optional', badge: 'draft' },
  no: { label: 'Not you', badge: 'paid' }
};
const when = (i: Item) => i.days == null ? 'No date yet'
  : i.days < 0 ? `${formatDate(i.date!)} (${-i.days} days ago)` : i.days === 0 ? 'Today' : `${formatDate(i.date!)} (in ${i.days} days)`;

export default function LawRadar() {
  const [v, setV] = useState<View | null>(null);
  const [showAll, setShowAll] = useState(false);
  const [open, setOpen] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => {
    rpc<View>('core', 'radar_view').then(setV).catch(() => setV(null));
  }, []);
  useEffect(load, [load]);

  if (!v) return null;
  const shown = v.items.filter((i) => showAll || i.applies !== 'no');
  const hidden = v.items.length - shown.length;
  const mine = v.items.filter((i) => i.applies === 'yes' && (i.days ?? 0) >= 0);

  const ack = async (i: Item, task: boolean) => {
    setBusy(true);
    try {
      await rpc('core', 'radar_ack', { p_key: i.key, p_task: task });
      toast.success(task ? 'Added to your to-do list' : 'Marked as seen');
      load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    } finally { setBusy(false); }
  };

  return (
    <section id="radar" className="card">
      <div className="row" style={{ justifyContent: 'space-between' }}>
        <strong><NewTag />Tax and law radar</strong>
        <span className="muted small">{mine.length ? `${mine.length} coming that applies to you` : 'Nothing coming that applies to you'}</span>
      </div>
      <p className="muted" style={{ marginTop: 4 }}>
        Rule changes on file for your countries over the next 3 years, checked against your own books. Owners get a reminder 90, 30 and 7 days before.
      </p>

      {shown.length === 0 ? <p className="muted">No dated changes on file for your countries.</p> : (
        <div className="table-wrap"><table>
          <thead><tr><th>When</th><th>Country</th><th>What</th><th>You</th><th /></tr></thead>
          <tbody>{shown.map((i) => (
            <Fragment key={i.key}>
              <tr style={{ opacity: i.acked ? 0.65 : 1, cursor: 'pointer' }} onClick={() => setOpen(open === i.key ? null : i.key)}>
                <td className="small">{when(i)}</td>
                <td>{i.country_name}</td>
                <td>{i.title}<div className="muted small">{i.area}</div></td>
                <td><span className={`badge ${APPLIES[i.applies].badge}`}>{APPLIES[i.applies].label}</span></td>
                <td className="small muted">{i.acked ? 'Seen' : open === i.key ? '▴' : '▾'}</td>
              </tr>
              {open === i.key && (
                <tr><td colSpan={5}>
                  <p style={{ margin: '4px 0' }}>{i.detail}</p>
                  <p className="muted small" style={{ margin: '4px 0' }}>{i.why}</p>
                  {i.penalties && i.penalties.length > 0 && (
                    <details><summary className="small">Penalties on file</summary><ul className="small">{i.penalties.map((p) => <li key={p}>{p}</li>)}</ul></details>
                  )}
                  {i.source && <p className="small" style={{ margin: '4px 0' }}><a href={i.source} target="_blank" rel="noreferrer noopener">Official notice</a></p>}
                  {v.can_act && !i.acked && (
                    <p style={{ display: 'flex', gap: 8 }}>
                      <button type="button" className="button small" disabled={busy} onClick={() => ack(i, true)}>Add a to-do</button>
                      <button type="button" className="button small ghost" disabled={busy} onClick={() => ack(i, false)}>Mark as seen</button>
                    </p>
                  )}
                </td></tr>
              )}
            </Fragment>
          ))}</tbody>
        </table></div>
      )}
      {hidden > 0 && (
        <p><button type="button" className="ghost small" onClick={() => setShowAll(!showAll)}>
          {showAll ? 'Hide what doesn’t apply' : `Show ${hidden} that don’t apply to you`}
        </button></p>
      )}
      <p className="muted small" style={{ margin: 0 }}>
        From ErpJoy’s country packs: {v.countries.map((c) => `${c.name} (${c.status}, ${c.sources} sources, updated ${formatDate(c.updated_at)})`).join('; ')}.
        Not legal advice: confirm with your adviser before acting.
      </p>
    </section>
  );
}
