import { FormEvent, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { Section, errorText } from '@/components/admin/AdminKit';
import { OwnerOnly } from '@/components/admin/RoleArea';
import { NUMBERS, NumberKey, ShieldSettings, settingProblems, shieldApi } from '@/lib/abuseShield';
import { humanCheckReady } from '@/lib/humanCheck';
import useSubmit from '@/lib/useSubmit';

const SWITCHES = [
  ['auto_pause', 'Pause a company’s email by itself when the risk score is reached', 'Only for free and new companies. For others you get a message and decide yourself.'],
  ['name_check', 'Hold email from companies named like a bank, a big brand or ErpJoy', 'Also refuses such a name as the sender of a campaign or chat reply. They can use everything else while they wait for you.'],
  ['throwaway_check', 'Refuse throwaway email addresses at sign-up', 'Inboxes that vanish after minutes.'],
  ['human_check', 'Robot check before a company is created', '']
] as const;

export default function ShieldRules({ settings, onSaved }: { settings: ShieldSettings; onSaved: () => void }) {
  const texts = () => Object.fromEntries(NUMBERS.map((f) => [f.key, String(settings[f.key])])) as Record<NumberKey, string>;
  const [v, setV] = useState(texts);
  const [on, setOn] = useState(settings);
  const [errors, setErrors] = useState<Partial<Record<NumberKey, string>>>({});
  const [ready, setReady] = useState<boolean | null>(null);
  const { busy, run } = useSubmit();
  useEffect(() => { humanCheckReady().then(setReady); }, []);

  const save = (e: FormEvent) => {
    e.preventDefault();
    const found = settingProblems(v);
    setErrors(found || {});
    if (found) { document.getElementById(`shield-${Object.keys(found)[0]}`)?.focus(); return; }
    run(async () => {
      try {
        const numbers = Object.fromEntries(NUMBERS.map((f) => [f.key, Number(v[f.key])]));
        await shieldApi.save({ ...numbers, auto_pause: on.auto_pause, name_check: on.name_check, throwaway_check: on.throwaway_check, human_check: on.human_check });
        toast.success('Rules saved');
        onSaved();
      } catch (err) { toast.error(errorText(err)); }
    });
  };

  return (
    <form className="stack" onSubmit={save} noValidate>
      <Section title="Emails a company can send in a day" line="Counts invoices, reminders, campaigns, contracts and messages. Order confirmations and sign-in links get the same number again of their own, so a flood of fake orders can’t stop its invoices. Practice companies send nothing. You can give one company its own limit.">
        <div className="form-grid">
          {NUMBERS.map((f) => (
            <label key={f.key}>{f.label}
              <input id={`shield-${f.key}`} type="number" inputMode="numeric" value={v[f.key]} aria-invalid={!!errors[f.key] || undefined}
                aria-describedby={errors[f.key] ? `shield-${f.key}-note` : undefined} onChange={(e) => setV({ ...v, [f.key]: e.target.value })} />
              {errors[f.key] && <span id={`shield-${f.key}-note`} className="field-error small" style={{ color: 'var(--danger)' }}>{errors[f.key]}</span>}
            </label>
          ))}
        </div>
      </Section>
      <Section title="Checks">
        {SWITCHES.map(([key, label, help]) => {
          const blocked = key === 'human_check' && !ready && !on.human_check;   // switching it on without keys would stop every sign-up
          const note = key === 'human_check'
            ? ready ? 'A quick Cloudflare check when someone creates a company.' : ready === null ? 'Checking the setup…' : 'Needs a free Cloudflare Turnstile account first. Add its two keys to the app, then switch this on.'
            : help;
          return (
            <label key={key} className="check" style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
              <input type="checkbox" checked={on[key]} disabled={blocked} onChange={(e) => setOn({ ...on, [key]: e.target.checked })} style={{ width: 'auto', marginTop: 4 }} />
              <span>{label}<span className="muted small" style={{ display: 'block' }}>{note}</span></span>
            </label>
          );
        })}
      </Section>
      <OwnerOnly><div className="form-actions"><button className="primary" disabled={busy}>{busy ? 'Saving' : 'Save rules'}</button></div></OwnerOnly>
    </form>
  );
}
