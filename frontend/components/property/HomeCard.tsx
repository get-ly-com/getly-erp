import Link from 'next/link';
import { Photo, StatusBadge, styles as s } from '@/components/property/kit';
import { Card, factsLine, placeText, priceText } from '@/lib/property';

export default function HomeCard({ home, currency }: { home: Card; currency: string }) {
  return (
    <Link href={`/dashboard/property/listings/${home.id}`} className={s.home}>
      <span className={s.frame}>
        <Photo src={home.photo} alt="" />
        {home.is_private && <span className={s.tag}>Off-market</span>}
      </span>
      <span className={s.between}>
        <StatusBadge status={home.status} kind={home.kind} />
        <span className="muted small">Ref {home.number}</span>
      </span>
      <span className={s.homeTitle}>{home.title}</span>
      <span className={s.price}>
        {home.price && home.price_on_request
          ? `${priceText({ ...home, price_on_request: false }, currency)} (hidden)`
          : priceText(home, currency)}
      </span>
      <span className="muted small">{[placeText(home), factsLine(home)].filter(Boolean).join(' · ')}</span>
      {home.missing.length > 0 && home.status !== 'closed' && home.status !== 'withdrawn' && (
        <span className={s.todo}>
          {home.missing[0]}
          {home.missing.length > 1 ? `, and ${home.missing.length - 1} more` : ''}
        </span>
      )}
    </Link>
  );
}
