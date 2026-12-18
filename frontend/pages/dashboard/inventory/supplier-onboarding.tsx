import { FormEvent, Fragment, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav from '@/components/InventoryNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Supplier onboarding (8180): a checklist each new supplier goes through before you buy from them. Bank details
// must be checked by a second person. Approve only when every required step is ticked.

type Step = { id: string; key: string; label: string; help: string; required: boolean; done: boolean; done_at: string | null; done_by: string | null; note: string };
type Onboarding = {
  id: string; name: string; contact_email: string; handles_data: boolean; status: 'in_progress' | 'approved' | 'rejected';
  vendor_id: string | null; vendor_name: string | null; decision_note: string; decided_at: string | null;
  created_at: string; created_by: string; created_by_name: string | null; steps: Step[];
  form: { data: Record<string, string | boolean>; submitted_at: string; submissions: number; by_link: boolean } | null;
  link: { id: string; expires_at: string; created_at: string } | null;
};
type OpenLink = { id: string; label: string; expires_at: string; created_at: string; forms: number };
type View = { can_manage: boolean; me: string; onboardings: Onboarding[]; open_links: OpenLink[]; suppliers: { id: string; name: string }[] };

const FORM_LABELS: [string, string][] = [
  ['legal_name', 'Legal name'], ['trading_name', 'Trading name'], ['registration_number', 'Registration number'],
  ['tax_number', 'Tax number'], ['address', 'Address'], ['country', 'Country'], ['website', 'Website'],
  ['contact_name', 'Contact'], ['email', 'Email'], ['phone', 'Phone'], ['bank_name', 'Bank'], ['account_name', 'Account holder'],
  ['account_number', 'Account or IBAN'], ['bank_code', 'SWIFT / sort / routing'], ['payment_terms', 'Payment terms'],
  ['insurer', 'Insurer'], ['insurance_expiry', 'Insurance expiry'], ['notes', 'Notes']
];
const signupUrl = (token: string) => `${window.location.origin}/supplier-signup/${token}`;

// Shows a new link once, with a copy button. Only its hash is stored, so it can't be shown again.
function NewLink({ url, onClose }: { url: string; onClose: () => void }) {
  const copy = async () => {
    try { await navigator.clipboard.writeText(url); toast.success('Link copied'); }
    catch { toast.error('Copy didn’t work. Select the link and copy it.'); }
  };
  return (
    <div className="card" role="status" style={{ marginTop: 8 }}>
      <div className="small">Send this link to the supplier. It is shown only now.</div>
      <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
        <input readOnly value={url} onFocus={(e) => e.target.select()} style={{ flex: 1, minWidth: 260 }} aria-label="Supplier form link" />
        <button type="button" onClick={copy}>Copy</button>
        <button type="button" className="ghost" onClick={onClose}>Done</button>
      </div>
    </div>
  );
}

const STATUS: Record<Onboarding['status'], { text: string; badge: string }> = {
  in_progress: { text: 'In progress', badge: 'pending' },
  approved: { text: 'Approved', badge: 'paid' },
  rejected: { text: 'Turned down', badge: 'failed' }
};

export default function SupplierOnboarding() {
  return <AppShell><SupplierOnboardingApp /></AppShell>;
}

function SupplierOnboardingApp() {
  const [view, setView] = useState<View | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(async () => {
    try { setView(await rpc<View>('analytics', 'vob8180_view')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1>Supplier onboarding</h1>
      <p className="muted">A short checklist for every new supplier before you buy from them: details, tax number, bank details
        checked by a second person, contract, insurance and, if they see your data, a security review.</p>
    </div></div>
  );
  if (error && !view) return <div className="stack"><InventoryNav />{head}<ErrorNotice title="Supplier onboarding didn’t load" message={error} onRetry={load} /></div>;
  if (!view) return <div className="stack"><InventoryNav />{head}<SkeletonTable rows={5} columns={4} /></div>;

  const active = view.onboardings.filter((o) => o.status === 'in_progress').length;
  return (
    <div className="stack">
      <InventoryNav />
      {head}
      {view.can_manage && <StartForm suppliers={view.suppliers} onDone={(id) => { setOpen(id); load(); }} />}
      {view.can_manage && <OpenLinks links={view.open_links || []} onChange={load} />}
      {view.onboardings.length === 0 ? (
        <EmptyState title="No suppliers being onboarded" line="Start one above when you take on a new supplier." />
      ) : (
        <>
          <p className="muted" style={{ margin: 0 }}>{active} in progress, {view.onboardings.length - active} decided.</p>
          {view.onboardings.map((o) => (
            <OnboardingCard key={o.id} o={o} view={view} open={open === o.id}
              onToggle={() => setOpen(open === o.id ? null : o.id)} onChange={load} />
          ))}
        </>
      )}
    </div>
  );
}

function OpenLinks({ links, onChange }: { links: OpenLink[]; onChange: () => void }) {
  const { busy, run } = useSubmit();
  const [label, setLabel] = useState('');
  const [url, setUrl] = useState('');
  const create = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const r = await rpc<{ id: string; token: string }>('analytics', 'vob8180_link_create', { p_onboarding: null, p_label: label, p_days: 90 });
        setUrl(signupUrl(r.token)); setLabel(''); onChange();
      } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    });
  };
  const revoke = (l: OpenLink) => run(async () => {
    try { await rpc('analytics', 'vob8180_link_revoke', { p_link: l.id }); toast.success('Link turned off'); onChange(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  return (
    <section className="card">
      <h3 style={{ marginTop: 0 }}>Let suppliers apply</h3>
      <p className="muted small" style={{ marginTop: 0 }}>An open link for your website or emails. Each supplier who fills it in appears
        below as a new onboarding. Links last 90 days.</p>
      {links.length > 0 && (
        <ul style={{ listStyle: 'none', padding: 0, margin: '0 0 12px' }}>
          {links.map((l) => (
            <li key={l.id} className="row" style={{ gap: 12, justifyContent: 'space-between', padding: '6px 0', borderTop: '1px solid var(--line, #eee)' }}>
              <span><b>{l.label}</b> <span className="muted small">· {l.forms} sent · until {formatDate(l.expires_at)}</span></span>
              <button type="button" className="small ghost" disabled={busy} onClick={() => revoke(l)}>Turn off</button>
            </li>
          ))}
        </ul>
      )}
      <form className="row" style={{ gap: 12, flexWrap: 'wrap', alignItems: 'flex-end' }} onSubmit={create}>
        <label>Name it<input value={label} onChange={(e) => setLabel(e.target.value)} maxLength={120} placeholder="Website" /></label>
        <button type="submit" disabled={busy}>Make an open link</button>
      </form>
      {url && <NewLink url={url} onClose={() => setUrl('')} />}
    </section>
  );
}

function StartForm({ suppliers, onDone }: { suppliers: View['suppliers']; onDone: (id: string) => void }) {
  const [name, setName] = useState('');
  const [email, setEmail] = useState('');
  const [data, setData] = useState(false);
  const [vendor, setVendor] = useState('');
  const { busy, run } = useSubmit();

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('analytics', 'vob8180_start', {
          p_name: name, p_email: email, p_handles_data: data, p_vendor: vendor || null
        });
        toast.success(`Onboarding started for ${name}`);
        setName(''); setEmail(''); setData(false); setVendor('');
        onDone(id);
      } catch (err: any) {
        toast.error('That didn’t work', { detail: err.message });
      }
    });
  };
  return (
    <form className="card" onSubmit={submit}>
      <h3 style={{ marginTop: 0 }}>Start onboarding a supplier</h3>
      <div className="row" style={{ gap: 12, flexWrap: 'wrap', alignItems: 'flex-end' }}>
        <label>Supplier name<input value={name} onChange={(e) => setName(e.target.value)} required maxLength={200} /></label>
        <label>Contact email<input type="email" value={email} onChange={(e) => setEmail(e.target.value)} maxLength={200} /></label>
        <label>Already in your suppliers list?
          <select value={vendor} onChange={(e) => setVendor(e.target.value)}>
            <option value="">Not yet</option>
            {suppliers.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
          </select>
        </label>
        <label className="row" style={{ gap: 6 }}>
          <input type="checkbox" checked={data} onChange={(e) => setData(e.target.checked)} />
          They will see customer or staff data
        </label>
        <button type="submit" disabled={busy || !name.trim()}>Start</button>
      </div>
    </form>
  );
}

function OnboardingCard({ o, view, open, onToggle, onChange }: {
  o: Onboarding; view: View; open: boolean; onToggle: () => void; onChange: () => void;
}) {
  const { busy, run } = useSubmit();
  const [note, setNote] = useState('');
  const [vendor, setVendor] = useState(o.vendor_id || '');
  const [url, setUrl] = useState('');
  const required = o.steps.filter((s) => s.required);
  const left = required.filter((s) => !s.done).length;
  const editable = view.can_manage && o.status === 'in_progress';

  const tick = (s: Step) => run(async () => {
    try {
      await rpc('analytics', 'vob8180_tick', { p_step: s.id, p_done: !s.done, p_note: null });
      onChange();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });
  const sendLink = () => run(async () => {
    try {
      const r = await rpc<{ id: string; token: string }>('analytics', 'vob8180_link_create', { p_onboarding: o.id, p_label: null, p_days: 30 });
      setUrl(signupUrl(r.token)); onChange();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const makeVendor = () => run(async () => {
    try {
      await rpc('analytics', 'vob8180_make_vendor', { p_id: o.id });
      toast.success('Added to your suppliers'); onChange();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const decide = (approve: boolean) => run(async () => {
    try {
      await rpc('analytics', 'vob8180_decide', { p_id: o.id, p_approve: approve, p_note: note, p_vendor: vendor || null });
      toast.success(approve ? `${o.name} approved` : `${o.name} turned down`);
      onChange();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  return (
    <section className="card">
      <div className="row" style={{ justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
        <div>
          <b>{o.name}</b> <span className={`badge ${STATUS[o.status].badge}`}>{STATUS[o.status].text}</span>
          <div className="muted small">
            Started {formatDate(o.created_at)}{o.created_by_name ? ` by ${o.created_by_name}` : ''}
            {o.contact_email ? ` · ${o.contact_email}` : ''}{o.vendor_name ? ` · linked to ${o.vendor_name}` : ''}
            {o.status === 'in_progress' ? ` · ${required.length - left} of ${required.length} required steps done` : ''}
            {o.form ? ` · form sent ${formatDate(o.form.submitted_at)}` : o.link ? ` · form link sent, until ${formatDate(o.link.expires_at)}` : ''}
          </div>
          {o.status !== 'in_progress' && o.decision_note && <div className="small">{o.decision_note}</div>}
        </div>
        <button type="button" className="small ghost" onClick={onToggle} aria-expanded={open}>{open ? 'Hide steps' : 'Show steps'}</button>
      </div>
      {url && <NewLink url={url} onClose={() => setUrl('')} />}
      {open && (
        <div className="stack" style={{ marginTop: 12 }}>
          {o.form ? (
            <div>
              <div className="small"><b>What the supplier sent</b>{o.form.submissions > 1 ? ` (sent ${o.form.submissions} times, latest shown)` : ''}.
                Check it; don’t trust it. Confirm bank details by calling a number you already had.</div>
              <dl className="small" style={{ display: 'grid', gridTemplateColumns: 'max-content 1fr', gap: '4px 12px', margin: '8px 0' }}>
                {FORM_LABELS.filter(([k]) => o.form!.data[k]).map(([k, label]) => (
                  <Fragment key={k}><dt className="muted">{label}</dt><dd style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{String(o.form!.data[k])}</dd></Fragment>
                ))}
                {o.form.data.handles_data === true && <><dt className="muted">Data</dt><dd style={{ margin: 0 }}>Will see your customer or staff data</dd></>}
              </dl>
              {editable && !o.vendor_id && <button type="button" className="small" disabled={busy} onClick={makeVendor}>Add to suppliers from this form</button>}
            </div>
          ) : editable && (
            <div className="row" style={{ gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
              <span className="small muted">Let the supplier fill in their own details, bank and insurance.</span>
              <button type="button" className="small" disabled={busy} onClick={sendLink}>{o.link ? 'Make a new form link' : 'Send them a form link'}</button>
            </div>
          )}
          <ul style={{ listStyle: 'none', padding: 0, margin: 0 }}>
            {o.steps.map((s) => (
              <li key={s.id} style={{ padding: '8px 0', borderTop: '1px solid var(--line, #eee)' }}>
                <label className="row" style={{ gap: 8, alignItems: 'flex-start' }}>
                  <input type="checkbox" checked={s.done} disabled={!editable || busy} onChange={() => tick(s)} />
                  <span>
                    <b>{s.label}</b>{!s.required && <span className="muted small"> (optional)</span>}
                    <div className="muted small">{s.help}</div>
                    {s.done && <div className="small">Done {formatDate(s.done_at)}{s.done_by ? ` by ${s.done_by}` : ''}</div>}
                  </span>
                </label>
              </li>
            ))}
          </ul>
          {editable && (
            <div className="row" style={{ gap: 12, flexWrap: 'wrap', alignItems: 'flex-end' }}>
              <label>Link to supplier record
                <select value={vendor} onChange={(e) => setVendor(e.target.value)}>
                  <option value="">None</option>
                  {view.suppliers.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
                </select>
              </label>
              <label style={{ flex: 1, minWidth: 200 }}>Note<input value={note} onChange={(e) => setNote(e.target.value)} maxLength={1000}
                placeholder="Needed when turning a supplier down" /></label>
              <button type="button" disabled={busy || left > 0} onClick={() => decide(true)}
                title={left > 0 ? `${left} required step(s) still open` : undefined}>Approve</button>
              <button type="button" className="ghost" disabled={busy || !note.trim()} onClick={() => decide(false)}>Turn down</button>
            </div>
          )}
        </div>
      )}
    </section>
  );
}
