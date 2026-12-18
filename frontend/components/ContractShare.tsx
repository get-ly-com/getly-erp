import { FormEvent, useCallback, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import { day, errorText } from '@/lib/revenue';
import r from '@/styles/revenue.module.css';

// "Shared with the other side" on a contract's page (migration 8510). A member sends one person on the other
// side a link (/c/<token>). They read, comment, suggest new wording and say they're ready to sign; every move
// shows here and in the activity list, and the owner gets an alert. Signing itself is the existing E-sign flow.

type Share = {
  id: string; email: string; name: string | null; version: number; can_comment: boolean; can_suggest: boolean; can_sign: boolean;
  expires_at: string; revoked_at: string | null; verified_at: string | null; first_opened_at: string | null; last_opened_at: string | null;
  ready_at: string | null; created_at: string; live: boolean; stale: boolean;
};
type Comment = {
  id: string; share_id: string; kind: 'comment' | 'suggestion'; anchor: string | null; suggestion: string | null; body: string;
  author_kind: 'internal' | 'external'; author_name: string; resolved_at: string | null; created_at: string;
  status?: 'open' | 'accepted' | 'rejected';
};
type List = { shares: Share[]; comments: Comment[] };

function shareState(s: Share): [string, string] {
  if (s.revoked_at) return ['', 'Stopped'];
  if (!s.live) return ['', 'Ran out'];
  if (s.ready_at) return ['paid', 'Ready to sign'];
  if (s.first_opened_at) return ['sent', `Opened ${day(s.last_opened_at || s.first_opened_at)}`];
  return ['', 'Not opened yet'];
}

export default function ContractShare({ contractId, canEdit, hasText, refresh = 0, onChange }: { contractId: string; canEdit: boolean; hasText: boolean; refresh?: number; onChange?: () => void }) {
  const [data, setData] = useState<List | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState(false);
  const [made, setMade] = useState<{ url: string; emailed: boolean } | null>(null);
  const [reply, setReply] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    try { setData(await rpc<List>('docs', 'contract_share_list', { p_contract: contractId })); setError(''); } catch (e) { setError(errorText(e)); }
  }, [contractId]);
  useEffect(() => { load(); }, [load, refresh]);

  const act = async (fn: () => Promise<unknown>, done: string) => {
    setBusy(true);
    try { await fn(); toast.success(done); await load(); onChange?.(); } catch (e) { toast.error('That didn’t work', { detail: errorText(e) }); }
    setBusy(false);
  };

  const stop = async (s: Share) => {
    if (!(await confirmDialog(`Stop the link for ${s.email}? It stops working straight away.`))) return;
    act(() => rpc('docs', 'contract_share_revoke', { p_share: s.id }), 'Link stopped');
  };
  const send = (s: Share) => {
    const text = (reply[s.id] || '').trim();
    if (!text) return;
    act(async () => { await rpc('docs', 'contract_comment_add', { p_share: s.id, p_body: text }); setReply((cur) => ({ ...cur, [s.id]: '' })); }, 'Reply sent');
  };
  const resolve = (c: Comment) => act(() => rpc('docs', 'contract_comment_resolve', { p_comment: c.id, p_resolved: !c.resolved_at }), c.resolved_at ? 'Opened again' : 'Marked resolved');

  const shares = data?.shares || [];
  const open_ = (data?.comments || []).filter((c) => c.author_kind === 'external' && (c.kind === 'suggestion' ? c.status === 'open' : !c.resolved_at)).length;

  return (
    <section className="card no-print">
      <div className={r.between}>
        <h3 className={r.title}>Shared with the other side {open_ > 0 && <span className="badge sent">{open_} to answer</span>}</h3>
        {canEdit && <button className="small" disabled={!hasText} title={hasText ? undefined : 'Write the contract text first'} onClick={() => { setMade(null); setOpen(true); }}>Share with other side</button>}
      </div>
      {error && <p className="error small">{error}</p>}
      {data && shares.length === 0 && <p className="muted">Not shared yet. Send the other side a link: they can read, comment, suggest changes and say they’re ready to sign, with no account.</p>}
      {shares.map((s) => {
        const [tone, label] = shareState(s);
        const comments = (data?.comments || []).filter((c) => c.share_id === s.id);
        const STATUS: Record<string, string> = { open: 'waiting for you', accepted: 'accepted', rejected: 'not taken' };
        return (
          <div key={s.id} style={{ borderTop: '1px solid var(--border)', paddingTop: 'var(--s-3)', marginTop: 'var(--s-3)' }}>
            <div className={r.between}>
              <div>
                <strong>{s.name ? `${s.name} · ` : ''}{s.email}</strong> <span className={`badge ${tone}`}>{label}</span>
                <div className="muted small">Shared {day(s.created_at)} (version {s.version}) · {s.live ? `works until ${day(s.expires_at)}` : 'no longer works'}{s.verified_at ? ' · email confirmed' : ''}</div>
                {s.stale && s.live && <div className="small">The text has changed since you shared it. They still see the old text; share again to send the new one.</div>}
                {s.ready_at && <div className="small">Ready to sign since {day(s.ready_at)}. Use Send for e-signature above.</div>}
              </div>
              {canEdit && s.live && <button className="small ghost" disabled={busy} onClick={() => stop(s)}>Stop link</button>}
            </div>
            {comments.map((c) => (
              <div key={c.id} style={{ margin: '8px 0 0 12px', opacity: c.resolved_at ? 0.6 : 1 }}>
                <div className="small"><strong>{c.author_name}</strong> <span className="muted">· {day(c.created_at)}{c.resolved_at ? ' · resolved' : ''}</span>
                  {canEdit && c.author_kind === 'external' && c.kind === 'comment' && <button className="ghost small" disabled={busy} onClick={() => resolve(c)} style={{ marginLeft: 8 }}>{c.resolved_at ? 'Reopen' : 'Resolve'}</button>}
                </div>
                {c.kind === 'suggestion' && <div className="small"><del>{c.anchor}</del> → <ins>{c.suggestion || '(delete)'}</ins> <span className={`badge ${c.status === 'accepted' ? 'paid' : c.status === 'open' ? 'sent' : ''}`}>{STATUS[c.status || 'open']}</span></div>}
                {c.kind === 'comment' && c.anchor && <div className="muted small">On: “{c.anchor}”</div>}
                {c.body && <div className="small" style={{ whiteSpace: 'pre-wrap' }}>{c.body}</div>}
              </div>
            ))}
            {canEdit && (comments.length > 0 || s.live) && (
              <div className={r.row} style={{ marginTop: 8 }}>
                <input aria-label={`Reply to ${s.email}`} style={{ flex: 1, minWidth: 0 }} maxLength={4000} placeholder="Reply (they see it on their link and get an email)"
                  value={reply[s.id] || ''} onChange={(e) => setReply((cur) => ({ ...cur, [s.id]: e.target.value }))} onKeyDown={(e) => { if (e.key === 'Enter') send(s); }} />
                <button className="small" disabled={busy || !(reply[s.id] || '').trim()} onClick={() => send(s)}>Reply</button>
              </div>
            )}
          </div>
        );
      })}
      {open && (made
        ? <ShareMade made={made} onClose={() => setOpen(false)} />
        : <ShareForm contractId={contractId} onClose={() => setOpen(false)} onMade={async (m) => { setMade(m); await load(); onChange?.(); }} />)}
    </section>
  );
}

