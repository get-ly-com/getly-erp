import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { errorText } from '@/components/admin/AdminKit';
import useSubmit from '@/lib/useSubmit';

// A small labelled form in a dialog, used instead of window.prompt on the platform admin screens:
// the field has a visible label, problems show next to it, and Cancel never runs the action.
export type AskField = { key: string; label: string; initial?: string; type?: 'text' | 'number' | 'date'; placeholder?: string; help?: string; required?: boolean; min?: number | string; max?: number };

export default function PlatformAskModal({ title, line, fields, confirm, danger, validate, onSubmit, onClose }: {
  title: string;
  line?: string;
  fields: AskField[];
  confirm: string;
  danger?: boolean;
  // Return an error per field key, or nothing when the values are fine
  validate?: (values: Record<string, string>) => Record<string, string> | null;
  // The dialog stays open until this finishes; an error it throws is shown inside, so nothing typed is lost
  onSubmit: (values: Record<string, string>) => unknown;
  onClose: () => void;
}) {
  const [values, setValues] = useState<Record<string, string>>(() => Object.fromEntries(fields.map((f) => [f.key, f.initial ?? ''])));
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [failed, setFailed] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const missing = Object.fromEntries(fields.filter((f) => f.required && !values[f.key].trim()).map((f) => [f.key, 'This is needed.']));
    const found = { ...missing, ...(validate?.(values) || {}) };
    setErrors(found);
    if (Object.keys(found).length) {
      document.getElementById(`ask-${Object.keys(found)[0]}`)?.focus();
      return;
    }
    run(async () => {
      setFailed('');
      try { await onSubmit(values); } catch (err) { setFailed(errorText(err)); }
    });
  };

  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        {line && <p className="muted">{line}</p>}
        <div className="stack">
          {fields.map((f) => (
            <label key={f.key}>{f.label}{!f.required && <span className="muted small"> (optional)</span>}
              <input id={`ask-${f.key}`} type={f.type || 'text'} value={values[f.key]} placeholder={f.placeholder} min={f.min} max={f.max}
                autoFocus={f === fields[0]} aria-invalid={!!errors[f.key] || undefined}
                aria-describedby={errors[f.key] || f.help ? `ask-${f.key}-note` : undefined}
                onChange={(e) => setValues({ ...values, [f.key]: e.target.value })} />
              {(errors[f.key] || f.help) && <span id={`ask-${f.key}-note`} className={errors[f.key] ? 'field-error small' : 'muted small'} style={errors[f.key] ? { color: 'var(--danger)' } : undefined}>{errors[f.key] || f.help}</span>}
            </label>
          ))}
        </div>
        {failed && <p className="error" role="alert">{failed}</p>}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className={danger ? 'danger' : 'primary'} disabled={busy}>{busy ? 'Saving' : confirm}</button>
        </div>
      </form>
    </Modal>
  );
}
