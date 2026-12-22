import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';

// Candidate emails and their private status page (9210)

export type CandidateSettings = { emails_on: boolean; tell_rejected: boolean; can_edit: boolean; demo: boolean; daily_limit: number };

// Null while loading, or when 9210 is not in the database yet: the screens then look as before
export function useCandidateSettings() {
  const [settings, setSettings] = useState<CandidateSettings | null>(null);
  useEffect(() => {
    let live = true;
    rpc('hr', 'candidate_settings_get').then((data) => { if (live) setSettings(data); }).catch(() => { if (live) setSettings(null); });
    return () => { live = false; };
  }, []);
  return { settings, setSettings };
}

export function CandidateEmailsCard() {
  const { settings, setSettings } = useCandidateSettings();
  const { busy, run } = useSubmit();
  if (!settings?.can_edit) return null;
  const save = (change: Partial<CandidateSettings>) => run(async () => {
    const next = { ...settings, ...change };
    try {
      setSettings(await rpc('hr', 'candidate_settings_save', { p_emails_on: next.emails_on, p_tell_rejected: next.tell_rejected }));
      toast.success('Saved');
    } catch (err: any) {
      toast.error('Could not save', { detail: err.message });
    }
  });
  return (
    <div className="card stack">
      <div>
        <h2 style={{ margin: 0 }}>Candidate emails</h2>
        <p className="muted" style={{ margin: 0 }}>Keep applicants informed when they apply, when you start reviewing, and about interviews and offers. Each email links to their own
          private page, where they can see their stage and answer an offer.</p>
      </div>
      <label className={s.check}><input type="checkbox" disabled={busy} checked={settings.emails_on} onChange={(e) => save({ emails_on: e.target.checked })} /> Email candidates automatically</label>
      <label className={s.check}><input type="checkbox" disabled={busy} checked={settings.tell_rejected} onChange={(e) => save({ tell_rejected: e.target.checked })} /> Tell people
        when they are not moving forward. Your reason is never shown.</label>
      <p className="muted small" style={{ margin: 0 }}>{settings.demo ? 'Demo companies don’t send email.' : `Up to ${settings.daily_limit} candidate emails a day, and at most half of those for new applications. If one can’t be sent, the applicant’s history says so.`}</p>
    </div>
  );
}

export function CandidateLink({ applicantId }: { applicantId: string }) {
  const { busy, run } = useSubmit();
  const copy = (reset: boolean) => run(async () => {
    try {
      const token = await rpc('hr', 'candidate_link', { p_applicant: applicantId, p_reset: reset });
      const url = `${window.location.origin}/candidate/${token}`;
      try {
        await navigator.clipboard.writeText(url);
        toast.success(reset ? 'New link copied' : 'Link copied', { detail: reset ? 'The old link no longer works.' : 'It shows their stage, interviews and offer. Send it only to them.' });
      } catch {
        toast.info('Their page', { detail: url });
      }
    } catch (err: any) {
      toast.error('Could not get the link', { detail: err.message });
    }
  });
  return (
    <div><span>Their page</span><span>
      <button className="small" disabled={busy} onClick={() => copy(false)}>Copy link</button>{' '}
      <button className="small ghost" disabled={busy} onClick={() => copy(true)}>Replace link</button>
    </span></div>
  );
}
