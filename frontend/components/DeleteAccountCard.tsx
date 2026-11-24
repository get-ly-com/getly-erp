import { useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// "Delete my account" (Google Play and the App Store require it inside the app).
// Nothing is deleted here: we email a one-time link to the signed-in account's address. Confirming it files a
// deletion request with Get-ly (migration 1010), which is carried out within 30 days. Same flow as
// https://get-ly.com/delete-account/ for people who can't sign in.
export default function DeleteAccountCard() {
  const [asking, setAsking] = useState(false);
  const [sentTo, setSentTo] = useState('');
  const { busy, run } = useSubmit();

  const send = () => run(async () => {
    try {
      const res = await rpc<{ ok: boolean; email: string }>('marketing', 'account_deletion_request_mine', {}, false);
      setSentTo(res.email || 'your email');
      setAsking(false);
      toast.success('Check your email', { detail: 'Open the link we sent to confirm. Nothing is deleted until you do.' });
    } catch (err: any) {
      toast.error('We couldn’t send the email', { detail: err.message });
    }
  });

  return (
    <div className="card" id="delete-account" style={{ display: 'grid', gap: 10 }}>
      <h2 style={{ margin: 0 }}>Delete my account</h2>
      <p className="muted" style={{ margin: 0 }}>
        Ask Get-ly to delete your sign-in and personal data. We email you a link to confirm first, then do it within 30 days.
        If you are the only owner of a company, we will ask whether to hand it over or close it.
        Records the law makes us keep, such as invoices, may stay for as long as tax rules require.{' '}
        <a href="https://get-ly.com/privacy/#delete" target="_blank" rel="noreferrer">How deletion works</a>
      </p>
      {sentTo ? (
        <p style={{ margin: 0 }} role="status"><strong>Email sent to {sentTo}.</strong> Open the link in it within 24 hours to confirm. Didn’t get it? Check spam, or try again in a few minutes.</p>
      ) : asking ? (
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
          <span>We will email you a link to confirm. Continue?</span>
          <button className="danger primary" disabled={busy} onClick={send}>Yes, email me the link</button>
          <button className="ghost" disabled={busy} onClick={() => setAsking(false)}>Cancel</button>
        </div>
      ) : (
        <div><button className="ghost danger" onClick={() => setAsking(true)}>Delete my account</button></div>
      )}
    </div>
  );
}
