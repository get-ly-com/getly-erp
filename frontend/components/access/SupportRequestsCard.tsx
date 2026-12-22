import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { SupportAsk, SupportState, accessApi } from '@/lib/access';
import { COMPANY_SUPPORT_LABEL } from '@/lib/platformAdmin';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';

const time = (iso: string) => new Date(iso).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });

// ErpJoy staff cannot look inside this company unless an owner or admin says yes.
// Shows requests waiting for an answer, a view running now (with End now), and what was decided before.
export default function SupportRequestsCard() {
  const [state, setState] = useState<SupportState | null>(null);
  const [error, setError] = useState('');
  const [deciding, setDeciding] = useState<{ ask: SupportAsk; approve: boolean } | null>(null);
  const load = useCallback(() => accessApi.support()
    .then((next) => { setState(next); setError(''); })
    .catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);
  const { busy, run } = useSubmit();

  const act = (fn: () => Promise<unknown>, done: string) => run(async () => {
    try { await fn(); toast.success(done); } catch (err: any) { toast.error(err.message); }
    await load();
  });
  const decide = (note: string) => {
    if (!deciding) return;
    const { ask, approve } = deciding;
    setDeciding(null);
    act(() => accessApi.supportDecide(ask.id, approve, note.trim()), approve ? 'Approved. They can open it once, within 24 hours.' : 'Refused');
  };

  if (error) return <ErrorNotice title="ErpJoy support requests didn’t load" message={error} onRetry={load} />;
  if (!state) return null;
  const waiting = state.requests.filter((r) => r.status === 'pending');
  const past = state.requests.filter((r) => r.status !== 'pending');

  return (
    <section className="card" aria-labelledby="erpjoy-support-title">
      <h2 id="erpjoy-support-title" style={{ marginTop: 0 }}>ErpJoy support access</h2>
      <p className="muted small">ErpJoy staff can look inside your company only if you approve. They can read but not change anything, for the minutes you agreed, and each visit is listed in the Log.</p>

      {state.active && (
        <div className={a.rule} role="status">
          <span className="badge pending">looking now</span>
          <strong>{state.active.who || 'ErpJoy support'}</strong>
          <span className="muted small">{state.active.reason} · ends at {time(state.active.ends_at)}</span>
          <button type="button" className="small danger" disabled={busy} onClick={() => act(() => accessApi.supportEnd(), 'Their view has ended')}>End now</button>
        </div>
      )}

      {waiting.map((r) => (
        <div key={r.id} className={a.rule}>
          <span className="badge pending">asks to look inside</span>
          <strong>{r.who || 'ErpJoy support'}</strong>
          <span className="muted small">{r.reason} · read-only for {r.minutes} min · asked {formatDate(r.created_at)}</span>
          <button type="button" className="small primary" disabled={busy} onClick={() => setDeciding({ ask: r, approve: true })}>Approve<span className="sr-only"> request from {r.who}</span></button>
          <button type="button" className="small ghost" disabled={busy} onClick={() => setDeciding({ ask: r, approve: false })}>Refuse<span className="sr-only"> request from {r.who}</span></button>
        </div>
      ))}

      {!state.active && waiting.length === 0 && <p className="small" style={{ margin: 0 }}>Nobody is waiting for your answer.</p>}
      {past.length > 0 ? (
        <details>
          <summary className="muted small">Past requests, last 90 days ({past.length})</summary>
          {past.map((r) => (
            <div key={r.id} className={a.rule}>
              <span className="muted small">
                {formatDate(r.created_at)} · {r.who || 'ErpJoy support'} · {r.reason} · {r.minutes} min · {COMPANY_SUPPORT_LABEL[r.status]}
                {r.note ? ` · note: “${r.note}”` : ''}
              </span>
            </div>
          ))}
        </details>
      ) : <p className="muted small" style={{ margin: 0 }}>No past requests in the last 90 days.</p>}

      {deciding && (
        <PlatformAskModal
          title={deciding.approve ? 'Let ErpJoy support look inside?' : 'Refuse this request?'}
          line={deciding.approve
            ? `${deciding.ask.who || 'ErpJoy support'} will be able to read your company’s records for ${deciding.ask.minutes} minutes. They cannot change anything, and you can end the visit at any time.`
            : `${deciding.ask.who || 'ErpJoy support'} will not be able to look inside. They can ask again.`}
          fields={[{ key: 'note', label: 'Note to ErpJoy', placeholder: deciding.approve ? 'For example: only look at the invoices' : 'For example: please call us first' }]}
          validate={(v) => v.note.length > 500 ? { note: 'Keep the note under 500 characters.' } : null}
          confirm={deciding.approve ? 'Approve' : 'Refuse'} danger={!deciding.approve}
          onSubmit={(v) => decide(v.note)} onClose={() => setDeciding(null)}
        />
      )}
    </section>
  );
}
