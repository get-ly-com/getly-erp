import { useCallback, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import Skeleton from '@/components/Skeleton';
import { productFor } from '@/lib/nav';
import { Activity, Area, TempLink, describe, deviceName, when } from '@/lib/tempAccess';
import s from '@/styles/tempAccess.module.css';

const PAGE = 100;

// '/dashboard/crm/contacts' reads "Opened CRM: contacts in their browser", or that it was refused when the area isn't theirs
const pageLine = (path: string, link: TempLink, areas: Area[]) => {
  const key = productFor(path)?.key;
  const words = path.replace('/dashboard/', '').replace(/\[.*?\]/g, 'one record').split('/').map((w) => w.replace(/-/g, ' '));
  if (!link.areas.some((a) => a === key)) return `Tried to open a page they don't have: ${words.join(', ')}`;
  const name = areas.find((a) => a.key === key)?.name || words[0];
  return words.length > 1 ? `Opened ${name}: ${words.slice(1).join(', ')} in their browser` : `Opened ${name} in their browser`;
};

// Everything that happened on one link, newest first
export default function TempAccessActivity({ link, areas, load, onClose }: {
  link: TempLink; areas: Area[]; load: (id: string, before: number | null, changes: boolean) => Promise<Activity[]>; onClose: () => void;
}) {
  const [rows, setRows] = useState<Activity[] | null>(null);
  const [changes, setChanges] = useState(false);
  const [more, setMore] = useState(false);
  const [error, setError] = useState('');

  const fetchRows = useCallback(async (before: number | null) => {
    try {
      const next = await load(link.id, before, changes);
      setRows((now) => (before && now ? [...now, ...next] : next));
      setMore(next.length === PAGE);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [link.id, changes, load]);
  useEffect(() => { setRows(null); fetchRows(null); }, [fetchRows]);

  return (
    <Modal title={`Activity: ${link.name}`} onClose={onClose} wide>
      <div className="stack" style={{ gap: 12 }}>
        <label className={s.row}><input type="checkbox" checked={changes} onChange={(e) => setChanges(e.target.checked)} /> Hide pages and lists they only looked at</label>
        {error && <p className="error" role="alert">{error}</p>}
        {!rows && !error && <Skeleton height={160} />}
        {rows && (
          <div className={s.scroll}>
            <ul className={s.log}>
              {rows.map((a) => (
                <li key={a.id}>
                  <time dateTime={a.at}>{when(a.at)}</time>
                  <div className={a.kind === 'change' ? s.changed : undefined}>
                    {a.kind === 'page' ? pageLine(a.what || '', link, areas) : describe(a, areas)}
                    {(a.by || a.ip || (a.kind === 'opened' && a.device)) && <small>{[a.by && `by ${a.by}`, a.ip, a.kind === 'opened' && deviceName(a.device)].filter(Boolean).join(' · ')}</small>}
                  </div>
                </li>
              ))}
            </ul>
            {more && <button type="button" className="ghost small look" onClick={() => fetchRows(rows[rows.length - 1].id)}>Show older</button>}
          </div>
        )}
      </div>
    </Modal>
  );
}
