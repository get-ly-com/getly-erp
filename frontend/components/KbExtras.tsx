import { FormEvent, useEffect, useState } from 'react';
import { DocsIcon, cleanHtml } from '@/components/DocsUi';
import Icon from '@/components/Icon';
import type { Member } from '@/components/KbCollab';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

// Knowledge base round 2 (migration 8471): tasks on a page, "your tasks", reactions on comments,
// the email setting, and PDF / Word export of a page. Rules only, no AI.

export type Task = {
  id: string; page_id: string; title: string; assignee_id: string | null; assignee: string | null; due_date: string | null;
  done: boolean; done_by: string | null; created_by: string | null; overdue: boolean; can_change: boolean;
  page_title?: string; page_icon?: string;
};
export type Reaction = { emoji: string; count: number; mine: boolean; people: string };

export const REACTIONS = ['👍', '❤️', '🎉', '✅', '👀', '😄'];

const dueText = (t: Task) => (t.due_date ? `${t.overdue ? 'Overdue · was due' : 'Due'} ${formatDate(t.due_date)}` : '');

// ---------- Tasks on a page ----------

export function PageTasks({ pageId }: { pageId: string }) {
  const [tasks, setTasks] = useState<Task[] | null>(null);
  const [members, setMembers] = useState<Member[]>([]);
  const [adding, setAdding] = useState(false);
  const [showDone, setShowDone] = useState(false);

  const load = () => rpc<Task[]>('docs', 'kb_tasks_list', { p_page: pageId }).then(setTasks).catch(() => setTasks([]));

  useEffect(() => {
    setTasks(null);
    setAdding(false);
    load();
    rpc<Member[]>('docs', 'members').then(setMembers).catch(() => setMembers([]));
  }, [pageId]);

  if (!tasks) return null;
  const open = tasks.filter((t) => !t.done);
  const done = tasks.filter((t) => t.done);

  return (
    <div className={d.section}>
      <h3><Icon name="check" size={16} /> Tasks {open.length > 0 && <span className="muted">({open.length} open)</span>}</h3>
      {tasks.length === 0 && !adding && <p className="muted" style={{ margin: 0 }}>Give someone a job from this page. They get told and see it in Your tasks.</p>}
      {(open.length > 0 || (showDone && done.length > 0)) && (
        <ul className={d.taskList}>
          {[...open, ...(showDone ? done : [])].map((t) => <TaskRow key={t.id} task={t} onChanged={load} />)}
        </ul>
      )}
      {adding ? (
        <TaskForm pageId={pageId} members={members} onDone={() => { setAdding(false); load(); }} />
      ) : (
        <div className={d.inlineActions}>
          <button type="button" className="small" onClick={() => setAdding(true)}><Icon name="plus" size={14} /> Add a task</button>
          {done.length > 0 && (
            <button type="button" className={d.linkButton} onClick={() => setShowDone(!showDone)}>
              {showDone ? 'Hide done' : `Show ${done.length} done`}
            </button>
          )}
        </div>
      )}
    </div>
  );
}