function ShareForm({ contractId, onClose, onMade }: { contractId: string; onClose: () => void; onMade: (m: { url: string; emailed: boolean }) => void }) {
  const [form, setForm] = useState({ email: '', name: '', days: 14, comment: true, suggest: true, sign: true, message: '' });
  const [busy, setBusy] = useState(false);
  const set = (k: keyof typeof form, v: unknown) => setForm((cur) => ({ ...cur, [k]: v }));
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    try {
      const out = await rpc<{ path: string; emailed: boolean }>('docs', 'contract_share_create', {
        p_contract: contractId, p_email: form.email, p_name: form.name, p_days: Number(form.days),
        p_can_comment: form.comment, p_can_suggest: form.suggest, p_can_sign: form.sign, p_message: form.message
      });
      onMade({ url: `${window.location.origin}${out.path}`, emailed: out.emailed });
    } catch (err) { toast.error('Could not share', { detail: errorText(err) }); }
    setBusy(false);
  };
  return (
    <Modal title="Share with the other side" onClose={onClose}>
      <form onSubmit={submit} className={r.stack}>
        <label>Their email<input type="email" required maxLength={200} value={form.email} onChange={(e) => set('email', e.target.value)} autoFocus /></label>
        <label>Their name (optional)<input maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
        <label>Message (optional)<textarea maxLength={2000} rows={3} value={form.message} onChange={(e) => set('message', e.target.value)} /></label>
        <label>Link works for
          <select value={form.days} onChange={(e) => set('days', Number(e.target.value))}>
            {[3, 7, 14, 30, 60, 90].map((d) => <option key={d} value={d}>{d} days</option>)}
          </select>
        </label>
        <fieldset style={{ border: 0, padding: 0 }}>
          <legend className="small">They can</legend>
          <label className="check"><input type="checkbox" checked={form.comment} onChange={(e) => set('comment', e.target.checked)} /> Comment</label>
          <label className="check"><input type="checkbox" checked={form.suggest} onChange={(e) => set('suggest', e.target.checked)} /> Suggest new wording</label>
          <label className="check"><input type="checkbox" checked={form.sign} onChange={(e) => set('sign', e.target.checked)} /> Say they’re ready to sign</label>
        </fieldset>
        <p className="muted small">They see the text as it is now. Before writing anything they confirm their email with a code. You can stop the link at any time.</p>
        <div className={r.row}>
          <button type="submit" className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Sharing…' : 'Share and email the link'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function ShareMade({ made, onClose }: { made: { url: string; emailed: boolean }; onClose: () => void }) {
  const copy = async () => {
    try { await navigator.clipboard.writeText(made.url); toast.success('Link copied'); } catch { toast.error('Copy didn’t work', { detail: 'Select the link and copy it.' }); }
  };
  return (
    <Modal title="Link ready" onClose={onClose}>
      <div className={r.stack}>
        <p>{made.emailed ? 'We emailed them the link.' : 'Email isn’t connected for this company, so nothing was sent. Copy the link and send it yourself.'}</p>
        <input readOnly value={made.url} aria-label="Shared link" onFocus={(e) => e.target.select()} />
        <p className="muted small">This is the only time the full link is shown. Anyone with it can read the contract until it runs out or you stop it.</p>
        <div className={r.row}>
          <button className="primary" onClick={copy}>Copy link</button>
          <button onClick={onClose}>Done</button>
        </div>
      </div>
    </Modal>
  );
}
