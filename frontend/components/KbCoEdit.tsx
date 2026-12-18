import { CSSProperties, ReactNode, useEffect, useMemo, useRef, useState } from 'react';
import * as Y from 'yjs';
import type { RealtimeChannel } from '@supabase/supabase-js';
import { getSupabase } from '@/lib/supabase';
import { currentTenantId, rpc } from '@/lib/db';
import { cleanHtml } from '@/components/DocsUi';
import { applyLocal, htmlToText, textToHtml } from '@/lib/kbMerge';

// Live co-editing for knowledge base pages.
//
// How it works (kb-coedit2: character-level)
// - The page is a list of top-level blocks (paragraph, heading, list, table, picture, embed...). Each block in the editor
//   carries a data-kb-id while editing (cleanHtml drops it again on save), so stored pages are unchanged.
// - The shared state is a Yjs document: Y.Array "order2" of block ids + Y.Map "text2" id -> Y.Text holding that
//   block's HTML. When the editor changes, each changed block is compared with its Y.Text and only the changed
//   characters are sent (Myers diff, lib/kbMerge.ts). Two people typing in the SAME paragraph at the same moment
//   both keep their words. Pictures, embeds and other atomic blocks are just blocks whose HTML nobody types inside.
// - Local typing is read from the editor 150 ms after it stops (and always just before a remote change is applied).
//   Remote changes patch only the blocks that changed; the caret and selection are kept with Yjs relative positions,
//   so text that others insert before the caret moves it along instead of jumping.
// - Other editors' carets and selections are shown inside the text with their names (relative positions sent over
//   the channel as "cur" broadcasts).
// - Transport: one PRIVATE Supabase Realtime channel per page, kb:<tenant>:<page>. Database policies
//   (migration 8473) only let people who can read the page join it. Yjs updates go as base64 broadcasts;
//   a new joiner asks for the full state and any peer answers. If nobody answers, every first joiner builds the
//   same starting document from the saved version (fixed Yjs client id), so two first joiners never double it.
// - Presence: who is viewing, who is editing, and which block each editor is in.
// - Saving: docs.kb_save_live only saves if nobody outside the live session changed the page meanwhile.

export type LivePerson = { key: string; user_id: string; name: string; color: string; editing: boolean; block: string | null };
export type LiveCursor = { key: string; name: string; color: string; anchor: { block: string; offset: number }; focus: { block: string; offset: number } };

const COLORS = ['#2563eb', '#db2777', '#059669', '#d97706', '#7c3aed', '#dc2626', '#0891b2', '#65a30d'];
const DEBOUNCE_MS = 150;
const SYNC_WAIT_MS = 700;
const CURSOR_MS = 80;
const ID_ATTR = 'data-kb-id';
const ORDER = 'order2';   // kb-coedit2 names: a v1 (block-level) client never mixes into a v2 document
const TEXTS = 'text2';

const colorFor = (id: string) => {
  let h = 0;
  for (let i = 0; i < id.length; i += 1) h = (h * 31 + id.charCodeAt(i)) >>> 0;
  return COLORS[h % COLORS.length];
};
export const initials = (name: string) => name.split(/\s+/).filter(Boolean).slice(0, 2).map((w) => w[0]!.toUpperCase()).join('') || '?';

const toB64 = (u: Uint8Array) => {
  let s = '';
  for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode(...Array.from(u.subarray(i, i + 0x8000)));
  return btoa(s);
};
const fromB64 = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
const newId = () => (typeof crypto !== 'undefined' && 'randomUUID' in crypto ? crypto.randomUUID() : `${Date.now()}-${Math.random()}`).slice(0, 12);

let me: Promise<{ id: string; name: string } | null> | null = null;
const whoAmI = () => {
  if (!me) {
    me = getSupabase().auth.getUser().then(({ data }) => {
      const u = data.user;
      if (!u) return null;
      const meta: any = u.user_metadata || {};
      return { id: u.id, name: String(meta.full_name || meta.name || (u.email || 'Someone').split('@')[0]).slice(0, 60) };
    }).catch(() => null);
  }
  return me;
};

