// kb-whiteboard (8478): live session for a whiteboard page.
//
// - Shared state is a Yjs document with one Y.Map "shapes": shape id -> shape (plain JSON). Two people moving
//   different shapes never clash; the same shape at the same moment: the last change wins.
// - Transport is the same PRIVATE Supabase Realtime channel as page co-editing, kb:<tenant>:<page> (migration 8473
//   policies decide who may join). Events are prefixed "wb-" so they never mix with page co-editing messages.
// - A new joiner asks for the full state; if nobody answers it starts from the saved board, built with a fixed Yjs
//   client id so two first joiners create the identical starting state.
// - Cursors go as small throttled broadcasts; presence lists who is here.
// - Saving: docs.kb_whiteboard_save (optimistic version), debounced. After a save everyone learns the new version.
import { useEffect, useMemo, useRef, useState } from 'react';
import * as Y from 'yjs';
import type { RealtimeChannel } from '@supabase/supabase-js';
import { getSupabase } from '@/lib/supabase';
import { currentTenantId, rpc } from '@/lib/db';
import { BoardDoc, Shape, cleanShape } from '@/components/KbWhiteboardModel';

const COLORS = ['#2563eb', '#db2777', '#059669', '#d97706', '#7c3aed', '#dc2626', '#0891b2', '#65a30d'];
const SYNC_WAIT_MS = 800;
const SEND_EVERY_MS = 60;
const CURSOR_EVERY_MS = 70;
const CURSOR_STALE_MS = 6000;
const SAVE_AFTER_MS = 1500;

export const colorFor = (id: string) => {
  let h = 0;
  for (let i = 0; i < id.length; i += 1) h = (h * 31 + id.charCodeAt(i)) >>> 0;
  return COLORS[h % COLORS.length];
};

const toB64 = (u: Uint8Array) => {
  let s = '';
  for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode(...Array.from(u.subarray(i, i + 0x8000)));
  return btoa(s);
};
const fromB64 = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
const randomKey = () => Math.random().toString(36).slice(2, 12);

const whoAmI = () => getSupabase().auth.getUser().then(({ data }) => {
  const u = data.user;
  if (!u) return null;
  const meta: any = u.user_metadata || {};
  return { id: u.id, name: String(meta.full_name || meta.name || (u.email || 'Someone').split('@')[0]).slice(0, 60) };
}).catch(() => null);

const seedUpdate = (doc: BoardDoc, version: number) => {
  const seed = new Y.Doc();
  seed.clientID = 2000 + (version % 1_000_000);
  const map = seed.getMap<Shape>('shapes');
  seed.transact(() => doc.shapes.forEach((s) => map.set(s.id, s)));
  return Y.encodeStateAsUpdate(seed);
};

export type BoardPerson = { key: string; user_id: string; name: string; color: string; editing: boolean };
export type BoardCursor = { key: string; name: string; color: string; x: number; y: number; at: number };
export type SaveState = 'saved' | 'waiting' | 'saving' | 'error' | 'conflict';
export type BoardConflict = { version: number; changed_by: string; doc: BoardDoc };

type Options = { pageId: string; initial: BoardDoc; version: number; canEdit: boolean };

