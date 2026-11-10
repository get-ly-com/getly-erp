import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';

// Notes and action items for one meeting. An action with a contact becomes a CRM task on that
// contact when saved, so whatever was agreed on the call shows up on their record.

type Action = { id?: string; title: string; due_on: string; contact_id: string; done: boolean; activity_id?: string | null };

export default function MeetingOutcome({ meeting, onClose }: { meeting: { id: string; title: string; contacts: { id: string; name: string }[] }; onClose: () => void }) {
  const [notes, setNotes] = useState('');
  const [actions, setActions] = useState<Action[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const [transcript, setTranscript] = useState('');
  const [drafting, setDrafting] = useState('');

  // Sends the request as the signed-in person; the routes check the company themselves
  const post = async (path: string, body: Record<string, unknown>) => {
    const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
    const response = await fetch(path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
      body: JSON.stringify({ tenant, ...body })
    });
    const json = await response.json().catch(() => null);
    if (!response.ok) throw new Error(json?.error || 'That didn’t work. Please try again.');
    return json;
  };

  // Recording -> text (Deepgram, per minute) -> notes and actions (Claude, per use). Nothing is saved until Save.
  const transcribe = async (file: File) => {
    setError('');
    if (file.size > 500 * 1024 * 1024) { setError('Recordings can be up to 500 MB'); return; }
    try {
      setDrafting('Uploading the recording…');
      const tenant = await currentTenantId();
      const path = `${tenant}/${meeting.id}/${Date.now()}-${file.name.replace(/[^A-Za-z0-9._-]/g, '_').slice(-80)}`;
      const { error: upload } = await getSupabase().storage.from('meeting-audio').upload(path, file, { contentType: file.type || 'audio/mpeg' });
      if (upload) throw new Error(upload.message);
      setDrafting('Turning speech into text…');
      const result = await post('/api/meetings/transcribe', { path });
      setTranscript(result.transcript);
      toast.success('Transcript ready', { detail: result.minutes ? `${result.minutes} minutes of audio. The recording was deleted; only the text is kept.` : undefined });
    } catch (err: any) { setError(err.message); }
    finally { setDrafting(''); }
  };

  const draft = async () => {
    setError('');
    try {
      setDrafting('Writing up the notes and actions…');
      const result = await post('/api/meetings/summarise', { meeting: meeting.id, transcript, contacts: meeting.contacts.map((c) => c.name) });
      const byName = new Map(meeting.contacts.map((c) => [c.name, c.id]));
      setNotes((current) => (current.trim() ? `${current.trim()}

${result.notes}` : result.notes).slice(0, 2000));
      setActions((list) => [...(list || []), ...result.actions.map((a: any) => ({ title: a.title, due_on: a.due_on || '', contact_id: byName.get(a.contact) || '', done: false }))]);
      toast.success(`Draft ready: ${result.actions.length} ${result.actions.length === 1 ? 'action' : 'actions'}`, { detail: 'Check them, then press Save.' });
    } catch (err: any) { setError(err.message); }
    finally { setDrafting(''); }
  };

  useEffect(() => {
    rpc<any>('scheduler', 'list_meeting_actions', { p_meeting: meeting.id })
      .then((data) => {
        setNotes(data?.notes || '');
        setActions((data?.actions || []).map((a: any) => ({ id: a.id, title: a.title, due_on: a.due_on || '', contact_id: a.contact_id || '', done: !!a.done_at, activity_id: a.activity_id })));
      })
      .catch((err) => { setError(err.message); setActions([]); });
  }, [meeting.id]);

  const blank = (): Action => ({ title: '', due_on: '', contact_id: meeting.contacts.length === 1 ? meeting.contacts[0].id : '', done: false });
  const update = (index: number, patch: Partial<Action>) => setActions((list) => (list || []).map((a, i) => (i === index ? { ...a, ...patch } : a)));

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const result = await rpc<{ actions: number; tasks_created: number }>('scheduler', 'save_meeting_outcome', {
          p_meeting: meeting.id, p_notes: notes,
          p_actions: (actions || []).filter((a) => a.title.trim()).map((a) => ({ id: a.id || null, title: a.title, due_on: a.due_on || null, contact_id: a.contact_id || null, done: a.done }))
        });
        toast.success('Meeting notes saved', { detail: result.tasks_created ? `${result.tasks_created} ${result.tasks_created === 1 ? 'task' : 'tasks'} added to the contact's record in CRM` : undefined });
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={`Notes and actions: ${meeting.title}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        {error && <p className="error">{error}</p>}
        <details className={styles.aiDraft}>
          <summary><strong>Draft with AI</strong> <span className="muted small">from a recording or a transcript</span></summary>
          <div className="stack">
            <label htmlFor="meeting-audio">Upload a recording <span className="muted small">(MP3, M4A, WAV, WebM or MP4, up to 500 MB)</span></label>
            <input id="meeting-audio" type="file" accept="audio/*,video/mp4,video/webm" disabled={!!drafting} onChange={(e) => { const f = e.target.files?.[0]; if (f) transcribe(f); e.target.value = ''; }} />
            <label htmlFor="meeting-transcript">Or paste the transcript</label>
            <textarea id="meeting-transcript" rows={5} value={transcript} onChange={(e) => setTranscript(e.target.value)} placeholder="Paste a transcript from Zoom, Teams, Meet or any notetaker" />
            <div className={styles.actions}>
              <button type="button" className="small primary" disabled={!!drafting || transcript.trim().length < 40} onClick={draft}>Write notes and actions</button>
              {drafting && <span className="muted small" role="status">{drafting}</span>}
            </div>
            <p className="muted small">Pay per use: speech-to-text is charged per minute of audio and the write-up per use, with no monthly fee. The recording is deleted as soon as it has been turned into text.</p>
          </div>
        </details>
        <label htmlFor="meeting-notes">Notes</label>
        <textarea id="meeting-notes" rows={5} maxLength={2000} value={notes} onChange={(e) => setNotes(e.target.value)} placeholder="What was discussed and decided" />
        <div>
          <strong>Action items</strong>
          <p className="muted small">Give an action a contact and it becomes a task on their CRM record.</p>
        </div>
        {actions === null ? <p className="muted">Loading…</p> : (
          <ul className={styles.actionList}>
            {actions.map((action, index) => (
              <li key={action.id || `new-${index}`}>
                <input type="checkbox" id={`action-done-${index}`} aria-label="Done" checked={action.done} onChange={(e) => update(index, { done: e.target.checked })} />
                <input id={`action-title-${index}`} aria-label="Action" placeholder="Send the proposal" maxLength={200} value={action.title} onChange={(e) => update(index, { title: e.target.value })} />
                <input id={`action-due-${index}`} type="date" aria-label="Due" value={action.due_on} onChange={(e) => update(index, { due_on: e.target.value })} />
                <select id={`action-contact-${index}`} aria-label="Contact" value={action.contact_id} disabled={!!action.activity_id} onChange={(e) => update(index, { contact_id: e.target.value })}>
                  <option value="">No contact</option>
                  {meeting.contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
                <button type="button" className="ghost small" aria-label="Remove action" onClick={() => setActions((list) => (list || []).filter((_, i) => i !== index))}>Remove</button>
              </li>
            ))}
          </ul>
        )}
        <div className={styles.actions}>
          <button type="button" className="small" onClick={() => setActions((list) => [...(list || []), blank()])}>Add action</button>
        </div>
        <div className={styles.actions}>
          <button type="submit" className="primary" disabled={busy || actions === null}>Save</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
