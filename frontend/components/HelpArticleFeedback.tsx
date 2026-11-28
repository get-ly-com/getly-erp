import { useEffect, useState } from 'react';
import { HelpVote, helpFeedbackApi } from '@/lib/help';
import s from '@/styles/help.module.css';

// "Was this helpful?" under a help article in the Help drawer (migration 1610). One answer per person per article;
// after "No" it asks what was missing. Platform admins read the answers on the Help articles tab of /dashboard/platform.
// If the feedback functions are not available (migration not applied yet), this renders nothing.
export default function HelpArticleFeedback({ slug }: { slug: string }) {
  const [vote, setVote] = useState<HelpVote | null>(null);
  const [hidden, setHidden] = useState(false);
  const [note, setNote] = useState('');
  const [asking, setAsking] = useState(false);
  const [busy, setBusy] = useState(false);
  const [saved, setSaved] = useState('');

  useEffect(() => {
    let live = true;
    setVote(null); setHidden(false); setAsking(false); setSaved(''); setNote('');
    helpFeedbackApi.mine(slug)
      .then((v) => { if (live) { setVote(v || { helpful: null, note: null }); setNote(v?.note || ''); } })
      .catch(() => { if (live) setHidden(true); });
    return () => { live = false; };
  }, [slug]);

  if (hidden || !vote) return null;

  const send = async (helpful: boolean | null, text?: string) => {
    setBusy(true);
    try {
      const v = await helpFeedbackApi.save(slug, helpful, text);
      setVote(v);
      setAsking(helpful === false && text === undefined);
      setSaved(helpful === null ? '' : helpful && text === undefined ? 'Thanks, glad it helped.' : text !== undefined ? 'Thanks, we will use this to improve the article.' : '');
    } catch {
      setSaved('Your answer could not be saved just now.');
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className={s.feedback} aria-labelledby={`help-fb-${slug}`}>
      <div className={s.feedbackRow}>
        <span id={`help-fb-${slug}`}>Was this helpful?</span>
        <button type="button" className={`small ${vote.helpful === true ? 'primary' : 'ghost'}`} aria-pressed={vote.helpful === true}
          disabled={busy} onClick={() => send(vote.helpful === true ? null : true)}>Yes</button>
        <button type="button" className={`small ${vote.helpful === false ? 'primary' : 'ghost'}`} aria-pressed={vote.helpful === false}
          disabled={busy} onClick={() => (vote.helpful === false ? send(null) : send(false))}>No</button>
      </div>
      {asking && (
        <form className={s.feedbackNote} onSubmit={(e) => { e.preventDefault(); send(false, note); }}>
          <label>What was missing or unclear? (optional)
            <textarea maxLength={500} rows={3} value={note} onChange={(e) => setNote(e.target.value)} />
          </label>
          <div className={s.supportActions}>
            <button className="small primary" disabled={busy || !note.trim()}>Send</button>
            <button type="button" className="small ghost" onClick={() => { setAsking(false); setSaved('Thanks for letting us know.'); }}>Skip</button>
          </div>
        </form>
      )}
      {saved && <p className="muted small" role="status">{saved}</p>}
    </section>
  );
}
