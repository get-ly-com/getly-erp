import { useCallback, useEffect, useRef, useState } from 'react';
import { rpc } from '@/lib/db';
import { findAnchor } from '@/lib/kbMerge';
import { CommentAnchorInput, CommentsDrawer } from '@/components/KbCollab';
import Icon from '@/components/Icon';

// kb-coedit2: comments pinned to text on a knowledge base page (migration 8483).
// - Select words (reading or editing) -> a "Comment" bubble appears above them -> the comment is saved with an anchor:
//   the quoted words, ~32 characters before and after, and where they were in the page text.
// - Open comments are shown as highlighted text with the CSS Custom Highlight API, so the page HTML (and the live
//   co-editing document) is never changed by highlights. Clicking highlighted text opens its thread.
// - When the page changes the quote is searched for again (best match of the words around it). If it is gone the
//   thread is marked "Text was changed" in the comments panel. Resolving a comment removes its highlight.

type AnchorRow = { id: string; block: string | null; quote: string; prefix: string | null; suffix: string | null; start: number | null; end: number | null; resolved: boolean };

const CONTEXT = 32;
const HIGHLIGHT = 'kb-comment';
const REFRESH_MS = 1000;

// The DOM position `offset` characters into the visible text of `root`
const pointAt = (root: Node, offset: number) => {
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let left = offset;
  let node = walker.nextNode();
  let last: Node | null = null;
  while (node) {
    const len = (node.textContent || '').length;
    if (left <= len) return { node, offset: left };
    left -= len;
    last = node;
    node = walker.nextNode();
  }
  return last ? { node: last, offset: (last.textContent || '').length } : null;
};

const offsetOf = (root: Node, node: Node, offset: number) => {
  const r = document.createRange();
  r.selectNodeContents(root);
  try { r.setEnd(node, offset); } catch { return -1; }
  return r.toString().length;
};

const highlightsSupported = () => typeof window !== 'undefined' && typeof (window as any).Highlight === 'function' && !!(CSS as any).highlights;

let styleAdded = false;
const addStyle = () => {
  if (styleAdded || typeof document === 'undefined') return;
  styleAdded = true;
  const s = document.createElement('style');
  s.textContent = `::highlight(${HIGHLIGHT}) { background-color: rgba(250, 204, 21, 0.38); }`;
  document.head.appendChild(s);
};

export default function KbInlineComments({ pageId, pageTitle, root, html }: {
  pageId: string; pageTitle: string; root: () => HTMLElement | null; html?: string | null;
}) {
  const [anchors, setAnchors] = useState<AnchorRow[]>([]);
  const [orphaned, setOrphaned] = useState<Set<string>>(new Set());
  const [bubble, setBubble] = useState<{ x: number; y: number; anchor: CommentAnchorInput } | null>(null);
  const [drawer, setDrawer] = useState<{ anchor: CommentAnchorInput | null; focus: string | null } | null>(null);
  const placed = useRef<{ id: string; start: number; end: number }[]>([]);

  const load = useCallback(() => {
    if (!pageId) return;
    rpc<AnchorRow[]>('docs', 'kb_comment_anchors', { p_page: pageId })
      .then((rows) => setAnchors(Array.isArray(rows) ? rows : []))
      .catch(() => setAnchors([]));   // 8483 not applied yet: page works without inline comments
  }, [pageId]);

  useEffect(() => { load(); }, [load]);

  // Find every open anchor in the current text and paint it
  useEffect(() => {
    addStyle();
    const paint = () => {
      const el = root();
      if (!el) return;
      const text = el.textContent || '';
      const found: { id: string; start: number; end: number }[] = [];
      const lost = new Set<string>();
      anchors.filter((a) => !a.resolved).forEach((a) => {
        const at = findAnchor(text, a);
        if (at) found.push({ id: a.id, ...at });
        else lost.add(a.id);
      });
      placed.current = found;
      setOrphaned((cur) => (cur.size === lost.size && Array.from(lost).every((id) => cur.has(id)) ? cur : lost));
      if (!highlightsSupported()) return;
      const ranges = found.map((f) => {
        const a = pointAt(el, f.start);
        const b = pointAt(el, f.end);
        if (!a || !b) return null;
        const r = new Range();
        try { r.setStart(a.node, a.offset); r.setEnd(b.node, b.offset); } catch { return null; }
        return r;
      }).filter(Boolean);
      (CSS as any).highlights.set(HIGHLIGHT, new (window as any).Highlight(...ranges));
    };
    paint();
    const id = setInterval(paint, REFRESH_MS);   // text changes while people type (also remote edits)
    return () => { clearInterval(id); if (highlightsSupported()) (CSS as any).highlights.delete(HIGHLIGHT); };
  }, [anchors, html, root]);

  // Selection -> bubble; click on highlighted words -> open thread
  useEffect(() => {
    const onUp = () => setTimeout(() => {
      const el = root();
      const sel = window.getSelection();
      if (!el || !sel || !sel.rangeCount || !sel.anchorNode || !el.contains(sel.anchorNode)) { setBubble(null); return; }
      const range = sel.getRangeAt(0);
      if (range.collapsed) {
        setBubble(null);
        const at = offsetOf(el, range.startContainer, range.startOffset);
        const hit = placed.current.find((p) => at > p.start && at < p.end);
        if (hit) setDrawer({ anchor: null, focus: hit.id });
        return;
      }
      if (!el.contains(range.endContainer)) { setBubble(null); return; }
      const quote = range.toString();
      if (!quote.trim()) { setBubble(null); return; }
      const text = el.textContent || '';
      const start = offsetOf(el, range.startContainer, range.startOffset);
      if (start < 0) return;
      const end = start + quote.length;
      let blockEl: Node | null = range.startContainer;
      while (blockEl && blockEl.parentNode !== el) blockEl = blockEl.parentNode;
      const blockIndex = blockEl ? Array.prototype.indexOf.call(el.children, blockEl) : -1;
      const rect = range.getBoundingClientRect();
      setBubble({
        x: rect.left + rect.width / 2, y: rect.top,
        anchor: {
          block: (blockEl as Element | null)?.getAttribute?.('data-kb-id') || String(blockIndex),
          quote: quote.slice(0, 500), prefix: text.slice(Math.max(0, start - CONTEXT), start), suffix: text.slice(end, end + CONTEXT), start, end
        }
      });
    }, 0);
    document.addEventListener('mouseup', onUp);
    document.addEventListener('keyup', onUp);
    return () => { document.removeEventListener('mouseup', onUp); document.removeEventListener('keyup', onUp); };
  }, [root]);

  return (
    <>
      {bubble && (
        <button type="button" className="small primary" aria-label="Comment on the selected text"
          style={{ position: 'fixed', left: bubble.x, top: Math.max(4, bubble.y - 38), transform: 'translateX(-50%)', zIndex: 50, boxShadow: '0 2px 8px rgba(0,0,0,.18)' }}
          onMouseDown={(e) => e.preventDefault()}
          onClick={() => { setDrawer({ anchor: bubble.anchor, focus: null }); setBubble(null); }}>
          <Icon name="discuss" size={14} /> Comment
        </button>
      )}
      {drawer && (
        <CommentsDrawer open pageId={pageId} pageTitle={pageTitle} quote={drawer.anchor?.quote || ''} anchor={drawer.anchor}
          focusId={drawer.focus} orphaned={orphaned} onChanged={load}
          onClose={() => setDrawer(null)} onQuoteUsed={() => setDrawer((cur) => (cur ? { ...cur, anchor: null } : cur))} />
      )}
    </>
  );
}