// ---------- block helpers ----------

type Block = { id: string; html: string };

// One clean block element from HTML, with its id set (wrapped in a paragraph if it is not one element)
const makeBlock = (html: string, id: string): Element => {
  const tpl = document.createElement('template');
  tpl.innerHTML = cleanHtml(html);
  let el = tpl.content.firstElementChild;
  if (!el || tpl.content.childElementCount !== 1) {
    el = document.createElement('p');
    el.innerHTML = cleanHtml(html) || '<br>';
  }
  el.setAttribute(ID_ATTR, id);
  return el;
};

// Clean HTML of one block, without the id, so the two sides compare like for like
const blockHtml = (el: Element) => {
  const copy = el.cloneNode(true) as Element;
  copy.removeAttribute(ID_ATTR);
  return copy.outerHTML;
};

// Read the editor into blocks, giving ids to new blocks (and to copies made when Enter splits a block)
const readBlocks = (root: HTMLElement): Block[] => {
  Array.from(root.childNodes).forEach((node) => {
    if (node.nodeType === Node.TEXT_NODE && (node.textContent || '').trim()) {
      const p = document.createElement('p');
      root.replaceChild(p, node);
      p.appendChild(node);
    } else if (node.nodeType !== Node.ELEMENT_NODE && node.nodeType !== Node.TEXT_NODE) {
      node.parentNode?.removeChild(node);
    }
  });
  const seen = new Set<string>();
  return Array.from(root.children).map((el) => {
    let id = el.getAttribute(ID_ATTR);
    if (!id || seen.has(id)) {
      id = newId();
      el.setAttribute(ID_ATTR, id);
    }
    seen.add(id);
    return { id, html: blockHtml(el) };
  });
};

const blockOf = (root: HTMLElement, node: Node | null): Element | null => {
  let n: Node | null = node;
  while (n && n.parentNode !== root) n = n.parentNode;
  return n && n.nodeType === Node.ELEMENT_NODE ? (n as Element) : null;
};

const blockById = (root: HTMLElement, id: string) => root.querySelector(`:scope > [${ID_ATTR}="${CSS.escape(id)}"]`);

// A DOM point as (block id, visible characters before it inside the block)
type Point = { block: string; offset: number };
const pointOf = (root: HTMLElement, node: Node, offset: number): Point | null => {
  const block = blockOf(root, node);
  const id = block?.getAttribute(ID_ATTR);
  if (!block || !id) return null;
  const pre = document.createRange();
  pre.selectNodeContents(block);
  try { pre.setEnd(node, offset); } catch { return null; }
  return { block: id, offset: pre.toString().length };
};

// The DOM position `offset` visible characters into a block
export const domPoint = (block: Element, offset: number): { node: Node; offset: number } => {
  const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT);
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
  if (last) return { node: last, offset: (last.textContent || '').length };
  return { node: block, offset: 0 };
};

// Selection as two points (anchor and focus)
const readSelection = (root: HTMLElement) => {
  const sel = window.getSelection();
  if (!sel || !sel.rangeCount || !sel.anchorNode || !sel.focusNode || !root.contains(sel.anchorNode)) return null;
  const anchor = pointOf(root, sel.anchorNode, sel.anchorOffset);
  const focus = pointOf(root, sel.focusNode, sel.focusOffset);
  return anchor && focus ? { anchor, focus } : null;
};

const writeSelection = (root: HTMLElement, anchor: Point, focus: Point) => {
  const a = blockById(root, anchor.block);
  const f = blockById(root, focus.block);
  if (!a || !f) return;
  const pa = domPoint(a, anchor.offset);
  const pf = domPoint(f, focus.offset);
  const sel = window.getSelection();
  try { sel?.setBaseAndExtent(pa.node, pa.offset, pf.node, pf.offset); } catch { /* the block moved away */ }
};

