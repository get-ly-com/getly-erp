// Lead forms for a company's own website (migration 8452). Shared by the CRM Forms screen and /api/forms/[key].
// The database (public.web_form_submit, server key only, called by the API route) checks every value again; these
// checks give a quick, clear answer first.

export type FieldKind = 'text' | 'email' | 'phone' | 'textarea' | 'select' | 'checkbox';
export type FormField = {
  key: string; kind: FieldKind; label: string; required: boolean; placeholder?: string; options?: string[]; consent?: boolean;
};
export type WebForm = {
  id?: string; form_key?: string; name: string; fields: FormField[]; submit_label: string; thanks_message: string;
  redirect_url: string | null; owner_id: string | null; sequence_id: string | null; allowed_domains: string[]; active: boolean;
  submissions?: number; last_30_days?: number; last_submission?: string | null;
};
export type PublicForm = Pick<WebForm, 'name' | 'fields' | 'submit_label' | 'thanks_message' | 'redirect_url'>;

export const KIND_LABEL: Record<FieldKind, string> = {
  text: 'Short text', email: 'Email', phone: 'Phone', textarea: 'Long text', select: 'Choice list', checkbox: 'Tick box'
};

export const BUILT_IN: FormField[] = [
  { key: 'name', kind: 'text', label: 'Your name', required: true },
  { key: 'email', kind: 'email', label: 'Email', required: true },
  { key: 'phone', kind: 'phone', label: 'Phone', required: false },
  { key: 'company', kind: 'text', label: 'Company', required: false },
  { key: 'message', kind: 'textarea', label: 'How can we help?', required: false }
];

export const blankForm = (): WebForm => ({
  name: '', fields: BUILT_IN.slice(0, 2).concat(BUILT_IN[4]).map((f) => ({ ...f })), submit_label: 'Send',
  thanks_message: 'Thank you. We will be in touch soon.', redirect_url: null, owner_id: null, sequence_id: null,
  allowed_domains: [], active: true
});

export const KEY_RE = /^[0-9a-f]{32}$/;
const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const PHONE_RE = /^[0-9+()./ -]{4,40}$/;
export const MAX_TEXT = 500;
export const MAX_LONG = 5000;

// A field id from its label: "Budget (USD)" -> "budget_usd"
export const keyFromLabel = (label: string, taken: string[]) => {
  const base = (label.toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_+|_+$/g, '') || 'field').replace(/^[^a-z]+/, 'f_').slice(0, 36);
  let key = base; let n = 2;
  while (taken.includes(key)) key = `${base}_${n++}`;
  return key;
};

// Checks one submission against the form. Returns cleaned values or the first problem in plain English.
export function checkSubmission(form: PublicForm, data: Record<string, unknown>): { values: Record<string, string | boolean> } | { error: string } {
  const values: Record<string, string | boolean> = {};
  for (const f of form.fields) {
    const raw = data[f.key];
    if (f.kind === 'checkbox') {
      const on = raw === true || raw === 'true' || raw === 'on' || raw === 'yes' || raw === '1';
      if (!on && f.required) return { error: `${f.label} is required` };
      if (on) values[f.key] = true;
      continue;
    }
    const text = typeof raw === 'string' || typeof raw === 'number' ? String(raw).trim() : '';
    if (!text) { if (f.required) return { error: `${f.label} is required` }; continue; }
    if (f.kind === 'email' && (text.length > 254 || !EMAIL_RE.test(text))) return { error: 'Enter a valid email' };
    if (f.kind === 'phone' && !PHONE_RE.test(text)) return { error: 'Enter a valid phone number' };
    if (f.kind === 'textarea' && text.length > MAX_LONG) return { error: `${f.label} is too long` };
    if (f.kind === 'text' && text.length > MAX_TEXT) return { error: `${f.label} is too long` };
    if (f.kind === 'select' && !(f.options || []).includes(text)) return { error: `Choose one of the options for ${f.label}` };
    values[f.key] = f.kind === 'email' ? text.toLowerCase() : text;
  }
  if (!values.email && !values.phone) return { error: 'Enter an email or phone number' };
  return { values };
}

// Is this browser origin's host one of the form's websites? "example.com" also covers "www.example.com".
export function hostAllowed(host: string, domains: string[]) {
  const h = host.toLowerCase();
  return !!h && domains.some((d) => h === d || h.endsWith(`.${d}`));
}

export const hostOf = (origin: string) => {
  try { return new URL(origin).hostname.toLowerCase(); } catch { return ''; }
};

export const embedSnippet = (appOrigin: string, formKey: string) =>
  `<script src="${appOrigin}/embed/form.js" data-form="${formKey}" async></script>`;
