import Link from 'next/link';
import { useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { Message } from '@/components/DiscussParts';
import { post } from '@/lib/connectClient';
import { rpc } from '@/lib/db';
import s from '@/styles/discuss.module.css';

// Team chat tier 3: turn a message into a project task, show what a message is linked to,
// an opt-in AI catch-up, and the approvals waiting for you.

export type MessageLink = { kind: 'task' | 'record'; ref: string; title: string; link: string };

const firstLine = (body: string) => body.replace(/\s+/g, ' ').trim().slice(0, 200);

// ---------- Message -> task ----------
export function TaskDialog({ message, onClose, onDone }: { message: Message; onClose: () => void; onDone: (m: Message) => void }) {
  const [projects, setProjects] = useState<{ id: string; name: string }[] | null>(null);
  const [project, setProject] = useState('');
  const [title, setTitle] = useState(firstLine(message.body || ''));
  const [due, setDue] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    rpc<any[]>('projects', 'list_projects')
      .then((d) => {
        const open = (d || []).filter((p) => p.status !== 'cancelled' && p.status !== 'done')
          .map((p) => ({ id: p.id, name: String(p.name) })).sort((a, b) => a.name.localeCompare(b.name));
        setProjects(open);
        if (open.length === 1) setProject(open[0].id);
      })
      .catch(() => setProjects([]));
  }, []);

  const save = async () => {
    setBusy(true);
    try {
      const task = await rpc<any>('projects', 'save_task', {
        p_id: null,
        p_data: { project_id: project, title: title.trim(), description: `From team chat:\n\n${message.body || ''}`, ...(due ? { due_date: due } : {}) }
      });
      const taskId = String(task?.id || task?.task?.id || '');
      const updated = await rpc<Message>('discuss', 'link_message', {
        p_message: message.id, p_kind: 'task', p_ref: taskId || title.trim().slice(0, 100), p_title: title.trim(), p_link: `/dashboard/projects/${project}`
      });
      onDone(updated);
      toast.success('Task made', { detail: 'It’s on the project board. The message now links to it.' });
      onClose();
    } catch (err: any) {
      toast.error('The task wasn’t made', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  return (
    <Modal title="Make a task from this message" onClose={onClose}>
      <form style={{ display: 'grid', gap: 12 }} onSubmit={(e) => { e.preventDefault(); save(); }}>
        <label>Task<input autoFocus maxLength={300} value={title} onChange={(e) => setTitle(e.target.value)} /></label>
        <label>Project
          <select value={project} onChange={(e) => setProject(e.target.value)} disabled={!projects}>
            <option value="">{projects ? (projects.length ? 'Choose a project' : 'No open projects') : 'Loading…'}</option>
            {(projects || []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select>
        </label>
        {projects && !projects.length && <p className="muted small">Make a project first in <Link href="/dashboard/projects">Projects</Link>.</p>}
        <label>Due (optional)<input type="date" value={due} onChange={(e) => setDue(e.target.value)} /></label>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy || !project || !title.trim()}>Make task</button>
        </div>
      </form>
    </Modal>
  );
}

export function MessageLinks({ links }: { links?: MessageLink[] | null }) {
  if (!links?.length) return null;
  return (
    <div className={s.links}>
      {links.map((l) => (
        <Link key={`${l.kind}:${l.ref}`} href={l.link} className={s.linkChip}>
          {l.kind === 'task' ? '☑ Task: ' : '🔗 '}{l.title}
        </Link>
      ))}
    </div>
  );
}

// ---------- AI catch-up (opt-in; the server refuses when AI is off) ----------
export function CatchUpButton({ channelId }: { channelId: string }) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const [summary, setSummary] = useState('');
  const [error, setError] = useState('');
  const run = async () => {
    setOpen(true); setBusy(true); setError(''); setSummary('');
    try {
      const r = await post<{ summary: string }>('/api/discuss/catchup', { channel: channelId });
      setSummary(r.summary);
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };
  return (
    <>
      <button type="button" className="ghost small" onClick={run} title="A short AI summary of this conversation. Only works if your company turned AI on.">Catch me up</button>
      {open && (
        <Modal title="Catch-up" onClose={() => setOpen(false)}>
          {busy && <p className="muted" role="status">Reading the conversation…</p>}
          {error && <p role="alert">{error}</p>}
          {summary && (
            <>
              <div style={{ whiteSpace: 'pre-wrap', lineHeight: 1.55 }}>{summary}</div>
              <p className="muted small" style={{ marginTop: 12 }}>Written by AI from the latest messages. Check anything important in the conversation itself.</p>
            </>
          )}
        </Modal>
      )}
    </>
  );
}

// ---------- Approvals waiting for you ----------
type Approval = { key: string; kind: string; title: string; detail?: string; link: string; since?: string; amount?: number | null };

export function ApprovalsStrip() {
  const [items, setItems] = useState<Approval[]>([]);
  const [open, setOpen] = useState(false);
  useEffect(() => {
    let alive = true;
    const load = () => rpc<any>('core', 'approvals_inbox').then((d) => { if (alive) setItems(Array.isArray(d?.items) ? d.items : []); }).catch(() => undefined);
    load();
    const t = window.setInterval(load, 120000);
    return () => { alive = false; window.clearInterval(t); };
  }, []);
  if (!items.length) return null;
  return (
    <div className={s.approvals}>
      <button type="button" className="link small" aria-expanded={open} onClick={() => setOpen((v) => !v)}>
        ✅ {items.length} {items.length === 1 ? 'approval waits' : 'approvals wait'} for you
      </button>
      {open && (
        <ul>
          {items.slice(0, 20).map((a) => (
            <li key={a.key}>
              <Link href={a.link}>{a.title}</Link>
              {a.detail && <span className="muted small"> · {a.detail}</span>}
            </li>
          ))}
          {items.length > 20 && <li><Link href="/dashboard/today">See all {items.length}</Link></li>}
        </ul>
      )}
    </div>
  );
}

// ---------- A conversation for any record (used on record pages) ----------
export function RecordChatButton({ recordKey, title, link }: { recordKey: string; title: string; link: string }) {
  const [busy, setBusy] = useState(false);
  const go = async () => {
    setBusy(true);
    try {
      const r = await rpc<{ channel_id: string }>('discuss', 'open_record_chat', { p_key: recordKey, p_title: title, p_link: link });
      window.location.assign(`/dashboard/discuss?c=${r.channel_id}`);
    } catch (err: any) {
      toast.error('The conversation didn’t open', { detail: err.message });
      setBusy(false);
    }
  };
  return <button type="button" className="ghost small" onClick={go} disabled={busy}>💬 Discuss</button>;
}