function TaskRow({ task, onChanged, onOpenPage }: { task: Task; onChanged: () => void; onOpenPage?: (id: string) => void }) {
  const { busy, run } = useSubmit();
  const act = (action: 'done' | 'undo' | 'delete') => run(async () => {
    if (action === 'delete' && !window.confirm('Remove this task?')) return;
    try {
      await rpc('docs', 'kb_task_manage', { p_task: task.id, p_action: action });
      if (action === 'done') toast.success('Task done');
      onChanged();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  return (
    <li className={task.done ? d.taskDone : ''}>
      <input type="checkbox" checked={task.done} disabled={busy || !task.can_change}
        aria-label={task.done ? `Mark "${task.title}" not done` : `Mark "${task.title}" done`}
        title={task.can_change ? '' : 'Only the person who has the task, who added it, or an editor can tick it'}
        onChange={() => act(task.done ? 'undo' : 'done')} />
      <div className={d.nameStack}>
        <span>{task.title}</span>
        <span className="muted">
          {onOpenPage && task.page_title ? (
            <button type="button" className={d.linkButton} onClick={() => onOpenPage(task.page_id)}>{task.page_icon || ''} {task.page_title}</button>
          ) : (task.assignee ? `For ${task.assignee}` : 'Nobody yet')}
          {dueText(task) && <> · <span className={task.overdue ? d.overdue : ''}>{dueText(task)}</span></>}
          {task.done && task.done_by ? ` · done by ${task.done_by}` : ''}
        </span>
      </div>
      {!onOpenPage && task.can_change && !task.done && (
        <button type="button" className={d.linkButton} disabled={busy} onClick={() => act('delete')} aria-label={`Remove task "${task.title}"`}>Remove</button>
      )}
    </li>
  );
}

function TaskForm({ pageId, members, onDone }: { pageId: string; members: Member[]; onDone: () => void }) {
  const [title, setTitle] = useState('');
  const [assignee, setAssignee] = useState('');
  const [due, setDue] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('docs', 'kb_task_save', {
          p_page: pageId, p_task: null, p_title: title, p_assignee: assignee || null, p_due: due || null,
        });
        toast.success(assignee ? 'Task added and they have been told' : 'Task added');
        onDone();
      } catch (err: any) {
        toast.error('Task not added', { detail: err.message });
      }
    });
  };

  return (
    <form className={`stack ${d.taskForm}`} onSubmit={submit}>
      <label>What needs doing
        <input value={title} maxLength={300} autoFocus onChange={(e) => setTitle(e.target.value)} placeholder="e.g. Update the price list by Friday" />
      </label>
      <div className={d.inlineActions}>
        <label>Who
          <select value={assignee} onChange={(e) => setAssignee(e.target.value)}>
            <option value="">Nobody yet</option>
            {members.map((m) => <option key={m.id} value={m.id}>{m.is_me ? `Me (${m.email})` : m.email}</option>)}
          </select>
        </label>
        <label>Due
          <input type="date" value={due} onChange={(e) => setDue(e.target.value)} />
        </label>
      </div>
      <div className={d.inlineActions}>
        <button className="small primary" disabled={busy || !title.trim()}>Add task</button>
        <button type="button" className="small" onClick={onDone}>Cancel</button>
      </div>
    </form>
  );
}

// ---------- Your tasks (in the Updates drawer) ----------

export function MyTasks({ onGo }: { onGo: (pageId: string) => void }) {
  const [tasks, setTasks] = useState<Task[] | null>(null);
  const load = () => rpc<Task[]>('docs', 'kb_my_tasks').then(setTasks).catch(() => setTasks([]));
  useEffect(() => { load(); }, []);

  if (!tasks) return null;
  return (
    <div className="stack">
      <h3 style={{ margin: 0, fontSize: 'var(--text-md)' }}>Your tasks {tasks.length > 0 && <span className="muted">({tasks.length})</span>}</h3>
      {tasks.length === 0 ? <p className="muted" style={{ margin: 0 }}>No open tasks for you.</p> : (
        <ul className={d.taskList}>
          {tasks.map((t) => <TaskRow key={t.id} task={t} onChanged={load} onOpenPage={onGo} />)}
        </ul>
      )}
    </div>
  );
}

// ---------- Email setting (in the Updates drawer) ----------

const EMAIL_MODES: { value: string; label: string; line: string }[] = [
  { value: 'mentions', label: 'Mentions and tasks', line: 'An email as soon as someone mentions you or gives you a task.' },
  { value: 'daily', label: 'Daily summary', line: 'One email each morning with everything new, if there is anything.' },
  { value: 'off', label: 'Off', line: 'No emails. Updates still show here.' },
];

export function EmailSetting() {
  const [mode, setMode] = useState<string | null>(null);
  const [email, setEmail] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc<{ mode: string; email: string }>('docs', 'kb_email_pref_get')
      .then((r) => { setMode(r.mode); setEmail(r.email || ''); })
      .catch(() => setMode(null));
  }, []);

  const change = (value: string) => run(async () => {
    const before = mode;
    setMode(value);
    try {
      await rpc('docs', 'kb_email_pref_set', { p_mode: value });
      toast.success(value === 'off' ? 'Emails turned off' : 'Email setting saved');
    } catch (err: any) {
      setMode(before);
      toast.error('Not saved', { detail: err.message });
    }
  });

  if (mode === null) return null;
  return (
    <fieldset className={d.emailSetting} disabled={busy}>
      <legend>Email me{email ? ` at ${email}` : ''}</legend>
      {EMAIL_MODES.map((m) => (
        <label key={m.value} className={d.radioRow}>
          <input type="radio" name="kb-email" value={m.value} checked={mode === m.value} onChange={() => change(m.value)} />
          <span className={d.nameStack}><strong>{m.label}</strong><span className="muted">{m.line}</span></span>
        </label>
      ))}
    </fieldset>
  );
}

// ---------- Reactions on a comment ----------

