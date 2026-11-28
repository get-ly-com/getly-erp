// Screening checklist (migration 1584): what a job needs, ticked per applicant. Rules only, no AI.
import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';

const WARN = { margin: 0, color: 'var(--warn)', background: 'var(--warn-soft)', border: '1px solid color-mix(in srgb, var(--warn) 25%, transparent)' };

export type Match = { total: number; checked: number; met: number; missing_required: number; pct: number | null };

// Short text for a card or a heading. Null when nothing has been ticked yet.
export function matchText(match?: Match | null) {
  if (!match || !match.total || match.pct === null) return null;
  return `${match.pct}% match`;
}

type Item = { id?: string; label: string; kind: 'required' | 'preferred' };

export function CriteriaModal({ jobId, onClose, onSaved }: { jobId: string; onClose: () => void; onSaved: () => void }) {
  const [items, setItems] = useState<Item[] | null>(null);
  const [profile, setProfile] = useState<any>(null);
  const [draft, setDraft] = useState('');
  const { busy, run } = useSubmit();

  const take = (data: any) => {
    setItems(data.criteria || []);
    setProfile(data.profile);
  };
  useEffect(() => {
    rpc('hr', 'job_criteria_list', { p_job: jobId }).then(take).catch((err: any) => {
      toast.error('Could not open the list', { detail: err.message });
      onClose();
    });
  }, [jobId]);

  const add = (event: FormEvent) => {
    event.preventDefault();
    const label = draft.trim();
    if (!label || !items) return;
    if (items.length >= 30) return toast.info('Keep it to 30 items or fewer');
    setItems([...items, { label, kind: 'required' }]);
    setDraft('');
  };
  const update = (index: number, change: Partial<Item>) => setItems(items!.map((item, i) => (i === index ? { ...item, ...change } : item)));
  const remove = (index: number) => setItems(items!.filter((_, i) => i !== index));

  const save = () => run(async () => {
    try {
      await rpc('hr', 'save_job_criteria', { p_job: jobId, p_items: items });
      toast.success('Saved', { detail: 'Open an applicant to tick what they meet.' });
      onSaved();
    } catch (err: any) {
      toast.error('Could not save', { detail: err.message });
    }
  });
  const copyProfile = () => run(async () => {
    try {
      // Save first so nothing typed here is lost, then add the profile's skills and qualifications.
      await rpc('hr', 'save_job_criteria', { p_job: jobId, p_items: items });
      take(await rpc('hr', 'copy_profile_criteria', { p_job: jobId }));
    } catch (err: any) {
      toast.error('Could not copy from the role profile', { detail: err.message });
    }
  });

  return (
    <Modal title="What this job needs" onClose={onClose}>
      <p className="muted small" style={{ marginTop: 0 }}>
        List the skills, licences or experience you are looking for. Must-haves count double in the match. Your team ticks each applicant against this list.
      </p>
      {!items ? <p className="muted small">Loading…</p> : (
        <div className="stack" style={{ gap: 8 }}>
          {items.length === 0 && <p className="muted small" style={{ margin: 0 }}>Nothing on the list yet.</p>}
          {items.map((item, index) => (
            <div key={item.id || `new-${index}`} style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
              <input aria-label={`Item ${index + 1}`} value={item.label} maxLength={120} onChange={(e) => update(index, { label: e.target.value })} />
              <select aria-label={`Item ${index + 1} importance`} value={item.kind} onChange={(e) => update(index, { kind: e.target.value as Item['kind'] })} style={{ width: 'auto' }}>
                <option value="required">Must have</option>
                <option value="preferred">Nice to have</option>
              </select>
              <button type="button" className="small ghost" aria-label={`Remove ${item.label}`} onClick={() => remove(index)}>Remove</button>
            </div>
          ))}
          <form onSubmit={add} style={{ display: 'flex', gap: 8 }}>
            <input aria-label="New item" placeholder="For example: Forklift licence" maxLength={120} value={draft} onChange={(e) => setDraft(e.target.value)} />
            <button className="small" disabled={!draft.trim()}>Add</button>
          </form>
          {profile && profile.items > 0 && (
            <button type="button" className="small always" disabled={busy} onClick={copyProfile} style={{ justifySelf: 'start' }}>
              Add skills from role profile “{profile.title}”
            </button>
          )}
          <p className="muted small" style={{ margin: 0 }}>Removing an item also removes its ticks on every applicant.</p>
        </div>
      )}
      <div className="form-actions">
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" disabled={busy || !items} onClick={save}>Save</button>
      </div>
    </Modal>
  );
}

const STATES: { value: boolean | null; label: string }[] = [
  { value: true, label: 'Meets' },
  { value: false, label: 'Does not' },
  { value: null, label: 'Not checked' },
];

export function ScreeningSection({ applicantId, manager, onEditList, onChanged }: {
  applicantId: string; manager: boolean; onEditList: () => void; onChanged: () => void;
}) {
  const [data, setData] = useState<any>(null);
  const [failed, setFailed] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    setData(null);
    setFailed(false);
    rpc('hr', 'applicant_screening', { p_applicant: applicantId }).then(setData).catch(() => setFailed(true));
  }, [applicantId]);

  // Hidden until the checklist exists in the database (and if it ever fails to load).
  if (failed || !data) return null;

  const set = (criterion: string, met: boolean | null) => run(async () => {
    try {
      setData(await rpc('hr', 'set_applicant_check', { p_applicant: applicantId, p_criterion: criterion, p_met: met }));
      onChanged();
    } catch (err: any) {
      toast.error('Could not save that', { detail: err.message });
    }
  });

  const match: Match = data.match;
  const text = matchText(match);
  return (
    <section className="stack" style={{ gap: 8 }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
        <h3 style={{ margin: 0 }}>What the job needs{text ? ` · ${text}` : ''}</h3>
        {manager && <button className="small" onClick={onEditList}>{data.items.length ? 'Edit list' : 'Set up list'}</button>}
      </div>
      {data.items.length === 0 ? (
        <p className="muted small" style={{ margin: 0 }}>{manager ? 'List what this job needs, then tick what each applicant meets.' : 'No list for this job yet. An owner or admin can add one.'}</p>
      ) : (
        <>
          {match.missing_required > 0 && <p className="notice" role="status" style={WARN}>Missing {match.missing_required === 1 ? 'one must-have' : `${match.missing_required} must-haves`}.</p>}
          {match.checked < match.total && <p className="muted small" style={{ margin: 0 }}>{match.total - match.checked} of {match.total} not checked yet. They count as not met.</p>}
          {data.items.map((item: any) => (
            <div key={item.id} style={{ display: 'grid', gap: 4 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                <span>{item.label} <span className="muted small">{item.kind === 'required' ? 'Must have' : 'Nice to have'}</span></span>
                <span role="group" aria-label={item.label} className={s.stageRow} style={{ gap: 4 }}>
                  {STATES.map((state) => (
                    <button key={String(state.value)} type="button" className="small" disabled={busy}
                      aria-pressed={item.met === state.value || (state.value === null && item.met == null)}
                      onClick={() => set(item.id, state.value)}>{state.label}</button>
                  ))}
                </span>
              </div>
              {item.checked_by && <span className="muted small">{item.met ? 'Meets' : 'Does not meet'}, ticked by {item.checked_by}</span>}
            </div>
          ))}
        </>
      )}
    </section>
  );
}
