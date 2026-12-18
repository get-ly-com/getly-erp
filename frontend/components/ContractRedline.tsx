import { ChangeEvent, ReactNode, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import { day, errorText } from '@/lib/revenue';
import { buildDocx, changesToSuggestions, readDocxFile, segments, toCodePoints, trimChange, type Suggestion } from '@/lib/redline';
import r from '@/styles/revenue.module.css';

// Tracked changes on a contract (migration 8520). Open suggestions from the other side's link, our own team and
// returned Word files are drawn into the text (red = out, green = in). Accept applies them and saves one new version;
// accepting only works in draft (moving back to draft restarts approvals). Word: download the text with every open
// change as a real Word tracked change, or upload a Word file someone edited with Track Changes on.

type Row = {
  id: string; kind: string; anchor: string | null; anchor_at: number | null; suggestion: string | null; body: string;
  author_name: string; source: 'link' | 'team' | 'word'; status: 'open' | 'accepted' | 'rejected'; created_at: string;
};

const MAX_ANCHOR = 1000;
const BATCH = 200;
const SOURCE: Record<Row['source'], string> = { link: 'their link', team: 'our team', word: 'Word file' };

function Change({ old, ins, n, active, onClick }: { old: string; ins: string; n: number; active: boolean; onClick: () => void }) {
  const t = trimChange(old, ins);
  return (
    <span role="button" tabIndex={0} onClick={onClick} onKeyDown={(e) => { if (e.key === 'Enter') onClick(); }}
      title={`Change ${n}`} style={{ outline: active ? '2px solid var(--accent, #2563eb)' : undefined, borderRadius: 3, cursor: 'pointer' }}>
      {t.before}
      {t.del && <del style={{ color: '#b91c1c', background: 'rgba(220,38,38,.08)' }}>{t.del}</del>}
      {t.ins && <ins style={{ color: '#047857', background: 'rgba(16,185,129,.12)', textDecoration: 'underline' }}>{t.ins}</ins>}
      {t.after}
      <sup className="muted" style={{ fontSize: 10, marginLeft: 1 }}>{n}</sup>
    </span>
  );
}

export default function ContractRedline({ contractId, title, body, status, canEdit, refresh, onChange, fallback }: {
  contractId: string; title: string; body: string; status: string; canEdit: boolean; refresh: number; onChange: () => void; fallback: ReactNode;
}) {
  const [rows, setRows] = useState<Row[] | null>(null);
  const [busy, setBusy] = useState(false);
  const [active, setActive] = useState<string | null>(null);
  const [pick, setPick] = useState<{ anchor: string; at: number; to: string; note: string } | null>(null);
  const paper = useRef<HTMLPreElement>(null);
  const file = useRef<HTMLInputElement>(null);

  const load = useCallback(async () => {
    try {
      const out = await rpc<{ comments: Row[] }>('docs', 'contract_share_list', { p_contract: contractId });
      setRows(out.comments.filter((c) => c.kind === 'suggestion'));
    } catch (e) { setRows([]); toast.error('Couldn’t load the tracked changes', { detail: errorText(e) }); }
  }, [contractId]);
  useEffect(() => { load(); }, [load, refresh]);

  const open = useMemo(() => (rows || []).filter((x) => x.status === 'open' && x.anchor !== null)
    .map<Suggestion & { row: Row }>((x) => ({ id: x.id, anchor: x.anchor!, at: x.anchor_at, suggestion: x.suggestion ?? '', author: x.author_name, created_at: x.created_at, row: x })), [rows]);
  const drawn = useMemo(() => segments(body, open), [body, open]);
  const order = drawn.segments.filter((s) => s.kind === 'change').map((s) => (s as { id: string }).id);
  const authors = Array.from(new Set(open.map((s) => s.author || '')));
  const isDraft = status === 'draft';

  const decide = async (ids: string[], accept: boolean) => {
    if (!ids.length) return;
    if (accept && !isDraft) { toast.error('Move it back to draft first', { detail: 'The wording can only change in draft. Moving back to draft restarts approvals.' }); return; }
    setBusy(true);
    try {
      const out = await rpc<{ done: number; skipped: number; version: number }>('docs', 'contract_suggestion_decide', { p_contract: contractId, p_ids: ids, p_accept: accept });
      toast.success(accept ? `Accepted ${out.done} ${out.done === 1 ? 'change' : 'changes'} · version ${out.version}` : `Rejected ${out.done} ${out.done === 1 ? 'change' : 'changes'}`,
        out.skipped ? { detail: `${out.skipped} didn’t fit the text any more and ${out.skipped === 1 ? 'is' : 'are'} still open.` } : undefined);
      setActive(null);
      onChange();
    } catch (e) { toast.error('That didn’t work', { detail: errorText(e) }); }
    setBusy(false);
  };

  // Selecting words in the text starts a suggestion
  const select = () => {
    if (!canEdit || !paper.current) return;
    const sel = window.getSelection();
    if (!sel || sel.rangeCount === 0 || sel.isCollapsed || !paper.current.contains(sel.anchorNode)) return;
    if (open.length) return; // positions inside the drawn changes don't match the text; suggest on the plain text
    const range = sel.getRangeAt(0);
    const pre = document.createRange();
    pre.selectNodeContents(paper.current);
    pre.setEnd(range.startContainer, range.startOffset);
    const start = pre.toString().length;
    const anchor = range.toString();
    if (!anchor.trim() || body.slice(start, start + anchor.length) !== anchor) return;
    if (anchor.length > MAX_ANCHOR) { toast.error('Select a shorter passage', { detail: 'Up to 1,000 characters.' }); return; }
    setPick({ anchor, at: toCodePoints(body, start), to: anchor, note: '' });
  };

  const suggest = async () => {
    if (!pick) return;
    setBusy(true);
    try {
      const out = await rpc<{ added: number }>('docs', 'contract_suggest', { p_contract: contractId, p_items: [{ anchor: pick.anchor, at: pick.at, suggestion: pick.to, note: pick.note }], p_source: 'team' });
      if (!out.added) throw new Error('That passage appears more than once. Select a few more words around it.');
      toast.success('Change suggested');
      setPick(null);
      onChange();
    } catch (e) { toast.error('Couldn’t suggest that', { detail: errorText(e) }); }
    setBusy(false);
  };

  const download = () => {
    const bytes = buildDocx(title, body, open);
    const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' }));
    const a = document.createElement('a');
    a.href = url;
    a.download = `${title.replace(/[^\w\- ]+/g, '').trim().slice(0, 80) || 'contract'}${open.length ? ' (tracked changes)' : ''}.docx`;
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 5000);
  };

  const upload = async (e: ChangeEvent<HTMLInputElement>) => {
    const f = e.target.files?.[0];
    e.target.value = '';
    if (!f) return;
    if (f.size > 20 * 1024 * 1024) { toast.error('That file is over 20 MB'); return; }
    try {
      const read = readDocxFile(new Uint8Array(await f.arrayBuffer()));
      if (!read.changes.length) { toast.error('No tracked changes in that file', { detail: 'Turn on Track Changes in Word before editing, then upload it again.' }); return; }
      const { suggestions, skipped } = changesToSuggestions(body, read);
      if (!suggestions.length) { toast.error('None of the changes could be placed', { detail: 'The file’s text is too different from this contract.' }); return; }
      const ok = await confirmDialog(`Found ${read.changes.length} tracked ${read.changes.length === 1 ? 'change' : 'changes'} in ${f.name}. Add ${suggestions.length} as suggestions to review?`
        + (skipped.length ? ` ${skipped.length} couldn’t be placed in this text and will be left out.` : ''));
      if (!ok) return;
      setBusy(true);
      let added = 0;
      for (let i = 0; i < suggestions.length; i += BATCH) {
        const out = await rpc<{ added: number }>('docs', 'contract_suggest', { p_contract: contractId, p_items: suggestions.slice(i, i + BATCH), p_source: 'word' });
        added += out.added;
      }
      toast.success(`Added ${added} ${added === 1 ? 'change' : 'changes'} from Word`);
      onChange();
    } catch (err) { toast.error('Couldn’t read that Word file', { detail: errorText(err) }); }
    setBusy(false);
  };

  return (
    <>
      <div className={`${r.row} no-print`} style={{ flexWrap: 'wrap', marginBottom: 'var(--s-2)' }}>
        {open.length > 0 && <span className="badge sent">{open.length} tracked {open.length === 1 ? 'change' : 'changes'}</span>}
        <button className="small" onClick={download} disabled={!body}>Download Word{open.length ? ' with changes' : ''}</button>
        {canEdit && <button className="small" disabled={busy || !body} onClick={() => file.current?.click()}>Upload Word with tracked changes</button>}
        <input ref={file} type="file" hidden accept=".docx,application/vnd.openxmlformats-officedocument.wordprocessingml.document" onChange={upload} />
        {canEdit && !open.length && body && <span className="muted small">Select words in the text to suggest a change.</span>}
      </div>

      {open.length === 0
        ? <div ref={(el) => { paper.current = el?.querySelector('pre') || null; }} onMouseUp={select}>{fallback}</div>
        : (
          <pre className={r.paper} ref={paper}>
            {drawn.segments.map((s, i) => (s.kind === 'text'
              ? <span key={i}>{s.text}</span>
              : <Change key={s.id} old={s.old} ins={s.new} n={order.indexOf(s.id) + 1} active={active === s.id} onClick={() => setActive(s.id)} />))}
          </pre>
        )}

      {pick && (
        <div className="card" style={{ marginTop: 'var(--s-3)' }}>
          <div className="small"><strong>Change:</strong> “{pick.anchor.length > 200 ? `${pick.anchor.slice(0, 200)}…` : pick.anchor}”</div>
          <label className="small">To (leave empty to delete)
            <textarea rows={3} maxLength={4000} value={pick.to} onChange={(e) => setPick({ ...pick, to: e.target.value })} style={{ width: '100%' }} autoFocus />
          </label>
          <label className="small">Why (optional)
            <input maxLength={4000} value={pick.note} onChange={(e) => setPick({ ...pick, note: e.target.value })} style={{ width: '100%' }} />
          </label>
          <div className={r.row} style={{ marginTop: 8 }}>
            <button className="primary small" disabled={busy || pick.to === pick.anchor} onClick={suggest}>Suggest change</button>
            <button className="small" onClick={() => setPick(null)}>Cancel</button>
          </div>
        </div>
      )}

      {open.length > 0 && (
        <div className="no-print" style={{ marginTop: 'var(--s-3)' }}>
          {!isDraft && <p className="small">Accepting changes needs the contract in draft. Moving it back to draft restarts approvals. You can still reject.</p>}
          {canEdit && (
            <div className={r.row} style={{ flexWrap: 'wrap', marginBottom: 'var(--s-2)' }}>
              <button className="primary small" disabled={busy || !isDraft} onClick={async () => { if (await confirmDialog(`Accept all ${open.length} changes? This saves a new version.`)) decide(open.map((s) => s.id), true); }}>Accept all</button>
              <button className="small" disabled={busy} onClick={async () => { if (await confirmDialog(`Reject all ${open.length} changes?`)) decide(open.map((s) => s.id), false); }}>Reject all</button>
              {authors.length > 1 && authors.map((a) => (
                <button key={a} className="small ghost" disabled={busy || !isDraft} onClick={() => decide(open.filter((s) => s.author === a).map((s) => s.id), true)}>Accept all from {a}</button>
              ))}
            </div>
          )}
          <ol style={{ paddingLeft: 20, margin: 0 }}>
            {order.map((id) => open.find((s) => s.id === id)!).map((s) => (
              <li key={s.id} style={{ padding: '6px 0', background: active === s.id ? 'var(--surface-2)' : undefined }} onMouseEnter={() => setActive(s.id)}>
                <div className="small"><strong>{s.author}</strong> <span className="muted">via {SOURCE[s.row.source]} · {day(s.created_at!)}</span></div>
                <div className="small"><del style={{ color: '#b91c1c' }}>{s.anchor}</del>{s.suggestion ? <> → <ins style={{ color: '#047857' }}>{s.suggestion}</ins></> : <span className="muted"> (delete)</span>}</div>
                {s.row.body && <div className="muted small" style={{ whiteSpace: 'pre-wrap' }}>{s.row.body}</div>}
                {canEdit && (
                  <div className={r.row} style={{ marginTop: 4 }}>
                    <button className="small" disabled={busy || !isDraft} onClick={() => decide([s.id], true)}>Accept</button>
                    <button className="small ghost" disabled={busy} onClick={() => decide([s.id], false)}>Reject</button>
                  </div>
                )}
              </li>
            ))}
          </ol>
          {drawn.unplaced.length > 0 && (
            <div style={{ marginTop: 'var(--s-3)' }}>
              <p className="small"><strong>{drawn.unplaced.length} {drawn.unplaced.length === 1 ? 'change no longer fits' : 'changes no longer fit'} the text</strong> (the words changed, or overlap another change):</p>
              <ul style={{ paddingLeft: 20, margin: 0 }}>
                {drawn.unplaced.map((s) => (
                  <li key={s.id} className="small">{s.author}: <del>{s.anchor}</del> → <ins>{s.suggestion || '(delete)'}</ins>
                    {canEdit && <button className="ghost small" disabled={busy} onClick={() => decide([s.id], false)} style={{ marginLeft: 8 }}>Dismiss</button>}</li>
                ))}
              </ul>
            </div>
          )}
        </div>
      )}
    </>
  );
}
