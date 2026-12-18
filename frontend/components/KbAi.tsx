// Opt-in AI for knowledge base pages: summarise, explain simply, ask the page a question, draft from an outline.
// AI is off unless the company switched it on in Settings → AI (core.ai_status here; the server route checks again
// through aiFor, which also meters and caps). When it is off the buttons are replaced by a line saying how to turn it on.
// Answers are always labelled as AI and never go into a page until the person presses the accept button.
import Link from 'next/link';
import { ReactNode, useEffect, useState } from 'react';
import { cleanHtml } from '@/components/DocsUi';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import d from '@/styles/docs.module.css';

type AiState = { on: boolean; canManage: boolean } | null;

let cached: Promise<AiState> | null = null;
export function useAiStatus(): AiState {
  const [state, setState] = useState<AiState>(null);
  useEffect(() => {
    cached = cached || rpc<any>('core', 'ai_status')
      .then((s) => ({ on: !!s?.mode && s.mode !== 'off', canManage: !!s?.can_manage }))
      .catch(() => ({ on: false, canManage: false }));
    let live = true;
    cached.then((s) => { if (live) setState(s); });
    return () => { live = false; };
  }, []);
  return state;
}

async function askAi(body: Record<string, unknown>): Promise<string> {
  const [{ data: session }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const r = await fetch('/api/docs/kb-ai', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, ...body })
  });
  const json = await r.json().catch(() => null);
  if (!r.ok) {
    if (r.status === 403) cached = null;
    throw new Error(json?.error || 'The AI answer did not work.');
  }
  return cleanHtml(String(json?.html || ''));
}

function AiOff({ canManage }: { canManage: boolean }) {
  return (
    <p className="muted" style={{ margin: 0 }}>
      AI help (summaries, simple explanations, questions, drafts) is off for your company.{' '}
      {canManage ? <>Turn it on in <Link href="/dashboard/setup/ai">Settings → AI</Link>.</> : 'Ask the owner or an admin to turn it on in Settings → AI.'}
    </p>
  );
}

function AiAnswer({ title, html, actions }: { title: string; html: string; actions: ReactNode }) {
  return (
    <section className="card" aria-label={title} style={{ borderStyle: 'dashed' }}>
      <p style={{ margin: '0 0 6px' }}><strong>{title}</strong> <span className="muted">· Written by AI. Check it before you rely on it.</span></p>
      <div className={d.prose} dangerouslySetInnerHTML={{ __html: html }} />
      <div className={d.inlineActions}>{actions}</div>
    </section>
  );
}

// ---------- On a page: summarise, explain simply, ask a question ----------

