import type { WebForm } from '@/lib/webForms';

// What visitors will see on the company's website (matches /embed/form.js). Sending is switched off here.
export default function FormPreview({ form }: { form: WebForm }) {
  return (
    <div style={{ border: '1px dashed var(--border, #cbd2d9)', borderRadius: 8, padding: 16, background: '#fff', color: '#1f2933', maxWidth: 520 }}>
      <form onSubmit={(e) => e.preventDefault()} aria-label="Form preview">
        {form.fields.map((f) => (
          <div key={f.key} style={{ marginBottom: 12 }}>
            {f.kind === 'checkbox' ? (
              <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
                <input type="checkbox" disabled /> <span>{f.label}{f.required && <span style={{ color: '#c0392b' }}>*</span>}</span>
              </label>
            ) : (
              <label style={{ display: 'block' }}>
                <span style={{ display: 'block', fontWeight: 600, marginBottom: 4 }}>{f.label}{f.required && <span style={{ color: '#c0392b' }}>*</span>}</span>
                {f.kind === 'textarea' ? <textarea disabled placeholder={f.placeholder} rows={3} style={{ width: '100%' }} />
                  : f.kind === 'select' ? (
                    <select disabled style={{ width: '100%' }}><option>Choose…</option>{(f.options || []).map((o) => <option key={o}>{o}</option>)}</select>
                  ) : <input disabled type={f.kind === 'email' ? 'email' : f.kind === 'phone' ? 'tel' : 'text'} placeholder={f.placeholder} style={{ width: '100%' }} />}
              </label>
            )}
          </div>
        ))}
        <button type="button" disabled>{form.submit_label || 'Send'}</button>
      </form>
      <p className="muted small" style={{ marginTop: 12 }}>After sending: {form.redirect_url ? `visitors go to ${form.redirect_url}` : `“${form.thanks_message}”`}</p>
    </div>
  );
}
