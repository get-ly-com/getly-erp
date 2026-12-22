import { FormEvent, ReactNode, useEffect, useRef, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { MAX_TEXT, MIN_PASSWORD, Sealed, sealMessage } from '@/lib/secureMessage';
import useSubmit from '@/lib/useSubmit';

// Writes and encrypts a secure message. Used by staff (Secure messages, tickets) and by customers in the portal.
// The text is scrambled here in the browser; `send` only gets the scrambled version. The full link is put together
// here too, because the key never comes back from the server.

export type SecureRules = { password: 'choose' | 'required' | 'off'; expiry: 'choose' | 'shown' | 'silent'; burn: 'choose' | 'shown' | 'silent' };
export type SecurePayload = Sealed & { days?: string; burn?: boolean; link_key?: string };
// What would be lost by closing the form now
export type Unsaved = '' | 'text' | 'busy' | 'link';
export type SecureResult = { token: string; path: string; emailed: boolean; link_in_email: boolean; to: string | null; expires_at: string | null; burn: boolean };

export const DAYS: [string, string][] = [['1', '1 day'], ['3', '3 days'], ['7', '7 days'], ['30', '30 days'], ['never', 'No end date']];
const daysLabel = (value: string) => DAYS.find(([v]) => v === value)?.[1] || value;

type ComposeProps = {
  rules: SecureRules; defaultDays: number | null; defaultBurn: boolean; emailFullLink: boolean;
  before?: ReactNode;
  send: (payload: SecurePayload) => Promise<SecureResult>;
  onDone?: () => void;
  onCancel?: () => void;
  onUnsaved?: (what: Unsaved) => void;
};

// The link can't be shown again and unsent text isn't kept anywhere, so leaving either behind asks first
export const okToLeave = async (what: Unsaved): Promise<boolean> => {
  if (what === 'busy') return false;
  if (what === 'link') return confirmDialog('Close without copying the link? You won’t be able to see it again.', { confirmLabel: 'Close anyway', cancelLabel: 'Go back' });
  if (what === 'text') return confirmDialog('Discard this message? It hasn’t been sent.', { confirmLabel: 'Discard', cancelLabel: 'Go back' });
  return true;
};

// The same form in a dialog
export function SecureModal({ title, onClose, ...compose }: Omit<ComposeProps, 'onDone' | 'onCancel' | 'onUnsaved'> & { title: string; onClose: () => void }) {
  const unsaved = useRef<Unsaved>('');
  const close = async () => { if (await okToLeave(unsaved.current)) onClose(); };
  return (
    <Modal title={title} onClose={close}>
      <SecureCompose {...compose} onDone={onClose} onCancel={close} onUnsaved={(what) => { unsaved.current = what; }} />
    </Modal>
  );
}

export default function SecureCompose({ rules, defaultDays, defaultBurn, emailFullLink, before, send, onDone, onCancel, onUnsaved }: ComposeProps) {
  const [text, setText] = useState('');
  const [password, setPassword] = useState('');
  const [days, setDays] = useState(defaultDays === null ? 'never' : String(defaultDays));
  const [burn, setBurn] = useState(defaultBurn);
  const [error, setError] = useState('');
  const [made, setMade] = useState<{ url: string; result: SecureResult; password: boolean } | null>(null);
  const [copied, setCopied] = useState(false);
  const { busy, run } = useSubmit();
  const unsaved: Unsaved = busy ? 'busy' : made ? (copied || made.result.link_in_email ? '' : 'link') : text.trim() ? 'text' : '';
  useEffect(() => { onUnsaved?.(unsaved); return () => onUnsaved?.(''); }, [unsaved]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      setError('');
      try {
        const { sealed, key } = await sealMessage(text, rules.password === 'off' ? '' : password);
        const result = await send({
          ...sealed,
          ...(rules.expiry === 'choose' ? { days } : {}),
          ...(rules.burn === 'choose' ? { burn } : {}),
          ...(emailFullLink ? { link_key: key } : {})
        });
        setCopied(false);
        setMade({ url: `${window.location.origin}${result.path}#${key}`, result, password: sealed.has_password });
        setText('');
        setPassword('');
      } catch (err: any) { setError(err.message || 'That didn’t work. Please try again.'); }
    });
  };

  if (made) return <SecureMade {...made} copied={copied} onCopied={() => setCopied(true)} onDone={async () => { if (await okToLeave(unsaved)) { setMade(null); onDone?.(); } }} />;

  return (
    <form onSubmit={submit} style={{ display: 'grid', gap: 'var(--s-4)' }}>
      {before}
      <label>Message
        <textarea required rows={5} maxLength={MAX_TEXT} value={text} onChange={(e) => setText(e.target.value)} autoComplete="off" spellCheck={false}
          placeholder="Passwords, keys or anything else that shouldn’t sit in an email" />
      </label>
      {rules.password !== 'off' && (
        <label>{rules.password === 'required' ? 'Password' : 'Password (optional)'}
          <input type="text" required={rules.password === 'required'} minLength={MIN_PASSWORD} maxLength={200} value={password}
            onChange={(e) => setPassword(e.target.value)} autoComplete="off" spellCheck={false} />
          <span className="muted small">At least {MIN_PASSWORD} characters. The reader needs it to open the message, so tell them another way. We can’t recover it.</span>
        </label>
      )}
      {rules.expiry === 'choose' && (
        <label>Link works for
          <select value={days} onChange={(e) => setDays(e.target.value)}>{DAYS.map(([v, label]) => <option key={v} value={v}>{label}</option>)}</select>
        </label>
      )}
      {rules.burn === 'choose' && (
        <label className="check" style={{ marginTop: 0 }}>
          <input type="checkbox" checked={burn} onChange={(e) => setBurn(e.target.checked)} /> Delete the message once it has been read
        </label>
      )}
      {(rules.expiry === 'shown' || rules.burn === 'shown') && (
        <p className="muted small" style={{ margin: 0 }}>
          {rules.expiry === 'shown' && (defaultDays === null ? 'The link has no end date. ' : `The link works for ${daysLabel(String(defaultDays))}. `)}
          {rules.burn === 'shown' && (defaultBurn ? 'The message is deleted once it has been read.' : 'The message can be read more than once.')}
        </p>
      )}
      {error && <p className="error" role="alert" style={{ margin: 0 }}>{error}</p>}
      <div className="form-actions" style={{ gap: 8 }}>{onCancel && <button type="button" className="always" onClick={onCancel}>Cancel</button>}<button className="primary" disabled={busy || !text.trim()} aria-busy={busy || undefined}>{busy ? 'Encrypting…' : 'Create secure message'}</button></div>
    </form>
  );
}