export function PageAi({ page, body, canEdit, onSaved }: {
  page: { id: string; title: string; version: number }; body: string | null; canEdit: boolean; onSaved: () => void;
}) {
  const ai = useAiStatus();
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState('');
  const [answer, setAnswer] = useState<{ kind: 'summarise' | 'simplify' | 'ask'; html: string } | null>(null);
  const [question, setQuestion] = useState('');
  const [error, setError] = useState('');

  useEffect(() => { setAnswer(null); setError(''); setQuestion(''); }, [page.id]);

  if (!ai) return null;
  const run = async (kind: 'summarise' | 'simplify' | 'ask') => {
    setBusy(kind); setError('');
    try { setAnswer({ kind, html: await askAi({ action: kind, page: page.id, question }) }); }
    catch (err: any) { setError(err.message); }
    finally { setBusy(''); }
  };

  // Accepting puts the AI text at the top of the page as a new version (History can undo it)
  const accept = async () => {
    if (!answer || body === null) return;
    setBusy('save');
    try {
      const heading = answer.kind === 'summarise' ? 'Summary' : 'In simple words';
      await rpc('docs', 'kb_save', { p_page: page.id, p_data: { title: page.title, version: page.version, body_html: cleanHtml(`<h3>${heading}</h3>${answer.html}<hr>`) + body } });
      toast.success(`${heading} added to the top of the page`);
      setAnswer(null);
      onSaved();
    } catch (err: any) { setError(err.message); }
    finally { setBusy(''); }
  };

  return (
    <div className={d.section}>
      {!open ? (
        <button type="button" className="small" onClick={() => setOpen(true)}>AI help{ai.on ? '' : ' (off)'}</button>
      ) : !ai.on ? (
        <AiOff canManage={ai.canManage} />
      ) : (
        <div className="stack">
          <div className={d.inlineActions}>
            <button type="button" className="small" disabled={!!busy} onClick={() => run('summarise')}>{busy === 'summarise' ? 'Summarising…' : 'Summarise this page'}</button>
            <button type="button" className="small" disabled={!!busy} onClick={() => run('simplify')}>{busy === 'simplify' ? 'Rewriting…' : 'Explain simply'}</button>
          </div>
          <form className={d.inlineActions} onSubmit={(e) => { e.preventDefault(); run('ask'); }}>
            <input aria-label="Ask this page a question" placeholder="Ask this page a question" maxLength={500} value={question}
              onChange={(e) => setQuestion(e.target.value)} style={{ flex: 1 }} />
            <button type="submit" className="small" disabled={!!busy || question.trim().length < 3}>{busy === 'ask' ? 'Asking…' : 'Ask'}</button>
          </form>
          {error && <p className="notice" role="alert">{error}</p>}
          {answer && (
            <AiAnswer title={answer.kind === 'summarise' ? 'AI summary' : answer.kind === 'simplify' ? 'AI: in simple words' : 'AI answer from this page'} html={answer.html}
              actions={<>
                {canEdit && answer.kind !== 'ask' && <button type="button" className="small primary" disabled={!!busy} onClick={accept}>{busy === 'save' ? 'Adding…' : 'Add to the top of the page'}</button>}
                <button type="button" className="small" onClick={() => setAnswer(null)}>Discard</button>
              </>} />
          )}
        </div>
      )}
    </div>
  );
}

// ---------- In the editor: draft from an outline ----------

export function DraftAi({ title, onInsert }: { title: string; onInsert: (html: string) => void }) {
  const ai = useAiStatus();
  const [open, setOpen] = useState(false);
  const [outline, setOutline] = useState('');
  const [busy, setBusy] = useState(false);
  const [draft, setDraft] = useState('');
  const [error, setError] = useState('');
  if (!ai) return null;

  const run = async () => {
    setBusy(true); setError('');
    try { setDraft(await askAi({ action: 'draft', title, outline })); }
    catch (err: any) { setError(err.message); }
    finally { setBusy(false); }
  };

  return (
    <div className="stack" style={{ gap: 8 }}>
      {!open ? (
        <div><button type="button" className="small" onClick={() => setOpen(true)}>Draft from an outline (AI{ai.on ? '' : ', off'})</button></div>
      ) : !ai.on ? (
        <AiOff canManage={ai.canManage} />
      ) : (
        <>
          <label>Outline <span className="muted">(headings or points, one per line)</span>
            <textarea rows={5} maxLength={8000} value={outline} onChange={(e) => setOutline(e.target.value)}
              placeholder={'Who this is for\nSteps to raise a purchase order\nWho approves and the limits\nCommon mistakes'} />
          </label>
          <div className={d.inlineActions}>
            <button type="button" className="small" disabled={busy || outline.trim().length < 3} onClick={run}>{busy ? 'Drafting…' : 'Write a draft'}</button>
            <button type="button" className="small" onClick={() => { setOpen(false); setDraft(''); }}>Close</button>
          </div>
          {error && <p className="notice" role="alert">{error}</p>}
          {draft && (
            <AiAnswer title="AI draft" html={draft} actions={<>
              <button type="button" className="small primary" onClick={() => { onInsert(draft); setDraft(''); setOpen(false); }}>Put the draft in the page</button>
              <button type="button" className="small" onClick={() => setDraft('')}>Discard</button>
            </>} />
          )}
        </>
      )}
    </div>
  );
}
