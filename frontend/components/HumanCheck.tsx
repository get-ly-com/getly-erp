import { useEffect, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import Modal from '@/components/Modal';
import { SITE_KEY } from '@/lib/humanCheck';

const SRC = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
type Turnstile = { render: (el: HTMLElement, options: Record<string, unknown>) => string; remove: (id: string) => void };
const tool = () => (window as unknown as { turnstile?: Turnstile }).turnstile;

let loading: Promise<void> | null = null;
const load = () => {
  loading ||= new Promise<void>((resolve, reject) => {
    const tag = document.createElement('script');
    tag.src = SRC;
    tag.async = true;
    tag.onload = () => resolve();
    tag.onerror = () => { loading = null; tag.remove(); reject(new Error('blocked')); };
    document.head.appendChild(tag);
  });
  return loading;
};

// Cloudflare's robot check. onAnswer gets the answer once passed, and '' when it runs out.
export default function HumanCheck({ onAnswer }: { onAnswer: (answer: string) => void }) {
  const box = useRef<HTMLDivElement>(null);
  const answer = useRef(onAnswer);
  answer.current = onAnswer;
  const [failed, setFailed] = useState(false);
  const [tries, setTries] = useState(0);

  useEffect(() => {
    let id = '';
    let gone = false;
    load().then(() => {
      if (gone || !box.current) return;
      id = tool()?.render(box.current, {
        sitekey: SITE_KEY,
        callback: (token: string) => { setFailed(false); answer.current(token); },
        'expired-callback': () => answer.current(''),
        'error-callback': () => { answer.current(''); setFailed(true); return true; }
      }) || '';
    }).catch(() => { if (!gone) setFailed(true); });
    return () => { gone = true; if (id) tool()?.remove(id); };
  }, [tries]);

  return (
    <div>
      <div ref={box} />
      {failed && (
        <div role="alert">
          <p className="error">The robot check didn’t load. Switch off any ad blocker for this page, then try again.</p>
          <button type="button" onClick={() => { setFailed(false); setTries((n) => n + 1); }}>Try again</button>
        </div>
      )}
    </div>
  );
}

// Opens the check in a dialog and gives back Cloudflare's answer. Closing the dialog stops the sign-up with a clear message.
export function askHuman(): Promise<string> {
  const host = document.createElement('div');
  document.body.appendChild(host);
  const root = createRoot(host);
  return new Promise<string>((resolve, reject) => {
    const end = () => setTimeout(() => { root.unmount(); host.remove(); }, 0);   // after this render, not during it
    const cancel = () => { end(); reject(new Error('Finish the robot check to create your company.')); };
    root.render(
      <Modal title="One quick check" onClose={cancel}>
        <p className="muted">This keeps robots from opening companies. It takes a few seconds.</p>
        <HumanCheck onAnswer={(answer) => { if (answer) { end(); resolve(answer); } }} />
        <div className="form-actions"><button type="button" onClick={cancel}>Cancel</button></div>
      </Modal>
    );
  });
}
