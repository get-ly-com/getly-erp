import { useState } from 'react';
import { BUILT_IN, KIND_LABEL, keyFromLabel, type FieldKind, type FormField } from '@/lib/webForms';

// Edits a form's fields: built-in ones (name, email, phone, company, message) and the company's own.
export default function FieldList({ fields, onChange }: { fields: FormField[]; onChange: (next: FormField[]) => void }) {
  const [label, setLabel] = useState('');
  const [kind, setKind] = useState<FieldKind>('text');
  const keys = fields.map((f) => f.key);
  const missing = BUILT_IN.filter((b) => !keys.includes(b.key));

  const update = (i: number, patch: Partial<FormField>) => onChange(fields.map((f, n) => (n === i ? { ...f, ...patch } : f)));
  const remove = (i: number) => onChange(fields.filter((_, n) => n !== i));
  const move = (i: number, by: number) => {
    const j = i + by;
    if (j < 0 || j >= fields.length) return;
    const next = fields.slice();
    [next[i], next[j]] = [next[j], next[i]];
    onChange(next);
  };
  const addOwn = () => {
    if (!label.trim()) return;
    onChange([...fields, { key: keyFromLabel(label, keys), kind, label: label.trim(), required: false,
      options: kind === 'select' ? ['Option 1'] : [] }]);
    setLabel('');
  };
  const addConsent = () => onChange([...fields, { key: keyFromLabel('consent', keys), kind: 'checkbox', required: true, consent: true,
    label: 'I agree that you can store my details and contact me about my enquiry.' }]);

  return (
    <div className="stack">
      <div className="table-wrap"><table>
        <thead><tr><th>Label</th><th>Type</th><th>Required</th><th /></tr></thead>
        <tbody>{fields.map((f, i) => (
          <tr key={f.key}>
            <td>
              <input value={f.label} maxLength={300} aria-label={`Label for ${f.key}`} onChange={(e) => update(i, { label: e.target.value })} />
              {f.kind === 'select' && (
                <input className="small" style={{ marginTop: 4 }} aria-label={`Choices for ${f.label}`} value={(f.options || []).join(', ')}
                  onChange={(e) => update(i, { options: e.target.value.split(',').map((s) => s.trim()).filter(Boolean) })}
                  placeholder="Choices, separated by commas" />
              )}
              {f.consent && <div className="muted small">Consent tick box: the wording and time are kept with each submission.</div>}
            </td>
            <td>{KIND_LABEL[f.kind]}</td>
            <td><input type="checkbox" checked={f.required} aria-label={`${f.label} is required`} onChange={(e) => update(i, { required: e.target.checked })} /></td>
            <td style={{ whiteSpace: 'nowrap' }}>
              <button type="button" className="secondary small" onClick={() => move(i, -1)} disabled={i === 0} aria-label="Move up">↑</button>{' '}
              <button type="button" className="secondary small" onClick={() => move(i, 1)} disabled={i === fields.length - 1} aria-label="Move down">↓</button>{' '}
              <button type="button" className="secondary small" onClick={() => remove(i)}>Remove</button>
            </td>
          </tr>
        ))}</tbody>
      </table></div>
      {missing.length > 0 && (
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          <span className="muted small">Add a standard field:</span>
          {missing.map((b) => <button type="button" key={b.key} className="secondary small" onClick={() => onChange([...fields, { ...b }])}>{b.label}</button>)}
          {!fields.some((f) => f.consent) && <button type="button" className="secondary small" onClick={addConsent}>Consent tick box</button>}
        </div>
      )}
      {missing.length === 0 && !fields.some((f) => f.consent) && (
        <div><button type="button" className="secondary small" onClick={addConsent}>Add a consent tick box</button></div>
      )}
      <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
        <label>Your own field <input value={label} maxLength={300} onChange={(e) => setLabel(e.target.value)} placeholder="e.g. Budget" /></label>
        <label>Type{' '}
          <select value={kind} onChange={(e) => setKind(e.target.value as FieldKind)}>
            {(['text', 'textarea', 'select', 'checkbox'] as FieldKind[]).map((k) => <option key={k} value={k}>{KIND_LABEL[k]}</option>)}
          </select>
        </label>
        <button type="button" className="secondary" onClick={addOwn} disabled={!label.trim() || fields.length >= 25}>Add field</button>
      </div>
    </div>
  );
}