// The starting document built from the saved page. Same input -> byte-identical Yjs update on every browser.
const seedUpdate = (html: string, version: number) => {
  const seed = new Y.Doc();
  seed.clientID = 1000 + (version % 1_000_000);
  const box = document.createElement('div');
  box.innerHTML = cleanHtml(html) || '<p><br></p>';
  const order = seed.getArray<string>(ORDER);
  const texts = seed.getMap<Y.Text>(TEXTS);
  seed.transact(() => {
    Array.from(box.childNodes).forEach((node, i) => {
      const id = `v${version}-${i}`;
      const el = node.nodeType === Node.ELEMENT_NODE ? (node as Element) : null;
      const text = el ? el.outerHTML : node.textContent || '';
      if (!el && !text.trim()) return;
      order.push([id]);
      const t = new Y.Text();
      texts.set(id, t);
      t.insert(0, blockHtml(makeBlock(el ? text : `<p>${text}</p>`, id)));
    });
  });
  return Y.encodeStateAsUpdate(seed);
};

// ---------- the hook ----------

type Options = { pageId: string; version: number; initialHtml?: string; editor?: () => HTMLElement | null };
type RelPoint = { block: string; rel: Y.RelativePosition };

export function useKbLive({ pageId, version, initialHtml, editor }: Options) {
  const [people, setPeople] = useState<LivePerson[]>([]);
  const [self, setSelf] = useState<{ id: string; name: string } | null>(null);
  const [connected, setConnected] = useState(false);
  const [baseVersion, setBaseVersion] = useState(version);
  const sessionUsers = useRef<Set<string>>(new Set());
  const channelRef = useRef<RealtimeChannel | null>(null);
  const docRef = useRef<Y.Doc | null>(null);
  const cursorsRef = useRef<Map<string, { name: string; color: string; anchor: RelPoint; focus: RelPoint }>>(new Map());
  const editing = !!editor;

  useEffect(() => {
    if (!pageId) return undefined;   // a new page has no live session until it is published
    let stopped = false;
    let channel: RealtimeChannel | null = null;
    let timer: ReturnType<typeof setTimeout> | null = null;
    let syncTimer: ReturnType<typeof setTimeout> | null = null;
    let cursorTimer: ReturnType<typeof setTimeout> | null = null;
    let synced = !editing;
    let dirty = false;   // the editor has local changes not yet in the shared document
    let presence = { block: null as string | null };
    const doc = new Y.Doc();
    docRef.current = doc;
    const order = doc.getArray<string>(ORDER);
    const texts = doc.getMap<Y.Text>(TEXTS);
    const cleanups: (() => void)[] = [];

    const root = () => (editor ? editor() : null);
    // Any change to the editor that is not our own repaint (typing, toolbar, "/" menu, pictures, paste) is local
    let watcher: MutationObserver | null = null;

    // DOM -> shared doc, character by character inside each block
    const capture = () => {
      if (timer) { clearTimeout(timer); timer = null; }
      const el = root();
      if (!el || !synced || !dirty) return;
      dirty = false;
      const local = readBlocks(el);
      const ids = local.map((b) => b.id);
      doc.transact(() => {
        const keep = new Set(ids);
        for (let i = order.length - 1; i >= 0; i -= 1) {
          const id = order.get(i);
          if (!keep.has(id)) { order.delete(i, 1); texts.delete(id); }
        }
        const present = order.toArray();
        let cursor = 0;
        local.forEach((b) => {
          const at = present.indexOf(b.id, cursor);
          if (at === -1) {
            order.insert(cursor, [b.id]);
            present.splice(cursor, 0, b.id);
            cursor += 1;
          } else {
            cursor = at + 1;
          }
          const t = texts.get(b.id);
          if (!t) {
            const fresh = new Y.Text();
            texts.set(b.id, fresh);
            fresh.insert(0, b.html);
          } else {
            applyLocal(t, b.html);
          }
        });
      }, 'local');
    };

    // shared doc -> DOM, touching only blocks that changed
    const render = () => {
      const el = root();
      if (!el) return;
      const existing = new Map<string, Element>();
      Array.from(el.children).forEach((c) => { const id = c.getAttribute(ID_ATTR); if (id) existing.set(id, c); });
      const wanted = order.toArray();
      const wantedSet = new Set(wanted);
      Array.from(el.childNodes).forEach((n) => {
        const id = n.nodeType === Node.ELEMENT_NODE ? (n as Element).getAttribute(ID_ATTR) : null;
        if (!id || !wantedSet.has(id)) el.removeChild(n);
      });
      let prev: Element | null = null;
      wanted.forEach((id) => {
        const html = texts.get(id)?.toString() || '<p><br></p>';
        let node = existing.get(id) || null;
        if (node && blockHtml(node) !== html) {
          const fresh = makeBlock(html, id);
          el.replaceChild(fresh, node);
          node = fresh;
        } else if (!node) {
          node = makeBlock(html, id);
        }
        const after: ChildNode | null = prev ? prev.nextSibling : el.firstChild;
        if (node !== after) el.insertBefore(node, after);
        prev = node;
      });
      if (!el.firstChild) el.appendChild(makeBlock('<p><br></p>', newId()));
      watcher?.takeRecords();   // our own repaint is not a local change
    };

    // A point in the editor as a Yjs relative position, so it follows the text while others type
    const toRel = (p: Point): RelPoint | null => {
      const t = texts.get(p.block);
      if (!t) return null;
      return { block: p.block, rel: Y.createRelativePositionFromTypeIndex(t, textToHtml(t.toString(), p.offset), -1) };
    };
    const fromRel = (r: RelPoint): Point | null => {
      const t = texts.get(r.block);
      const abs = t ? Y.createAbsolutePositionFromRelativePosition(r.rel, doc) : null;
      if (!t || !abs || abs.type !== t) return null;
      return { block: r.block, offset: htmlToText(t.toString(), abs.index) };
    };

    const send = (event: string, payload: Record<string, unknown>) => {
      channel?.send({ type: 'broadcast', event, payload }).catch(() => undefined);
    };

    doc.on('update', (update: Uint8Array, origin: unknown) => {
      if (origin === 'remote' || origin === 'seed') return;
      send('y', { u: toB64(update) });
    });

    // Remote change: keep local typing, apply, repaint the changed blocks, put the selection back where it was
    const applyRemote = (b64: string) => {
      const el = root();
      if (!el) { Y.applyUpdate(doc, fromB64(b64), 'remote'); return; }
      capture();
      const sel = document.activeElement === el || el.contains(document.activeElement) ? readSelection(el) : null;
      const a = sel ? toRel(sel.anchor) : null;
      const f = sel ? toRel(sel.focus) : null;
      Y.applyUpdate(doc, fromB64(b64), 'remote');
      render();
      const na = a ? fromRel(a) : null;
      const nf = f ? fromRel(f) : null;
      if (na && nf) writeSelection(el, na, nf);
    };

    // The editor stays locked until it has the shared document, so nothing typed is lost
    const unlock = () => { const el = root(); if (el) el.setAttribute('contenteditable', 'true'); };
    if (editing) root()?.setAttribute('contenteditable', 'false');

    const startFromSaved = () => {
      if (synced) return;
      synced = true;
      if (order.length === 0) Y.applyUpdate(doc, seedUpdate(initialHtml || '', version), 'seed');
      render();
      unlock();
    };

    const trackPresence = (user: { id: string; name: string }) =>
      channel?.track({ user_id: user.id, name: user.name, color: colorFor(user.id), editing, block: presence.block }).catch(() => undefined);

    (async () => {
      const [user, tenant] = await Promise.all([whoAmI(), currentTenantId().catch(() => '')]);
      if (stopped) return;
      if (!user || !tenant) { startFromSaved(); return; }
      setSelf(user);
      sessionUsers.current.add(user.id);
      const sb = getSupabase();
      try { await sb.realtime.setAuth(); } catch { /* uses the session token anyway */ }
      if (stopped) return;
      const key = `${user.id}:${newId()}`;
      channel = sb.channel(`kb:${tenant}:${pageId}`, { config: { private: true, broadcast: { self: false }, presence: { key } } });
      channelRef.current = channel;

      channel.on('broadcast', { event: 'y' }, ({ payload }) => { if (synced && payload?.u) applyRemote(payload.u); });
      channel.on('broadcast', { event: 'sync-req' }, ({ payload }) => {
        if (!synced || !editing || !payload?.from) return;
        const sv = payload.sv ? fromB64(payload.sv) : undefined;
        send('sync-res', { to: payload.from, u: toB64(Y.encodeStateAsUpdate(doc, sv)) });
      });
      channel.on('broadcast', { event: 'sync-res' }, ({ payload }) => {
        if (payload?.to !== key || !payload.u) return;
        if (synced) { applyRemote(payload.u); return; }
        Y.applyUpdate(doc, fromB64(payload.u), 'remote');
        synced = true;
        if (syncTimer) clearTimeout(syncTimer);
        render();
        unlock();
      });
      // kb-coedit2: other people's carets
      channel.on('broadcast', { event: 'cur' }, ({ payload }) => {
        if (!payload?.key || payload.key === key) return;
        if (!payload.a || !payload.f) { cursorsRef.current.delete(payload.key); return; }
        try {
          cursorsRef.current.set(String(payload.key), {
            name: String(payload.name || 'Someone').slice(0, 60), color: String(payload.color || '#64748b'),
            anchor: { block: String(payload.a.b), rel: Y.createRelativePositionFromJSON(payload.a.r) },
            focus: { block: String(payload.f.b), rel: Y.createRelativePositionFromJSON(payload.f.r) }
          });
        } catch { /* ignore a malformed cursor */ }
      });
      channel.on('broadcast', { event: 'saved' }, ({ payload }) => {
        const v = Number(payload?.version);
        if (v) setBaseVersion((cur) => Math.max(cur, v));
      });
      channel.on('presence', { event: 'sync' }, () => {
        const state = channel!.presenceState<any>();
        const list: LivePerson[] = [];
        Object.entries(state).forEach(([k, metas]) => {
          const m = (metas as any[])[0];
          if (!m?.user_id) return;
          list.push({ key: k, user_id: m.user_id, name: String(m.name || 'Someone'), color: m.color || colorFor(m.user_id), editing: !!m.editing, block: m.block || null });
          if (m.editing) sessionUsers.current.add(m.user_id);
        });
        Array.from(cursorsRef.current.keys()).forEach((k) => { if (!state[k]) cursorsRef.current.delete(k); });
        setPeople(list);
      });

      channel.subscribe((status) => {
        if (status === 'SUBSCRIBED') {
          setConnected(true);
          trackPresence(user);
          if (editing && !synced) {
            send('sync-req', { from: key, sv: toB64(Y.encodeStateVector(doc)) });
            syncTimer = setTimeout(startFromSaved, SYNC_WAIT_MS);
          }
        } else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') {
          setConnected(false);
          startFromSaved();   // keep editing alone; the versioned save still protects the page
        }
      });

      // Local typing, caret position and caret broadcast
      const el = root();
      if (el) {
        const sendCursor = () => {
          cursorTimer = null;
          if (!synced) return;
          capture();   // the caret may sit in text that is not shared yet
          const sel = readSelection(el);
          const a = sel ? toRel(sel.anchor) : null;
          const f = sel ? toRel(sel.focus) : null;
          send('cur', {
            key, name: user.name, color: colorFor(user.id),
            a: a ? { b: a.block, r: Y.relativePositionToJSON(a.rel) } : null,
            f: f ? { b: f.block, r: Y.relativePositionToJSON(f.rel) } : null
          });
        };
        const onInput = () => { dirty = true; if (timer) clearTimeout(timer); timer = setTimeout(capture, DEBOUNCE_MS); };
        const onSelect = () => {
          const sel = window.getSelection();
          const inside = !!(sel && sel.anchorNode && el.contains(sel.anchorNode));
          const block = inside ? blockOf(el, sel!.anchorNode) : null;
          const id = block?.getAttribute(ID_ATTR) || null;
          if (id !== presence.block) { presence = { block: id }; trackPresence(user); }
          if (!cursorTimer) cursorTimer = setTimeout(sendCursor, CURSOR_MS);
        };
        el.addEventListener('input', onInput);
        watcher = new MutationObserver(onInput);
        watcher.observe(el, { childList: true, subtree: true, characterData: true, attributes: true });
        document.addEventListener('selectionchange', onSelect);
        cleanups.push(() => { watcher?.disconnect(); watcher = null; el.removeEventListener('input', onInput); document.removeEventListener('selectionchange', onSelect); });
      }
    })();

    return () => {
      stopped = true;
      if (timer) { clearTimeout(timer); capture(); }
      if (syncTimer) clearTimeout(syncTimer);
      if (cursorTimer) clearTimeout(cursorTimer);
      cleanups.forEach((f) => f());
      unlock();
      if (channel) getSupabase().removeChannel(channel).catch(() => undefined);
      channelRef.current = null;
      docRef.current = null;
      cursorsRef.current.clear();
      doc.destroy();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pageId, editing]);

  const others = useMemo(() => people.filter((p) => p.user_id !== self?.id), [people, self]);

  // kb-coedit2: where the other editors' carets and selections are now (visible-character offsets inside blocks)
  const cursors = (): LiveCursor[] => {
    const doc = docRef.current;
    if (!doc) return [];
    const texts = doc.getMap<Y.Text>(TEXTS);
    const resolve = (r: RelPoint) => {
      const t = texts.get(r.block);
      const abs = t ? Y.createAbsolutePositionFromRelativePosition(r.rel, doc) : null;
      return t && abs && abs.type === t ? { block: r.block, offset: htmlToText(t.toString(), abs.index) } : null;
    };
    const out: LiveCursor[] = [];
    cursorsRef.current.forEach((c, key) => {
      const anchor = resolve(c.anchor);
      const focus = resolve(c.focus);
      if (anchor && focus) out.push({ key, name: c.name, color: c.color, anchor, focus });
    });
    return out;
  };

  return {
    connected,
    people,
    others,
    baseVersion,
    cursors,
    sessionUserIds: () => Array.from(sessionUsers.current),
    announceSaved: (v: number) => {
      setBaseVersion(v);
      channelRef.current?.send({ type: 'broadcast', event: 'saved', payload: { version: v } }).catch(() => undefined);
    }
  };
}