function SecureMade({ url, result, password, copied, onCopied, onDone }: { url: string; result: SecureResult; password: boolean; copied: boolean; onCopied: () => void; onDone: () => void }) {
  const [blocked, setBlocked] = useState(false);
  const copy = async () => {
    try { await navigator.clipboard.writeText(url); setBlocked(false); onCopied(); } catch { setBlocked(true); }
  };
  const who = result.to || 'the reader';
  return (
    <div style={{ display: 'grid', gap: 'var(--s-4)' }}>
      <div>
        <h3 style={{ margin: '0 0 6px' }}>Your secure message is ready</h3>
        <p style={{ margin: 0 }}>
          {result.link_in_email ? `We’re emailing the link to ${who}. You can also copy it here.`
            : result.emailed ? `We’re emailing ${who} that a message is waiting, without the link. Copy the link and give it to them yourself, for example by phone message or chat.`
              : `Copy the link and give it to ${who}.`}
        </p>
      </div>
      <label>Link
        <input readOnly value={url} onCopy={onCopied} onFocus={(e) => e.target.select()} style={{ fontFamily: 'var(--font-mono)' }} />
      </label>
      <p className="muted small" style={{ margin: 0 }}>
        This is the only time you’ll see this link. {password ? 'Give them the password separately. ' : ''}
        {result.burn ? 'Don’t open it yourself: it can be read once.' : password ? 'It can be read more than once.' : 'Anyone with the link can read the message.'}
      </p>
      {blocked && <p className="error" role="alert" style={{ margin: 0 }}>Your browser didn’t allow copying. Select the link and copy it yourself.</p>}
      <div className="form-actions" style={{ gap: 8 }}>
        <button type="button" className="primary always" onClick={copy}><Icon name={copied ? 'check' : 'copy'} size={16} />{copied ? 'Copied' : 'Copy link'}</button>
        <button type="button" className="always" onClick={onDone}>Done</button>
      </div>
    </div>
  );
}
