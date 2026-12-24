import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { REPLY_KINDS, type ReplyKind, replyDraft } from '@/lib/discoveryFinder';
import useSubmit from '@/lib/useSubmit';
import { type Replies, type Reply, message } from './types';

const HOT: (ReplyKind | null)[] = ['interested', 'question'];
const rank = (r: Reply) => (HOT.includes(r.kind) ? 0 : r.kind === 'unsubscribe' ? 1 : 2);
const when = (v: string) => new Date(v).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' });

// Answers to Discovery outreach, sorted by rules. A person reads, corrects, and sends every answer.
export default function ReplyList({ canEdit, onChanged }: { canEdit: boolean; onChanged: () => void }) {
  const [data, setData] = useState<Replies | null>(null);
  const [error, setError] = useState('');
  const [all, setAll] = useState(false);
  const [link, setLink] = useState<string | null>(null);   // null until the saved one arrives; a reload keeps what is being typed
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const work = useSubmit();

  const load = useCallback(async () => {
    try { const r = await rpc<Replies>('discovery', 'replies'); setData(r); setLink((l) => l ?? (r.booking_link || '')); setError(''); }
    catch (err) { setError(message(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  if (error) return <ErrorNotice title="Replies didn’t load" message={error} onRetry={load} />;
  if (!data) return <Skeleton height={160} />;

  const booking = data.booking_link || (data.booking_path ? `${window.location.origin}${data.booking_path}` : '');
  const open = data.replies.filter((r) => !r.handled);
  const shown = [...(all ? data.replies : open)].sort((a, b) => rank(a) - rank(b) || b.at.localeCompare(a.at));

  const act = (r: Reply, action: string, kind?: string) => work.run(async () => {
    try {
      await rpc('discovery', 'reply_action', { p_email: r.email, p_action: action, p_kind: kind || null });
      if (action === 'opt_out') toast.success(`${r.address} won’t be emailed again`);
      if (action === 'carry_on') toast.success('Back in the sequence', { detail: 'The next email is prepared in 3 days.' });
      if (action === 'sort') setDrafts(({ [r.email]: _old, ...rest }) => rest);
      await load(); onChanged();
    } catch (err) { toast.error('Not changed', { detail: message(err) }); }
  });
  const optOut = async (r: Reply) => {
    if (await confirmDialog(`Stop emailing ${r.address}? They come off every sequence and marketing list.`, { confirmLabel: 'Stop emailing' })) act(r, 'opt_out');
  };
  const copy = async (text: string) => {
    try { await navigator.clipboard.writeText(text); toast.success('Copied', { detail: 'Paste it into your answer.' }); }
    catch { toast.error('Couldn’t copy', { detail: 'Select the text and copy it yourself.' }); }
  };
  const saveLink = () => work.run(async () => {
    try { await rpc('discovery', 'save_booking_link', { p_link: link }); toast.success('Booking link saved'); setLink(null); await load(); }
    catch (err) { toast.error('Not saved', { detail: message(err) }); }
  });

  return (
    <>
      <Card title="Replies" aside={data.replies.length > open.length
        ? <button className="small ghost" onClick={() => setAll(!all)}>{all ? 'Only open' : `Show all ${data.replies.length}`}</button> : undefined}>
        {shown.length === 0 ? (
          <EmptyState compact icon="inbox" title={data.replies.length ? 'Every reply is dealt with' : 'No replies yet'}
            line={data.replies.length ? 'New ones show here as they arrive.' : 'Answers to emails you send to Discovery companies show here, sorted by what they say.'} />
        ) : (
          <div className="stack" style={{ gap: 20 }}>
            {shown.map((r) => {
              const kind = REPLY_KINDS.find((k) => k.id === r.kind);
              const draft = drafts[r.email] ?? replyDraft(r.kind, r.person, r.company || '', booking);
              return (
                <section key={r.email} className="stack" style={{ gap: 8 }} aria-label={`Reply from ${r.person}`}>
                  <div className="form-actions" style={{ marginTop: 0, justifyContent: 'space-between' }}>
                    <span>
                      <Link href={`/dashboard/crm/contact/${r.contact}`}><strong>{r.person}</strong></Link>
                      {r.company && r.company !== r.person && <span className="muted"> {r.company}</span>} <span className={`badge ${kind?.badge || ''}`}>{kind?.label || 'Read and decide'}</span>
                      {r.opted_out && <> <span className="badge inactive">Won’t be emailed</span></>}
                      <div className="muted small">{when(r.at)} · {r.address}{r.segment ? ` · ${r.segment}` : ''}</div>
                    </span>
                    {canEdit && (
                      <select aria-label={`What ${r.person} said`} value={r.kind || ''} style={{ width: 'auto' }} disabled={work.busy} onChange={(e) => act(r, 'sort', e.target.value)}>
                        {!r.kind && <option value="">Choose…</option>}
                        {REPLY_KINDS.map((k) => <option key={k.id} value={k.id}>{k.label}</option>)}
                      </select>
                    )}
                  </div>
                  {r.text ? <p style={{ margin: 0, whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{r.text}</p>
                    : <p className="muted" style={{ margin: 0 }}>{r.source === 'gmail' || r.source === 'outlook' ? 'This answer is in your mailbox. Read it there, then choose what it says.' : 'We don’t have the text of this answer. Choose what it says.'}</p>}
                  {canEdit && !r.handled && (draft || drafts[r.email] !== undefined) && (
                    <textarea aria-label={`Draft answer to ${r.person}`} rows={5} value={draft} onChange={(e) => setDrafts({ ...drafts, [r.email]: e.target.value })} />
                  )}
                  {canEdit && (
                    <div className="form-actions" style={{ marginTop: 0 }}>
                      {!r.handled && draft && <button className="small primary" onClick={() => copy(draft)}>Copy answer</button>}
                      {!r.handled && r.source === 'inbox' && <Link className="button small" href="/dashboard/crm/inbox">Open inbox</Link>}
                      {r.kind === 'out_of_office' && r.source === 'inbox' && !r.opted_out && <button className="small" disabled={work.busy} onClick={() => act(r, 'carry_on')}>Carry on the sequence</button>}
                      {!r.opted_out && (r.kind === 'unsubscribe' || r.kind === 'not_interested') && <button className="small" disabled={work.busy} onClick={() => optOut(r)}>Stop emailing them</button>}
                      <button className="small ghost" disabled={work.busy} onClick={() => act(r, r.handled ? 'reopen' : 'done')}>{r.handled ? 'Open again' : 'Done'}</button>
                    </div>
                  )}
                </section>
              );
            })}
          </div>
        )}
      </Card>
      <Card title="Booking link for your answers">
        <div className="form-actions" style={{ marginTop: 0 }}>
          <input aria-label="Booking link" value={link ?? ''} disabled={!canEdit} maxLength={500} style={{ maxWidth: 420 }}
            placeholder={data.booking_path ? `${window.location.origin}${data.booking_path}` : 'https://'} onChange={(e) => setLink(e.target.value)} />
          {canEdit && <button disabled={work.busy || (link ?? '') === (data.booking_link || '')} onClick={saveLink}>Save</button>}
        </div>
        <p className="muted small">{data.booking_path ? 'Leave it empty to use your ErpJoy booking page.' : 'Drafts ask for a day and time until you add a link here or set up a service in Scheduler.'}</p>
      </Card>
    </>
  );
}
