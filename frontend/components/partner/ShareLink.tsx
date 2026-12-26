import { useState } from 'react';
import { type Kind, messages } from '@/lib/partnerScale';

// The partner's own link, with messages ready to send to people they know
export default function ShareLink({ code, kind, signups, paying }: { code: string; kind: Kind; signups: number; paying: number }) {
  const link = `${window.location.origin}/p/${code}`;
  const [copied, setCopied] = useState('');
  const [failed, setFailed] = useState(false);
  const copy = async (what: string, text: string) => { try { await navigator.clipboard.writeText(text); setCopied(what); setFailed(false); } catch { setFailed(true); } };
  return (
    <section className="card" style={{ margin: '16px 0' }}>
      <h2>Your partner link</h2>
      <p style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}><code style={{ userSelect: 'all' }}>{link}</code><button type="button" onClick={() => copy('link', link)}>{copied === 'link' ? 'Copied' : 'Copy link'}</button></p>
      <p className="muted">Anyone who signs up through this link becomes your customer automatically. {signups} signed up, {paying} paying.</p>
      {failed && <p role="alert">Your browser did not allow copying. Select the text and copy it yourself.</p>}
      <h3>Messages you can send</h3>
      <p className="muted">Change them to sound like you. Send them only to people who know you or asked to hear from you.</p>
      {messages(kind, link).map((m) => (
        <div key={m.title} style={{ borderTop: '1px solid var(--border)', padding: '12px 0' }}>
          <b>{m.title}</b><p style={{ whiteSpace: 'pre-wrap', margin: '4px 0 8px' }}>{m.text}</p>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button type="button" onClick={() => copy(m.title, m.text)}>{copied === m.title ? 'Copied' : 'Copy'}</button>
            <a className="button" target="_blank" rel="noopener noreferrer" href={`https://wa.me/?text=${encodeURIComponent(m.text)}`}>WhatsApp</a>
            <a className="button" href={`mailto:?subject=${encodeURIComponent('Something for your business')}&body=${encodeURIComponent(m.text)}`}>Email</a>
          </div>
        </div>
      ))}
    </section>
  );
}
