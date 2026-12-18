import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Follow-up emails after the first cart reminder (6973). Email 2 and email 3 each go a set number of
// hours after the email before them, and stop as soon as the shopper orders or unsubscribes.

type Step = { step: 2 | 3; active: boolean; hours: number; subject: string | null; message: string | null; code_id: string | null; code: string | null; code_ok: boolean };
type Code = { id: string; code: string; kind: string; value: number; ends_at: string | null };
type Stats = { first: number; first_recovered: number; second: number; second_recovered: number; third: number; third_recovered: number };
type Data = { steps: Step[]; codes: Code[]; stats: Stats };
type Form = { on: boolean; hours: string; subject: string; message: string; code_id: string };

const DEFAULTS: Record<2 | 3, { hours: number; subject: string; message: string }> = {
  2: { hours: 24, subject: 'Still thinking it over? Your cart is saved', message: 'Hi {{first_name}}, your cart is still saved. If you had a question before buying, just reply to this email.' },
  3: { hours: 48, subject: 'Last reminder: your cart', message: 'Hi {{first_name}}, this is our last reminder about the cart you left. It is still saved for you.' },
};
const MAX_HOURS = 168;
const toForm = (s: Step | undefined, step: 2 | 3): Form => ({
  on: !!s?.active, hours: String(s?.hours ?? DEFAULTS[step].hours), subject: s?.subject || '', message: s?.message || '', code_id: s?.code_id || '',
});
const codeLabel = (c: Code) => `${c.code} (${c.kind === 'percent' ? `${Number(c.value)}% off` : c.kind === 'free_shipping' ? 'free delivery' : `${Number(c.value)} off`})`;
const pct = (n: number, of: number) => (of ? `${Math.round((n / of) * 1000) / 10}%` : '-');

export default function CartFollowups({ canEdit, firstHours }: { canEdit: boolean; firstHours: number }) {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [forms, setForms] = useState<Record<2 | 3, Form>>({ 2: toForm(undefined, 2), 3: toForm(undefined, 3) });
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('commerce', 'cart_sequence', {});
      setData(d);
      setForms({ 2: toForm(d.steps.find((s) => s.step === 2), 2), 3: toForm(d.steps.find((s) => s.step === 3), 3) });
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const set = (step: 2 | 3, patch: Partial<Form>) => setForms((f) => ({ ...f, [step]: { ...f[step], ...patch } }));

  const save = (e: FormEvent) => {
    e.preventDefault();
    // A step is kept (on or paused) once it has been set up; email 3 needs email 2 to exist
    const steps = ([2, 3] as const).filter((n) => forms[n].on || data?.steps.some((s) => s.step === n)).map((n) => ({
      step: n, active: forms[n].on, hours: Number(forms[n].hours), subject: forms[n].subject, message: forms[n].message, code_id: forms[n].code_id || null,
    }));
    run(async () => {
      try {
        await rpc('commerce', 'save_cart_sequence', { p_steps: steps });
        const on = steps.filter((s) => s.active).length;
        toast.success('Saved', { detail: on ? `Each cart can now get up to ${on + 1} emails.` : 'Only the first reminder goes out.' });
        load();
      } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };

  if (error) return <section className="card"><ErrorNotice title="Follow-up emails didn’t load" message={error} onRetry={load} /></section>;
  if (!data) return null;
  const st = data.stats;

  return (
    <section className="card" aria-labelledby="followups-title">
      <h2 id="followups-title" style={{ marginTop: 0, fontSize: 18 }}>Follow-up emails</h2>
      <p className="muted small" style={{ marginTop: 0 }}>
        Most shoppers who come back do so after the second or third email. Each follow-up waits the hours you set after the email before it.
      </p>
      <ol className="small" style={{ margin: '0 0 12px', paddingLeft: 18 }}>
        <li>Reminder: {firstHours} hours after the cart is left. Sent to {st.first}, {st.first_recovered} bought ({pct(st.first_recovered, st.first)})</li>
        <li>Email 2: {forms[2].on ? `${forms[2].hours} hours later` : 'off'}{st.second > 0 && `. Sent to ${st.second}, ${st.second_recovered} bought (${pct(st.second_recovered, st.second)})`}</li>
        <li>Email 3: {forms[3].on ? `${forms[3].hours} hours after email 2` : 'off'}{st.third > 0 && `. Sent to ${st.third}, ${st.third_recovered} bought (${pct(st.third_recovered, st.third)})`}</li>
      </ol>
      <form onSubmit={save}>
        <fieldset disabled={!canEdit || busy} style={{ border: 0, padding: 0, margin: 0 }} className="stack">
          {([2, 3] as const).map((n) => {
            const f = forms[n];
            const saved = data.steps.find((s) => s.step === n);
            const blocked = n === 3 && !forms[2].on;
            return (
              <fieldset key={n} style={{ border: '1px solid var(--border)', borderRadius: 10, padding: 12, margin: 0 }}>
                <legend style={{ padding: '0 6px' }}>
                  <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
                    <input type="checkbox" checked={f.on} disabled={blocked} onChange={(e) => set(n, { on: e.target.checked })} /> Send email {n}
                  </label>
                </legend>
                {blocked && <p className="muted small" style={{ margin: 0 }}>Turn on email 2 first.</p>}
                {f.on && (
                  <div className="form-grid">
                    <label>Hours after the email before it
                      <input type="number" inputMode="numeric" min={1} max={MAX_HOURS} required value={f.hours} onChange={(e) => set(n, { hours: e.target.value })} />
                    </label>
                    <label>Discount code (optional)
                      <select value={f.code_id} onChange={(e) => set(n, { code_id: e.target.value })}>
                        <option value="">No code</option>
                        {saved?.code_id && !saved.code_ok && <option value={saved.code_id}>{saved.code} (no longer usable)</option>}
                        {data.codes.map((c) => <option key={c.id} value={c.id}>{codeLabel(c)}</option>)}
                      </select>
                      {saved?.code_id && !saved.code_ok && f.code_id === saved.code_id && <span className="error small">This code is off, ended or used up, so the email goes without it.</span>}
                      {!data.codes.length && <span className="muted small"><Link href="/dashboard/shop/discounts">Make a code</Link> to offer one.</span>}
                    </label>
                    <label style={{ gridColumn: '1 / -1' }}>Subject
                      <input maxLength={150} value={f.subject} onChange={(e) => set(n, { subject: e.target.value })} placeholder={DEFAULTS[n].subject} />
                    </label>
                    <label style={{ gridColumn: '1 / -1' }}>Message
                      <textarea rows={3} maxLength={1000} value={f.message} onChange={(e) => set(n, { message: e.target.value })} placeholder={DEFAULTS[n].message} />
                    </label>
                  </div>
                )}
              </fieldset>
            );
          })}
        </fieldset>
        {canEdit && <div className="form-actions"><button className="primary" disabled={busy}>Save follow-ups</button></div>}
      </form>
      <p className="muted small">Follow-ups stop when the shopper orders or unsubscribes, and never go out for carts older than 7 days. A code is shown in a dashed box under the cart.</p>
    </section>
  );
}
