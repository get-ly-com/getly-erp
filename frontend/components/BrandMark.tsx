import { useId } from 'react';

/** ErpJoy's seven module colours, top to bottom: Money, Sales, Buying, Stock, People, Projects, Service. */
export const BRAND_STRIPES = ['#2457F5', '#1F74F0', '#1A90E0', '#14A9C9', '#10BCA6', '#19C27F', '#2BC45E'] as const;

/** The ErpJoy app tile: seven stripes with a smile cut out. Decorative, so hidden from screen readers. */
export function BrandMark({ size = 26, className }: { size?: number; className?: string }) {
  const id = useId().replace(/:/g, '');
  return (
    <svg viewBox="0 0 64 64" width={size} height={size} className={className} aria-hidden="true" focusable="false">
      <defs>
        <clipPath id={`ej-clip-${id}`}><rect x="5" y="5" width="54" height="54" rx="16" /></clipPath>
        <mask id={`ej-smile-${id}`}>
          <rect width="64" height="64" fill="#fff" />
          <path d="M20 38c6 8 18 8 24 0" stroke="#000" strokeWidth="5" strokeLinecap="round" fill="none" />
        </mask>
      </defs>
      <g clipPath={`url(#ej-clip-${id})`} mask={`url(#ej-smile-${id})`}>
        {BRAND_STRIPES.map((colour, i) => <rect key={colour} y={5 + i * 8} width="64" height="5" fill={colour} />)}
      </g>
    </svg>
  );
}

/** Tile plus the "erpjoy" wordmark, as a link home. */
export function BrandLockup({ href = '/dashboard/today', className = 'sidebar-brand', size = 26 }: { href?: string; className?: string; size?: number }) {
  return (
    <a href={href} className={className} aria-label="ErpJoy home">
      <BrandMark size={size} />
      <span>erpjoy</span>
    </a>
  );
}
