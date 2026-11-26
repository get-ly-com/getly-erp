// Today's "Where you can win" card, from the company profile the Setup Assistant saved.
// No profile yet: a gentle, hideable prompt to run the research. With one: the position line,
// the moves as a checklist (ticks kept in this browser) and the competitors it was compared with.
import Link from 'next/link';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { hasResearch, movesKey, promptKey, useCompanyProfile } from '@/lib/companyProfile';
import { store } from '@/lib/ui';

export default function EdgeCard({ tenant }: { tenant: string }) {
  const { profile, loading } = useCompanyProfile(tenant);
  const [done, setDone] = useState<string[]>([]);
  const [hidden, setHidden] = useState(true);
  useEffect(() => {
    if (!tenant) return;
    setDone(store.get<string[]>(movesKey(tenant), []));
    setHidden(store.get<boolean>(promptKey(tenant), false));
  }, [tenant]);

  if (!tenant || loading) return null;

  if (!hasResearch(profile)) {
    if (hidden) return null;
    return (
      <section className="card edge-card is-prompt" aria-labelledby="edge-title">
        <div className="edge-prompt">
          <span className="edge-icon" aria-hidden="true"><Icon name="sparkle" /></span>
          <div>
            <h2 id="edge-title">Let the Brain get to know your company</h2>
            <p className="muted">Give it your website and it reads what you sell, finds your competitors and says where you can win. Takes about two minutes and you check everything.</p>
            <div className="edge-actions">
              <Link href="/dashboard/setup/company?research=1" className="button primary small">Research my company</Link>
              <button type="button" className="ghost small always" onClick={() => { store.set(promptKey(tenant), true); setHidden(true); }}>Not now</button>
            </div>
          </div>
        </div>
      </section>
    );
  }

  const moves = profile!.edge?.moves || [];
  const toggle = (move: string) => {
    const next = done.includes(move) ? done.filter((m) => m !== move) : [...done, move];
    setDone(next);
    store.set(movesKey(tenant), next);
  };
  const left = moves.filter((m) => !done.includes(m)).length;

  return (
    <section className="card edge-card" aria-labelledby="edge-title">
      <div className="section-head">
        <div>
          <h2 id="edge-title">Where you can win</h2>
          {profile!.edge?.position && <p className="muted">{profile!.edge.position}</p>}
        </div>
        <Link href="/dashboard/setup/company" className="ghost small button always">Profile</Link>
      </div>
      {moves.length > 0 && (
        <>
          <p className="edge-count">{left ? `${left} of ${moves.length} moves to make` : 'Every move made. Re-run the research for fresh ones.'}</p>
          <ul className="edge-moves">
            {moves.map((move) => (
              <li key={move}>
                <label className={done.includes(move) ? 'is-done' : ''}>
                  <input type="checkbox" checked={done.includes(move)} onChange={() => toggle(move)} />
                  <span>{move}</span>
                </label>
              </li>
            ))}
          </ul>
        </>
      )}
      {profile!.competitors?.length > 0 && (
        <p className="edge-vs muted">
          Compared with {profile!.competitors.slice(0, 4).map((c) => c.name).join(', ')}{profile!.competitors.length > 4 ? ` and ${profile!.competitors.length - 4} more` : ''}.{' '}
          <Link href="/dashboard/brain">Ask the Brain for ideas</Link>
        </p>
      )}
    </section>
  );
}
