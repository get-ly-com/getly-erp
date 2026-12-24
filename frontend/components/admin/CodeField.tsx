// The two-step code asked for again before a change that matters (lib/newCode.ts checks it)
export default function CodeField({ id, value, error, onChange }: { id: string; value: string; error?: string; onChange: (value: string) => void }) {
  return (
    <label htmlFor={id}>Your two-step code
      <input id={id} inputMode="numeric" autoComplete="one-time-code" maxLength={7} value={value} onChange={(e) => onChange(e.target.value)}
        aria-invalid={error ? true : undefined} aria-describedby={`${id}-note`} />
      <span id={`${id}-note`} className={error ? 'small' : 'muted small'} style={error ? { color: 'var(--danger)' } : undefined}>{error || 'The 6 digits in your authenticator app now.'}</span>
    </label>
  );
}