export function useWhiteboardLive({ pageId, initial, version, canEdit }: Options) {
  const [shapes, setShapes] = useState<Shape[]>([]);
  const [ready, setReady] = useState(false);
  const [connected, setConnected] = useState(false);
  const [people, setPeople] = useState<BoardPerson[]>([]);
  const [cursors, setCursors] = useState<BoardCursor[]>([]);
  const [saveState, setSaveState] = useState<SaveState>('saved');
  const [saveError, setSaveError] = useState('');
  const [conflict, setConflict] = useState<BoardConflict | null>(null);
  const [selfId, setSelfId] = useState('');

  const docRef = useRef<Y.Doc | null>(null);
  const undoRef = useRef<Y.UndoManager | null>(null);
  const channelRef = useRef<RealtimeChannel | null>(null);
  const baseVersion = useRef(version);
  const keyRef = useRef(randomKey());
  const lastCursor = useRef(0);
  const saveNow = useRef<(force?: boolean) => Promise<void>>(async () => undefined);
  const [, setUndoTick] = useState(0);

  useEffect(() => {
    let stopped = false;
    let channel: RealtimeChannel | null = null;
    let synced = false;
    let syncTimer: ReturnType<typeof setTimeout> | null = null;
    let sendTimer: ReturnType<typeof setTimeout> | null = null;
    let saveTimer: ReturnType<typeof setTimeout> | null = null;
    let pending: Uint8Array[] = [];
    let dirty = false;
    let saving = false;
    let peers = 0;

    const doc = new Y.Doc();
    docRef.current = doc;
    const map = doc.getMap<Shape>('shapes');
    const undo = new Y.UndoManager(map, { trackedOrigins: new Set(['local']), captureTimeout: 600 });
    undoRef.current = undo;
    const bumpUndo = () => setUndoTick((n) => n + 1);
    undo.on('stack-item-added', bumpUndo);
    undo.on('stack-item-popped', bumpUndo);

    const publish = () => {
      const list: Shape[] = [];
      map.forEach((v) => { const s = cleanShape(v); if (s) list.push(s); });
      list.sort((a, b) => a.z - b.z || a.id.localeCompare(b.id));
      setShapes(list);
    };
    map.observe(() => publish());

    const send = (event: string, payload: Record<string, unknown>) => {
      channel?.send({ type: 'broadcast', event, payload }).catch(() => undefined);
    };
    const flush = () => {
      sendTimer = null;
      if (!pending.length) return;
      const merged = pending.length === 1 ? pending[0] : Y.mergeUpdates(pending);
      pending = [];
      send('wb-y', { u: toB64(merged) });
    };

    const save = async (force = false) => {
      if (saveTimer) { clearTimeout(saveTimer); saveTimer = null; }
      if (!canEdit || !synced || saving || (!dirty && !force)) return;
      saving = true;
      dirty = false;
      setSaveState('saving');
      const body = { shapes: Array.from(map.values()) };
      try {
        let res = await rpc<any>('docs', 'kb_whiteboard_save', { p_page: pageId, p_doc: body, p_version: baseVersion.current });
        // Someone in this live session saved first: our board already holds their changes, so save on top.
        if (res?.status === 'conflict' && (peers > 0 || force)) {
          baseVersion.current = Number(res.version);
          res = await rpc<any>('docs', 'kb_whiteboard_save', { p_page: pageId, p_doc: body, p_version: baseVersion.current });
        }
        if (res?.status === 'conflict') {
          dirty = true;
          setConflict({ version: Number(res.version), changed_by: String(res.changed_by || 'Someone'), doc: { shapes: (res.doc?.shapes || []).map(cleanShape).filter(Boolean) } });
          setSaveState('conflict');
        } else {
          baseVersion.current = Number(res?.version) || baseVersion.current;
          send('wb-saved', { version: baseVersion.current });
          setConflict(null);
          setSaveError('');
          setSaveState(dirty ? 'waiting' : 'saved');
        }
      } catch (err: any) {
        dirty = true;
        setSaveError(err?.message || 'Not saved');
        setSaveState('error');
      } finally {
        saving = false;
        if (dirty && !stopped && saveTimer === null) saveTimer = setTimeout(() => saveNow.current(), SAVE_AFTER_MS * 3);
      }
    };
    saveNow.current = save;

    doc.on('update', (update: Uint8Array, origin: unknown) => {
      if (origin === 'remote' || origin === 'seed') return;
      pending.push(update);
      if (!sendTimer) sendTimer = setTimeout(flush, SEND_EVERY_MS);
      if (origin === 'local' || origin === undo) {
        dirty = true;
        setSaveState('waiting');
        if (saveTimer) clearTimeout(saveTimer);
        saveTimer = setTimeout(() => save(), SAVE_AFTER_MS);
      }
    });

    const startFromSaved = () => {
      if (synced) return;
      synced = true;
      if (map.size === 0 && initial.shapes.length) Y.applyUpdate(doc, seedUpdate(initial, version), 'seed');
      publish();
      setReady(true);
    };

    (async () => {
      const [user, tenant] = await Promise.all([whoAmI(), currentTenantId().catch(() => '')]);
      if (stopped) return;
      if (!user || !tenant) { startFromSaved(); return; }
      setSelfId(user.id);
      const sb = getSupabase();
      try { await sb.realtime.setAuth(); } catch { /* the session token is used anyway */ }
      if (stopped) return;
      const key = `${user.id}:${keyRef.current}`;
      const color = colorFor(user.id);
      channel = sb.channel(`kb:${tenant}:${pageId}`, { config: { private: true, broadcast: { self: false }, presence: { key } } });
      channelRef.current = channel;

      channel.on('broadcast', { event: 'wb-y' }, ({ payload }) => { if (synced && payload?.u) Y.applyUpdate(doc, fromB64(payload.u), 'remote'); });
      channel.on('broadcast', { event: 'wb-req' }, ({ payload }) => {
        if (!synced || !payload?.from) return;
        const sv = payload.sv ? fromB64(payload.sv) : undefined;
        send('wb-res', { to: payload.from, u: toB64(Y.encodeStateAsUpdate(doc, sv)), version: baseVersion.current });
      });
      channel.on('broadcast', { event: 'wb-res' }, ({ payload }) => {
        if (payload?.to !== key || !payload.u) return;
        Y.applyUpdate(doc, fromB64(payload.u), 'remote');
        const v = Number(payload.version);
        if (v > baseVersion.current) baseVersion.current = v;
        if (!synced) { synced = true; if (syncTimer) clearTimeout(syncTimer); publish(); setReady(true); }
      });
      channel.on('broadcast', { event: 'wb-saved' }, ({ payload }) => {
        const v = Number(payload?.version);
        if (v > baseVersion.current) baseVersion.current = v;
      });
      channel.on('broadcast', { event: 'wb-cur' }, ({ payload }) => {
        if (!payload?.key || typeof payload.x !== 'number' || typeof payload.y !== 'number') return;
        const now = Date.now();
        setCursors((list) => [
          ...list.filter((c) => c.key !== payload.key && now - c.at < CURSOR_STALE_MS),
          ...(payload.gone ? [] : [{ key: String(payload.key), name: String(payload.name || 'Someone').slice(0, 60), color: String(payload.color || '#2563eb'), x: payload.x, y: payload.y, at: now }])
        ]);
      });
      channel.on('presence', { event: 'sync' }, () => {
        const state = channel!.presenceState<any>();
        const list: BoardPerson[] = [];
        Object.entries(state).forEach(([k, metas]) => {
          const m = (metas as any[])[0];
          if (m?.user_id && m.board) list.push({ key: k, user_id: m.user_id, name: String(m.name || 'Someone'), color: m.color || colorFor(m.user_id), editing: !!m.editing });
        });
        peers = list.filter((p) => p.key !== key && p.editing).length;
        setPeople(list);
        setCursors((cs) => cs.filter((c) => list.some((p) => p.key === c.key)));
      });

      channel.subscribe((status) => {
        if (status === 'SUBSCRIBED') {
          setConnected(true);
          channel?.track({ user_id: user.id, name: user.name, color, editing: canEdit, board: true }).catch(() => undefined);
          if (!synced) {
            send('wb-req', { from: key, sv: toB64(Y.encodeStateVector(doc)) });
            syncTimer = setTimeout(startFromSaved, SYNC_WAIT_MS);
          }
        } else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') {
          setConnected(false);
          startFromSaved();   // keep working alone; the versioned save still protects the board
        }
      });
      cursorInfo.current = { key, name: user.name, color };
    })();

    const beforeUnload = (e: BeforeUnloadEvent) => { if (dirty) { save(); e.preventDefault(); } };
    window.addEventListener('beforeunload', beforeUnload);

    return () => {
      stopped = true;
      window.removeEventListener('beforeunload', beforeUnload);
      if (syncTimer) clearTimeout(syncTimer);
      if (sendTimer) { clearTimeout(sendTimer); flush(); }
      if (dirty) save();   // last changes go out as the board closes
      if (channel) getSupabase().removeChannel(channel).catch(() => undefined);
      channelRef.current = null;
      undo.destroy();
      // the doc is kept until a pending save has read it; it is small and garbage collected afterwards
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pageId, canEdit]);

  const cursorInfo = useRef<{ key: string; name: string; color: string } | null>(null);

  const api = useMemo(() => {
    const doc = () => docRef.current;
    const shapesMap = () => docRef.current?.getMap<Shape>('shapes');
    return {
      // all writes go through here, so undo, broadcast and autosave see them
      change(fn: (map: Y.Map<Shape>) => void) {
        const d = doc(); const m = shapesMap();
        if (!d || !m || !canEdit) return;
        d.transact(() => fn(m), 'local');
      },
      undo: () => undoRef.current?.undo(),
      redo: () => undoRef.current?.redo(),
      canUndo: () => (undoRef.current?.undoStack.length || 0) > 0,
      canRedo: () => (undoRef.current?.redoStack.length || 0) > 0,
      stopCapturing: () => undoRef.current?.stopCapturing(),
      cursor(x: number | null, y: number | null) {
        const info = cursorInfo.current;
        const ch = channelRef.current;
        if (!info || !ch) return;
        const now = Date.now();
        if (x !== null && now - lastCursor.current < CURSOR_EVERY_MS) return;
        lastCursor.current = now;
        ch.send({ type: 'broadcast', event: 'wb-cur', payload: { ...info, x: x ?? 0, y: y ?? 0, gone: x === null } }).catch(() => undefined);
      },
      save: (force = false) => saveNow.current(force),
      // Replace the whole board (used to take the other person's version after a conflict)
      replaceAll(next: Shape[], newVersion: number) {
        const d = doc(); const m = shapesMap();
        if (!d || !m) return;
        baseVersion.current = newVersion;
        d.transact(() => {
          Array.from(m.keys()).forEach((k) => m.delete(k));
          next.forEach((s) => m.set(s.id, s));
        }, 'remote-replace');
        undoRef.current?.clear();
        setConflict(null);
        setSaveState('saved');
      }
    };
  }, [canEdit]);

  const others = useMemo(() => people.filter((p) => p.user_id !== selfId), [people, selfId]);
  return { shapes, ready, connected, people, others, cursors, saveState, saveError, conflict, ...api };
}

export type WhiteboardLive = ReturnType<typeof useWhiteboardLive>;
