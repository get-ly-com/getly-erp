import { useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { route } from '@/lib/discoveryClient';
import type { SetupIdea } from '@/lib/discoveryFinder';
import useSubmit from '@/lib/useSubmit';
import { message } from './types';

// Reads the company's own website and suggests the ideal customer and segments. The person picks what to keep.
export default function SiteSetup({ minScore, hasProfile, onSaved }: { minScore: number; hasProfile: boolean; onSaved: () => void }) {
  const [website, setWebsite] = useState('');
  const [idea, setIdea] = useState<SetupIdea | null>(null);
  const [keep, setKeep] = useState<Record<string, boolean>>({});
  const work = useSubmit();

  const read = () => work.run(async () => {
    try {
      const r = await route<SetupIdea & { skipped?: boolean; message?: string }>('setup', { website });
      if (r.skipped) { toast.info('Nothing read', { detail: r.message }); return; }
      setIdea(r);
      setKeep(Object.fromEntries(r.segments.map((s) => [s.name, true])));
    } catch (err) { toast.error('Website not read', { detail: message(err) }); }
  });

  const save = () => work.run(async () => {
    if (!idea) return;
    const failed: SetupIdea['segments'] = []; let why = '';
    try {
      await rpc('discovery', 'save_profile', { p_ideal: idea.ideal_customer, p_offer: idea.offer, p_min_score: minScore });
    } catch (err) { toast.error('Not saved', { detail: message(err) }); return; }
    for (const s of idea.segments.filter((x) => keep[x.name])) {
      try { await rpc('discovery', 'save_segment', { p_segment: null, p_data: s }); }
      catch (err) { failed.push(s); why = message(err); }
    }
    // What didn't save stays on screen, so nobody pays to read the website again
    if (failed.length) toast.error(`${failed.length === 1 ? 'One segment wasn’t' : `${failed.length} segments weren’t`} saved`, { detail: why });
    else toast.success('Saved', { detail: 'Pick a segment under Find companies to search for it.' });
    setIdea(failed.length ? { ...idea, segments: failed } : null);
    onSaved();
  });

  return (
    <Card title="Start from your website" aside="Nothing is saved until you press Save">
      <form className="form-actions" style={{ marginTop: 0 }} onSubmit={(e) => { e.preventDefault(); read(); }}>
        <input aria-label="Your website" placeholder="yourcompany.com" value={website} maxLength={200} onChange={(e) => setWebsite(e.target.value)} style={{ maxWidth: 320 }} />
        <button type="submit" disabled={work.busy || !website.trim()}>{work.busy && !idea ? 'Reading…' : 'Read my website'}</button>
      </form>
      {idea && (
        <div className="stack" style={{ gap: 12, marginTop: 16 }}>
          <label>What you sell<textarea rows={2} maxLength={1000} value={idea.offer} onChange={(e) => setIdea({ ...idea, offer: e.target.value })} /></label>
          <label>Who buys it<textarea rows={4} maxLength={2000} value={idea.ideal_customer} onChange={(e) => setIdea({ ...idea, ideal_customer: e.target.value })} /></label>
          {idea.segments.length > 0 && (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Keep</th><th>Segment</th><th>Why they would buy</th><th className="num">Fit</th></tr></thead>
                <tbody>
                  {idea.segments.map((s) => (
                    <tr key={s.name}>
                      <td><input type="checkbox" aria-label={`Keep ${s.name}`} checked={Boolean(keep[s.name])} onChange={(e) => setKeep({ ...keep, [s.name]: e.target.checked })} /></td>
                      <td className="wrap"><strong>{s.name}</strong><div className="muted small">{s.who}</div></td>
                      <td className="wrap small">{s.why}</td>
                      <td className="num">{s.fit ?? '–'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {hasProfile && <p className="muted small" style={{ margin: 0 }}>Saving replaces the ideal customer you have now.</p>}
          <div className="form-actions">
            <button className="primary" disabled={work.busy || !idea.offer.trim() || !idea.ideal_customer.trim()} onClick={save}>Save</button>
            <button className="ghost" disabled={work.busy} onClick={() => setIdea(null)}>Discard</button>
          </div>
        </div>
      )}
    </Card>
  );
}
