import { useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { errorText } from '@/components/admin/AdminKit';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { AppError, AppErrors, ERROR_KIND, ErrorList, reach, watchApi } from '@/lib/platformWatch';
import a from '@/styles/access.module.css';

const LISTS: [ErrorList, string][] = [['open', 'To look at'], ['fixed', 'Fixed'], ['ignored', 'Ignored']];
const SPANS = [[1, 'Last 24 hours'], [7, 'Last 7 days'], [30, 'Last 30 days'], [90, 'Last 90 days']] as const;
const EMPTY: Record<ErrorList, string> = {
  open: 'Nothing has broken for anyone in this time. Errors show up here by themselves.',
  fixed: 'Errors you mark as fixed are kept here. One that comes back in a newer release returns to the first list.',
  ignored: 'Errors you choose to ignore are kept here, and you get no messages about them.'
};
type Ask = { error: AppError; list: ErrorList };

// Problems > Errors. What broke for real people, the widest first.
export default function ErrorInbox() {
  const [list, setList] = useState<ErrorList>('open');
  const [days, setDays] = useState(7);
  const [data, setData] = useState<AppErrors | null>(null);
  const [error, setError] = useState('');
  const [ask, setAsk] = useState<Ask | null>(null);
  const latest = useRef(0);

  const load = useCallback(async () => {
    const mine = ++latest.current;   // a slow answer for another list must not replace this one
    setError('');
    try {
      const next = await watchApi.errors(list, days);
      if (mine === latest.current) setData(next);
    } catch (err) { if (mine === latest.current) setError(errorText(err)); }
  }, [list, days]);
  useEffect(() => { setData(null); load(); }, [load]);

  return (
    <div className="stack">
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 12, alignItems: 'center', justifyContent: 'space-between' }}>
        <div className="tabs" role="radiogroup" aria-label="Which errors">
          {LISTS.map(([key, text]) => (
            <button key={key} type="button" role="radio" aria-checked={list === key} className={list === key ? 'active' : ''} onClick={() => setList(key)}>
              {text}{data ? ` (${data.counts[key]})` : ''}
            </button>
          ))}
        </div>
        <select aria-label="Time" value={days} onChange={(e) => setDays(Number(e.target.value))} style={{ width: 'auto' }}>
          {SPANS.map(([n, text]) => <option key={n} value={n}>{text}</option>)}
        </select>
      </div>
      {error && <ErrorNotice title="We couldn’t load the errors" message={error} onRetry={load} />}
      {!data && !error && <SkeletonTable rows={5} />}
      {data && !data.rows.length && <EmptyState compact tone={list === 'open' ? 'done' : 'plain'} title={list === 'open' ? 'No errors' : 'Nothing here'} line={EMPTY[list]} />}
      {data?.rows.map((e) => <ErrorCard key={e.id} e={e} onAsk={(to) => setAsk({ error: e, list: to })} />)}
      {data?.rows.length === 100 && <p className="muted small">These are the 100 that reach the most people.</p>}
      {ask && <Decide ask={ask} onClose={() => setAsk(null)} onDone={(text) => { setAsk(null); toast.success(text); load(); }} />}
    </div>
  );
}

function ErrorCard({ e, onAsk }: { e: AppError; onAsk: (to: ErrorList) => void }) {
  const names = e.company_names || [];
  return (
    <article className={a.section} aria-label={e.message}>
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 10, alignItems: 'baseline' }}>
        <h2 style={{ margin: 0, overflowWrap: 'anywhere' }}>{e.message}</h2>
        <span className="badge">{ERROR_KIND[e.kind]}</span>
        {e.came_back && <span className="badge rejected">Came back</span>}
      </div>
      <p style={{ margin: 0 }}>{reach(e)}{names.length > 0 && `: ${names.join(', ')}${e.companies > names.length ? ' and others' : ''}`}.</p>
      <p className="muted small" style={{ margin: 0, overflowWrap: 'anywhere' }}>
        {e.page && <>On {e.page}. </>}
        {e.place && e.place !== e.page && !e.message.includes(e.place) && <>In {e.place}. </>}
        First seen {new Date(e.first_seen).toLocaleString()}{e.first_release && ` in release ${e.first_release}`}, last seen {new Date(e.last_seen).toLocaleString()}{e.last_release && e.last_release !== e.first_release && ` in release ${e.last_release}`}.
      </p>
      {e.note && <p className="small" style={{ margin: 0 }}>Your note: {e.note}</p>}
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
        {e.status === 'open' ? (
          <>
            <button type="button" className="primary" onClick={() => onAsk('fixed')}>Mark as fixed</button>
            <button type="button" onClick={() => onAsk('ignored')}>Ignore</button>
          </>
        ) : <button type="button" onClick={() => onAsk('open')}>Move back to the list</button>}
      </div>
    </article>
  );
}

const DECISION: Record<ErrorList, { title: string; line: string; confirm: string; done: string }> = {
  fixed: { title: 'Mark as fixed', line: 'It comes back by itself if someone sees it in a newer release.', confirm: 'Mark as fixed', done: 'Marked as fixed' },
  ignored: { title: 'Ignore this error', line: 'It is still counted, but you get no messages about it.', confirm: 'Ignore', done: 'Ignored' },
  open: { title: 'Move back to the list', line: 'You get a message again if it reaches three companies within two hours.', confirm: 'Move back', done: 'Moved back' }
};

function Decide({ ask, onDone, onClose }: { ask: Ask; onDone: (text: string) => void; onClose: () => void }) {
  const d = DECISION[ask.list];
  return (
    <PlatformAskModal title={d.title} line={d.line} confirm={d.confirm} onClose={onClose}
      fields={[{ key: 'note', label: 'Note', initial: ask.error.note || '' }]}
      validate={(v): Record<string, string> | null => (v.note.length > 500 ? { note: 'Keep it under 500 letters.' } : null)}
      onSubmit={async (v) => { await watchApi.setError(ask.error.id, ask.list, v.note.trim()); onDone(d.done); }} />
  );
}
