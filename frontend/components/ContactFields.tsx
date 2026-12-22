import { CHANNELS, type Contact } from '@/lib/moduleTrial';

// "How should we contact you?": WhatsApp, call, SMS or email, and the number when one is needed
export default function ContactFields({ value, onChange, disabled }: { value: Contact; onChange: (next: Contact) => void; disabled?: boolean }) {
  return (
    <fieldset className="contact-fields" disabled={disabled}>
      <legend>How should we contact you?</legend>
      <div className="contact-ways">
        {CHANNELS.map((c) => (
          <label key={c.key}>
            <input type="radio" name="contact-way" checked={value.channel === c.key} onChange={() => onChange({ ...value, channel: c.key })} />
            {c.label}
          </label>
        ))}
      </div>
      {value.channel !== 'email' && (
        <label className="contact-phone">Phone number, with country code
          <input type="tel" inputMode="tel" autoComplete="tel" maxLength={20} value={value.phone} placeholder="+971 50 123 4567"
            onChange={(e) => onChange({ ...value, phone: e.target.value })} />
        </label>
      )}
    </fieldset>
  );
}