export function Reactions({ commentId, reactions, onChanged }: { commentId: string; reactions: Reaction[]; onChanged: () => void }) {
  const [picking, setPicking] = useState(false);
  const { busy, run } = useSubmit();

  const toggle = (emoji: string) => run(async () => {
    setPicking(false);
    try {
      await rpc('docs', 'kb_comment_react', { p_comment: commentId, p_emoji: emoji });
      onChanged();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  return (
    <div className={d.reactions}>
      {(reactions || []).map((r) => (
        <button key={r.emoji} type="button" disabled={busy} className={`${d.reaction} ${r.mine ? d.reactionMine : ''}`}
          aria-pressed={r.mine} title={r.people} aria-label={`${r.emoji} ${r.count}: ${r.people}`} onClick={() => toggle(r.emoji)}>
          <span aria-hidden="true">{r.emoji}</span> {r.count}
        </button>
      ))}
      {picking ? (
        <span className={d.reactionPicker} role="group" aria-label="Pick a reaction">
          {REACTIONS.map((e) => <button key={e} type="button" disabled={busy} className={d.reaction} aria-label={`React ${e}`} onClick={() => toggle(e)}>{e}</button>)}
        </span>
      ) : (
        <button type="button" className={d.reaction} aria-label="Add a reaction" title="Add a reaction" onClick={() => setPicking(true)}>
          <span aria-hidden="true">☺+</span>
        </button>
      )}
    </div>
  );
}

// ---------- Export a page ----------

const fileName = (title: string) => (title.replace(/[^\w\- ]+/g, '').trim() || 'page').slice(0, 80);
const escapeText = (s: string) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c] as string));

const EXPORT_CSS = `body{font-family:Arial,Helvetica,sans-serif;font-size:11pt;line-height:1.5;color:#1f2328;margin:24px}
h1{font-size:20pt;margin:0 0 4px}h2{font-size:15pt;margin:18px 0 6px}h3{font-size:12.5pt;margin:14px 0 4px}
.meta{color:#59636e;font-size:9.5pt;margin:0 0 16px}table{border-collapse:collapse;width:100%;margin:8px 0}
th,td{border:1px solid #c9ced4;padding:5px 7px;text-align:left;vertical-align:top}th{background:#f3f4f6}
pre{background:#f3f4f6;padding:8px;white-space:pre-wrap;font-family:Consolas,monospace;font-size:9.5pt}
blockquote{border-left:3px solid #c9ced4;margin:8px 0;padding:2px 10px;color:#3b4148}img{max-width:100%}`;

function exportDocument(title: string, icon: string, meta: string, html: string) {
  const heading = `${icon ? `${escapeText(icon)} ` : ''}${escapeText(title)}`;
  return `<!DOCTYPE html><html><head><meta charset="utf-8"><title>${escapeText(title)}</title><style>${EXPORT_CSS}</style></head>`
    + `<body><h1>${heading}</h1><p class="meta">${escapeText(meta)}</p>${cleanHtml(html)}</body></html>`;
}

// Word opens an HTML file saved with a .doc name; tables, headings and lists come through.
export function exportWord(title: string, icon: string, meta: string, html: string) {
  const doc = exportDocument(title, icon, meta, html).replace('<html>',
    '<html xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:w="urn:schemas-microsoft-com:office:word">');
  const blob = new Blob(['﻿', doc], { type: 'application/msword' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = `${fileName(title)}.doc`;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

// Opens a clean copy of the page and the browser's print window, where "Save as PDF" is one choice.
export function exportPdf(title: string, icon: string, meta: string, html: string) {
  const frame = document.createElement('iframe');
  frame.setAttribute('aria-hidden', 'true');
  frame.style.cssText = 'position:fixed;width:0;height:0;border:0;right:0;bottom:0';
  document.body.appendChild(frame);
  const win = frame.contentWindow;
  if (!win) { frame.remove(); toast.error('Your browser blocked the print window'); return; }
  win.document.open();
  win.document.write(exportDocument(title, icon, meta, html));
  win.document.close();
  setTimeout(() => {
    win.focus();
    win.print();
    setTimeout(() => frame.remove(), 1000);
  }, 250);
}

export function ExportMenu({ title, icon, meta, html }: { title: string; icon: string; meta: string; html: string | null }) {
  const [open, setOpen] = useState(false);
  if (html === null) return null;
  return (
    <span className={d.exportMenu}>
      <button type="button" aria-expanded={open} aria-haspopup="true" onClick={() => setOpen(!open)}>
        <DocsIcon name="download" size={15} /> Export
      </button>
      {open && (
        <span className={d.exportList} role="menu" onMouseLeave={() => setOpen(false)}>
          <button type="button" role="menuitem" onClick={() => { setOpen(false); exportPdf(title, icon, meta, html); }}>PDF (print or save)</button>
          <button type="button" role="menuitem" onClick={() => { setOpen(false); exportWord(title, icon, meta, html); }}>Word document</button>
        </span>
      )}
    </span>
  );
}