export type KbLive = ReturnType<typeof useKbLive>;

// ---------- versioned save ----------

export type LiveSaveResult =
  | { status: 'saved'; id: string; version: number }
  | { status: 'conflict'; version: number; changed_by: string; title: string; body_html: string; updated_at: string };

export const saveLive = (pageId: string, data: Record<string, unknown>, live: KbLive, force = false) =>
  rpc<LiveSaveResult>('docs', 'kb_save_live', {
    p_page: pageId, p_data: data, p_base_version: live.baseVersion, p_live: live.sessionUserIds(), p_force: force
  });

// ---------- UI ----------

const dot = (color: string, size = 26): CSSProperties => ({
  width: size, height: size, borderRadius: '50%', background: color, color: '#fff', fontSize: size * 0.42, fontWeight: 700,
  display: 'inline-flex', alignItems: 'center', justifyContent: 'center', border: '2px solid var(--surface, #fff)', marginLeft: -6
});

// Faces of everyone on the page, editors first
export function LiveAvatars({ live, label = true }: { live: KbLive; label?: boolean }) {
  const unique = new Map<string, LivePerson>();
  live.people.forEach((p) => { const cur = unique.get(p.user_id); if (!cur || (p.editing && !cur.editing)) unique.set(p.user_id, p); });
  const list = Array.from(unique.values()).sort((a, b) => Number(b.editing) - Number(a.editing));
  if (!list.length) return null;
  const editors = list.filter((p) => p.editing).length;
  return (
    <div style={{ display: 'inline-flex', alignItems: 'center', gap: 8 }} aria-label="People on this page">
      <span style={{ display: 'inline-flex', paddingLeft: 6 }}>
        {list.slice(0, 6).map((p) => (
          <span key={p.user_id} title={`${p.name} · ${p.editing ? 'editing' : 'viewing'}`} style={{ ...dot(p.color), opacity: p.editing ? 1 : 0.6 }}>{initials(p.name)}</span>
        ))}
        {list.length > 6 && <span style={dot('#64748b')}>+{list.length - 6}</span>}
      </span>
      {label && <span className="muted" style={{ fontSize: 13 }}>{list.length} here{editors ? ` · ${editors} editing` : ''}{!live.connected ? ' · reconnecting' : ''}</span>}
    </div>
  );
}

