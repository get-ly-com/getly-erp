import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import { ALSO_USES, Area, LEVEL_LABEL, Limits, Made, NewLink, linkUrl, localInput, when } from '@/lib/tempAccess';
import s from '@/styles/tempAccess.module.css';

// The "New link" form. The same one is used by companies and by the platform panel (which asks a company first).

const HOUR = 3600e3;
const QUICK = [['1 hour', 1], ['8 hours', 8], ['1 day', 24], ['7 days', 168], ['30 days', 720]] as const;
const KINDS = [['staff', 'Staff'], ['customer', 'Customer'], ['other', 'Someone else']] as const;

export const randomPin = () => {
  const n = new Uint32Array(1);
  do crypto.getRandomValues(n); while (n[0] >= 4294000000);
  return String(n[0] % 1000000).padStart(6, '0');
};

export const copy = async (text: string, done: string) => {
  try { await navigator.clipboard.writeText(text); toast.success(done); } catch { toast.error('Copy didn’t work', { detail: 'Select it and copy it by hand.' }); }
};

export function EndPicker({ value, onChange, maxDays }: { value: string; onChange: (v: string) => void; maxDays: number }) {
  const max = localInput(new Date(Date.now() + maxDays * 24 * HOUR));
  return (
    <>
      <div className={s.choices}>
        {QUICK.filter(([, h]) => h <= maxDays * 24).map(([label, h]) => (
          <button key={label} type="button" className="small" onClick={() => onChange(localInput(new Date(Date.now() + h * HOUR)))}>{label}</button>
        ))}
      </div>
      <input type="datetime-local" aria-label="End date and time" required value={value} min={localInput(new Date(Date.now() + 5 * 60000))} max={max} onChange={(e) => onChange(e.target.value)} />
    </>
  );
}

export default function TempAccessForm({ title, areas, limits, forCompany, onSave, onClose }: {
  title: string; areas: Area[]; limits: Pick<Limits, 'allow_edit' | 'pin_required' | 'max_days'>;
  forCompany?: string;   // set when ErpJoy staff ask this company for access
  onSave: (v: NewLink) => Promise<Made>; onClose: () => void;
}) {
  const [v, setV] = useState<NewLink>({
    name: '', kind: 'staff', areas: [], level: 'view', pin: randomPin(), note: '', ends: localInput(new Date(Date.now() + 24 * HOUR))
  });
  const [error, setError] = useState('');
  const [made, setMade] = useState<Made | null>(null);
  const { busy, run } = useSubmit();
  const set = (part: Partial<NewLink>) => setV((now) => ({ ...now, ...part }));

  if (made) return <LinkReady made={made} pin={v.pin} waitingFor={forCompany} onClose={onClose} />;

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!v.areas.length) { setError('Choose at least one area.'); return; }
    setError('');
    run(async () => {
      try { setMade(await onSave({ ...v, name: v.name.trim(), note: v.note.trim(), ends: new Date(v.ends).toISOString() })); }
      catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={title} onClose={onClose}>
      <form className={s.form} onSubmit={save}>
        <label><span>{forCompany ? 'Who will use it' : 'Who is it for'}</span>
          <input autoFocus required maxLength={80} value={v.name} onChange={(e) => set({ name: e.target.value })} placeholder="For example: Sam, auditor" />
        </label>
        {!forCompany && (
          <fieldset><legend>They are</legend>
            <div className={s.choices}>{KINDS.map(([key, label]) => (
              <label key={key} className={s.choice}><input type="radio" name="ta-kind" checked={v.kind === key} onChange={() => set({ kind: key })} />{label}</label>
            ))}</div>
          </fieldset>
        )}
        <fieldset><legend>What they can open</legend>
          <div className={s.choices}>{areas.map((a) => (
            <label key={a.key} className={s.choice}>
              <input type="checkbox" checked={v.areas.includes(a.key)}
                onChange={(e) => set({ areas: e.target.checked ? [...v.areas, a.key] : v.areas.filter((k) => k !== a.key) })} />{a.name}
            </label>
          ))}</div>
          {v.areas.map((k) => {
            const extra = (ALSO_USES[k] || []).filter((x) => !v.areas.includes(x));
            const name = (key: string) => areas.find((a) => a.key === key)?.name || key;
            return extra.length > 0 && <span key={k} className="muted small">Some {name(k)} screens also use {extra.map(name).join(' and ')}. Without {extra.length > 1 ? 'them' : 'it'}, parts of those screens stay empty.</span>;
          })}
        </fieldset>
        <fieldset><legend>What they can do</legend>
          <div className={s.choices}>{(['view', 'edit'] as const).map((level) => (
            <label key={level} className={s.choice}>
              <input type="radio" name="ta-level" checked={v.level === level} disabled={level === 'edit' && !limits.allow_edit} onChange={() => set({ level })} />{LEVEL_LABEL[level]}
            </label>
          ))}</div>
          {v.level === 'edit' && <span className="muted small">They can add and change things in these areas, but not delete, approve, download exports or make public links.</span>}
        </fieldset>
        <fieldset><legend>Ends</legend><EndPicker value={v.ends} onChange={(ends) => set({ ends })} maxDays={limits.max_days} /></fieldset>
        <label><span>PIN{limits.pin_required ? '' : ' (optional)'}</span>
          <input inputMode="numeric" autoComplete="off" pattern="[0-9]{4,8}" title="4 to 8 digits" maxLength={8} required={limits.pin_required} value={v.pin}
            onChange={(e) => set({ pin: e.target.value.replace(/\D/g, '') })} />
          <span className="muted small">{v.pin ? 'Send the PIN separately from the link.' : 'Without a PIN, anyone who gets the link can use it.'}</span>
        </label>
        <label><span>{forCompany ? 'Why you need it (the company sees this)' : 'Note (only your team sees this)'}</span>
          <input maxLength={300} required={Boolean(forCompany)} minLength={forCompany ? 5 : undefined} value={v.note} onChange={(e) => set({ note: e.target.value })} />
        </label>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="form-actions" style={{ marginTop: 0 }}>
          <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : forCompany ? 'Ask the company' : 'Create link'}</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Shown once: only a fingerprint of the link is kept, so it can't be shown again
function LinkReady({ made, pin, waitingFor, onClose }: { made: Made; pin: string; waitingFor?: string; onClose: () => void }) {
  const url = linkUrl(made.token);
  return (
    <Modal title={waitingFor ? 'Request sent' : 'Link ready'} onClose={onClose}>
      <div className={s.form}>
        <p style={{ margin: 0 }}>
          {waitingFor ? `The link starts working when an owner or admin at ${waitingFor} approves it.` : `${made.link.name} can use it until ${when(made.link.ends_at)}.`}
          {' '}Copy it now. For safety it isn&apos;t shown again.
        </p>
        <div className={s.link}>
          <input readOnly aria-label="Access link" value={url} onFocus={(e) => e.target.select()} />
          <button type="button" className="primary" onClick={() => copy(url, 'Link copied')}>Copy link</button>
        </div>
        {pin && (
          <div className={s.link}>
            <input readOnly aria-label="PIN" value={pin} onFocus={(e) => e.target.select()} />
            <button type="button" onClick={() => copy(pin, 'PIN copied')}>Copy PIN</button>
          </div>
        )}
        {pin && <p className="muted small" style={{ margin: 0 }}>Send the PIN another way, for example link by email and PIN by phone.</p>}
        <div><button type="button" onClick={onClose}>Done</button></div>
      </div>
    </Modal>
  );
}
