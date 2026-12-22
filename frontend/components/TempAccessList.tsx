import { ReactNode } from 'react';
import { Area, LEVEL_LABEL, STATUS_LABEL, STATUS_TONE, TempLink, isOpen, timeLeft, when } from '@/lib/tempAccess';
import s from '@/styles/tempAccess.module.css';

// Links as simple rows: who, what they can open, how long is left
export default function TempAccessList({ links, areas, now, actions }: { links: TempLink[]; areas: Area[]; now: number; actions: (l: TempLink) => ReactNode }) {
  const nameOf = (key: string) => areas.find((a) => a.key === key)?.name || key;
  return (
    <div className={s.list}>
      {links.map((l) => (
        <div key={l.id} className={s.item}>
          <div>
            <div className={s.name}>
              <strong>{l.name}</strong>
              <span className={`badge ${STATUS_TONE[l.status]}`}>{STATUS_LABEL[l.status]}</span>
              {isOpen(l) && !l.has_pin && <span className="chip">No PIN</span>}
              {isOpen(l) && l.pin_locked && <span className="badge failed">{l.pin_blocked ? 'Too many wrong PINs' : 'PIN locked for now'}</span>}
            </div>
            <p className={s.meta}>
              {l.company && <>{l.company} · </>}{LEVEL_LABEL[l.level]}: {l.areas.map(nameOf).join(', ')}
            </p>
            <p className={s.meta}>
              {isOpen(l) ? <>{timeLeft(l.ends_at, now)}, until {when(l.ends_at)}</> : <>{l.end_reason || 'Ended'}{l.ended_at && `, ${when(l.ended_at)}`}</>}
              {' · '}{l.opens ? `opened ${l.opens} time${l.opens === 1 ? '' : 's'}, last active ${when(l.last_seen_at)}` : 'not opened yet'}
              {l.created_by && <> · made by {l.created_by}</>}
            </p>
            {l.status === 'paused' && <p className={s.meta}>Paused because the person who approved it is no longer an owner or admin, or temporary access is switched off.</p>}
            {l.note && <p className={s.meta}>{l.note}</p>}
          </div>
          <div className={s.actions}>{actions(l)}</div>
        </div>
      ))}
    </div>
  );
}