// Presence only (view mode): who is looking at this page right now
export function KbPresence({ pageId, version }: { pageId: string; version: number }) {
  const live = useKbLive({ pageId, version });
  return <LiveAvatars live={live} />;
}

// Other editors inside the text (kb-coedit2): a coloured caret with their name where they are typing, and their
// selection shaded. Falls back to a name tag beside the block when their caret is not known yet.
// Put inside a position:relative wrapper that also contains the editor.
export function LiveTags({ live, editor }: { live: KbLive; editor: () => HTMLElement | null }) {
  const layer = useRef<HTMLDivElement>(null);
  const [, tick] = useState(0);
  useEffect(() => {
    const id = setInterval(() => tick((n) => n + 1), 250);
    return () => clearInterval(id);
  }, []);
  const el = editor();
  const host = layer.current?.getBoundingClientRect();
  if (!el || !host) return <div ref={layer} aria-hidden="true" style={{ position: 'absolute', inset: 0, pointerEvents: 'none' }} />;
  const block = (id: string) => el.querySelector(`:scope > [${ID_ATTR}="${CSS.escape(id)}"]`);
  const cursors = live.cursors();
  const withCaret = new Set(cursors.map((c) => c.name));
  const marks: ReactNode[] = [];
  cursors.forEach((c) => {
    const a = block(c.anchor.block);
    const f = block(c.focus.block);
    if (!a || !f) return;
    const pa = domPoint(a, c.anchor.offset);
    const pf = domPoint(f, c.focus.offset);
    const range = document.createRange();
    try {
      range.setStart(pa.node, pa.offset);
      range.setEnd(pf.node, pf.offset);
      if (range.collapsed && (pa.node !== pf.node || pa.offset !== pf.offset)) { range.setStart(pf.node, pf.offset); range.setEnd(pa.node, pa.offset); }
    } catch { return; }
    Array.from(range.getClientRects()).forEach((r, i) => {
      if (r.width > 1) marks.push(<span key={`${c.key}-s${i}`} style={{ position: 'absolute', left: r.left - host.left, top: r.top - host.top, width: r.width, height: r.height, background: c.color, opacity: 0.18, borderRadius: 2 }} />);
    });
    const caret = document.createRange();
    try { caret.setStart(pf.node, pf.offset); caret.collapse(true); } catch { return; }
    const rects = caret.getClientRects();
    const r = rects.length ? rects[0] : (f as HTMLElement).getBoundingClientRect();
    const left = r.left - host.left;
    const top = r.top - host.top;
    const height = Math.max(14, r.height || 18);
    marks.push(<span key={`${c.key}-c`} style={{ position: 'absolute', left, top, width: 2, height, background: c.color, zIndex: 2 }} />);
    marks.push(<span key={`${c.key}-n`} style={{
      position: 'absolute', left, top: top - 15, background: c.color, color: '#fff', fontSize: 10, fontWeight: 600, lineHeight: '14px',
      padding: '0 4px', borderRadius: 3, zIndex: 3, whiteSpace: 'nowrap'
    }}>{c.name}</span>);
  });
  return (
    <div ref={layer} aria-hidden="true" style={{ position: 'absolute', inset: 0, pointerEvents: 'none' }}>
      {marks}
      {live.others.filter((p) => p.editing && p.block && !withCaret.has(p.name)).map((p, i) => {
        const b = block(p.block!) as HTMLElement | null;
        if (!b) return null;
        return (
          <span key={p.key} style={{
            position: 'absolute', right: 4, top: b.getBoundingClientRect().top - host.top + i * 2, background: p.color, color: '#fff', fontSize: 11, fontWeight: 600,
            padding: '1px 6px', borderRadius: 4, zIndex: 2, whiteSpace: 'nowrap'
          }}>{p.name}</span>
        );
      })}
    </div>
  );
}
