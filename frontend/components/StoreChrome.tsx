import Link from 'next/link';
import { CSSProperties, ReactNode, RefObject, useEffect, useId, useRef, useState } from 'react';
import Icon from '@/components/Icon';
import c from '@/styles/storeChrome.module.css';

// The public shop's frame and shopping parts, shared by every theme: header with menu and live search, the bag
// drawer, filter and sort, photo viewer, reviews, related products, the sticky buy bar and the footer.
// Patterns follow the large stores (Depop, lululemon, Walmart, Etsy, Shop, SKIMS, Gymshark on Mobbin): a search box
// in the header, category links under it, a slide-out bag, photo-first cards and a filter sheet on phones.

export type Mini = { id: string; name: string; price: number; photo?: string | null; href: string; available?: number; was?: number | null };
export type NavLink = { label: string; href: string; on?: boolean };

export const BagIcon = ({ size = 22 }: { size?: number }) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
    <path d="M5 8h14l-1.2 11.1a2 2 0 0 1-2 1.9H8.2a2 2 0 0 1-2-1.9L5 8Z" /><path d="M9 10V6.5a3 3 0 0 1 6 0V10" />
  </svg>
);
export const HeartIcon = ({ on, size = 20 }: { on?: boolean; size?: number }) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill={on ? 'currentColor' : 'none'} stroke="currentColor" strokeWidth="1.7" strokeLinejoin="round" aria-hidden="true">
    <path d="M12 20.3s-7.5-4.6-9.2-9.3C1.6 7.6 3.9 4.5 7.2 4.5c2 0 3.4 1.1 4.8 2.9 1.4-1.8 2.8-2.9 4.8-2.9 3.3 0 5.6 3.1 4.4 6.5-1.7 4.7-9.2 9.3-9.2 9.3Z" />
  </svg>
);
const Stars = ({ value, size = 14 }: { value: number; size?: number }) => (
  <span className={c.stars} style={{ fontSize: size }} aria-hidden="true">
    <span className={c.starsOff}>★★★★★</span>
    <span className={c.starsOn} style={{ width: `${Math.max(0, Math.min(5, value)) * 20}%` }}>★★★★★</span>
  </span>
);

// ------------------------------------------------------------------ drawer and sheet

function useDialog(open: boolean, onClose: () => void, box: RefObject<HTMLDivElement>) {
  useEffect(() => {
    if (!open) return undefined;
    const before = document.activeElement as HTMLElement | null;
    const overflow = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    const t = setTimeout(() => box.current?.querySelector<HTMLElement>('[data-autofocus], button, a, input, select')?.focus(), 30);
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') { e.preventDefault(); onClose(); return; }
      if (e.key !== 'Tab' || !box.current) return;
      const items = Array.from(box.current.querySelectorAll<HTMLElement>('a[href], button:not([disabled]), input:not([disabled]), select, textarea, [tabindex="0"]'));
      if (!items.length) return;
      const first = items[0];
      const last = items[items.length - 1];
      if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
      else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
    };
    document.addEventListener('keydown', onKey);
    return () => {
      clearTimeout(t);
      document.removeEventListener('keydown', onKey);
      document.body.style.overflow = overflow;
      before?.focus?.();
    };
  }, [open]);
}

export function Drawer({ open, onClose, side = 'right', title, children, foot }: {
  open: boolean; onClose: () => void; side?: 'left' | 'right' | 'bottom'; title: string; children: ReactNode; foot?: ReactNode;
}) {
  const box = useRef<HTMLDivElement>(null);
  const id = useId();
  useDialog(open, onClose, box);
  if (!open) return null;
  return (
    <div className={c.scrim} onMouseDown={(e) => { if (e.target === e.currentTarget) onClose(); }}>
      <div ref={box} role="dialog" aria-modal="true" aria-labelledby={id} className={`${c.drawer} ${side === 'left' ? c.left : side === 'bottom' ? c.bottom : c.right}`}>
        <div className={c.drawerHead}>
          <h2 id={id}>{title}</h2>
          <button type="button" className={c.iconBtn} onClick={onClose} aria-label="Close"><Icon name="x" size={20} /></button>
        </div>
        <div className={c.drawerBody}>{children}</div>
        {foot && <div className={c.drawerFoot}>{foot}</div>}
      </div>
    </div>
  );
}

// ------------------------------------------------------------------ header

export function StoreHeader({ name, logo, home, nav, help, query, onQuery, onSearch, suggest, money, savedCount, savedOn, onSaved, bagCount, bagLabel, onBag, checkout, onKeepShopping }: {
  name: string; logo: ReactNode; home: string; nav: NavLink[]; help: NavLink[];
  query: string; onQuery: (q: string) => void; onSearch: () => void; suggest: Mini[]; money: (n: number) => string;
  savedCount: number; savedOn: boolean; onSaved: () => void; bagCount: number; bagLabel: string; onBag: () => void;
  checkout: boolean; onKeepShopping: () => void;
}) {
  const [menu, setMenu] = useState(false);
  const [phoneSearch, setPhoneSearch] = useState(false);
  const [focus, setFocus] = useState(false);
  const [bump, setBump] = useState(false);
  const last = useRef(bagCount);
  useEffect(() => {
    if (bagCount > last.current) { setBump(true); const t = setTimeout(() => setBump(false), 450); last.current = bagCount; return () => clearTimeout(t); }
    last.current = bagCount;
    return undefined;
  }, [bagCount]);

  const search = (where: 'bar' | 'phone') => (
    <div className={c.searchWrap} onFocus={() => setFocus(true)}
      onBlur={(e) => { if (!e.currentTarget.contains(e.relatedTarget as Node)) setFocus(false); }}>
      <form role="search" className={c.search} onSubmit={(e) => { e.preventDefault(); setFocus(false); setPhoneSearch(false); onSearch(); }}>
        <Icon name="search" size={18} />
        <input type="search" placeholder={`Search ${name}`} aria-label="Search products" maxLength={80} value={query}
          autoFocus={where === 'phone'} onChange={(e) => onQuery(e.target.value)} />
        {query && <button type="button" className={c.clear} onClick={() => onQuery('')} aria-label="Clear the search"><Icon name="x" size={16} /></button>}
      </form>
      {focus && query.trim() && (
        <div className={c.suggest}>
          {suggest.length ? (
            <>
              <p className={c.suggestHead}>Products</p>
              <ul>
                {suggest.slice(0, 5).map((p) => (
                  <li key={p.id}>
                    <Link href={p.href} onClick={() => { setFocus(false); setPhoneSearch(false); }}>
                      <span className={c.suggestPic}>{p.photo ? <img src={p.photo} alt="" referrerPolicy="no-referrer" /> : null}</span>
                      <span className={c.suggestName}>{p.name}</span>
                      <span className={c.suggestPrice}>{money(p.price)}</span>
                    </Link>
                  </li>
                ))}
              </ul>
              <button type="button" className={c.suggestAll} onClick={() => { setFocus(false); setPhoneSearch(false); onSearch(); }}>
                See all results for “{query.trim()}”<Icon name="arrow-right" size={16} />
              </button>
            </>
          ) : <p className={c.suggestNone}>Nothing matches “{query.trim()}”. Try fewer words.</p>}
        </div>
      )}
    </div>
  );

  return (
    <header className={c.head}>
      <div className={c.headRow}>
        <button type="button" className={`${c.iconBtn} ${c.phoneOnly}`} onClick={() => setMenu(true)} aria-label="Open the menu"><Icon name="menu" size={22} /></button>
        <Link href={home} className={c.brand} aria-label={`${name} home`}>{logo}<span>{name}</span></Link>
        <div className={c.deskOnly} style={{ flex: 1, minWidth: 0, maxWidth: 520 }}>{!checkout && search('bar')}</div>
        <div className={c.actions}>
          {!checkout && <button type="button" className={`${c.iconBtn} ${c.phoneOnly}`} onClick={() => setPhoneSearch((v) => !v)} aria-label="Search" aria-expanded={phoneSearch}><Icon name="search" size={21} /></button>}
          {!checkout && (
            <button type="button" className={`${c.iconBtn} ${c.withCount}`} onClick={onSaved} aria-pressed={savedOn} aria-label={`Saved items${savedCount ? `, ${savedCount}` : ''}`}>
              <HeartIcon on={savedOn || savedCount > 0} />{savedCount > 0 && <span className={c.count}>{savedCount}</span>}
            </button>
          )}
          {checkout ? (
            <button type="button" className={c.textBtn} onClick={onKeepShopping}><Icon name="chevron-left" size={16} />Keep shopping</button>
          ) : (
            <button type="button" className={`${c.iconBtn} ${c.withCount} ${bump ? c.bump : ''}`} onClick={onBag} aria-label={bagLabel}>
              <BagIcon />{bagCount > 0 && <span className={c.count}>{bagCount > 99 ? '99+' : bagCount}</span>}
            </button>
          )}
        </div>
      </div>
      {phoneSearch && !checkout && <div className={`${c.phoneSearch} ${c.phoneOnly}`}>{search('phone')}</div>}
      {!checkout && nav.length > 1 && (
        <nav className={`${c.navRow} ${c.deskOnly}`} aria-label="Collections">
          <ul>
            {nav.map((l) => <li key={l.href}><Link href={l.href} aria-current={l.on ? 'page' : undefined} className={l.on ? c.navOn : undefined}>{l.label}</Link></li>)}
          </ul>
          <ul className={c.navHelp}>{help.map((l) => <li key={l.href}><Link href={l.href}>{l.label}</Link></li>)}</ul>
        </nav>
      )}
      <Drawer open={menu} onClose={() => setMenu(false)} side="left" title={name}>
        <nav aria-label="Shop menu" className={c.menu}>
          <p className={c.menuHead}>Shop</p>
          <ul>{nav.map((l) => <li key={l.href}><Link href={l.href} onClick={() => setMenu(false)} aria-current={l.on ? 'page' : undefined}>{l.label}<Icon name="chevron-right" size={18} /></Link></li>)}</ul>
          <p className={c.menuHead}>Help</p>
          <ul>
            <li><button type="button" onClick={() => { setMenu(false); onSaved(); }}>Saved items{savedCount ? ` (${savedCount})` : ''}<Icon name="chevron-right" size={18} /></button></li>
            {help.map((l) => <li key={l.href}><Link href={l.href} onClick={() => setMenu(false)}>{l.label}<Icon name="chevron-right" size={18} /></Link></li>)}
          </ul>
        </nav>
      </Drawer>
    </header>
  );
}

// ------------------------------------------------------------------ bag drawer

export type BagLine = { id: string; name: string; photo?: string | null; price: number; quantity: number; max: number; href: string; note?: string };

export function BagDrawer({ open, onClose, lines, money, subtotal, freeOver, onQty, onCheckout, extras, onAdd, accentStyle, justAdded }: {
  open: boolean; onClose: () => void; lines: BagLine[]; money: (n: number) => string; subtotal: number; freeOver: number | null;
  onQty: (id: string, q: number) => void; onCheckout: () => void; extras: Mini[]; onAdd: (id: string) => void; accentStyle?: CSSProperties; justAdded?: string;
}) {
  const left = freeOver ? Math.max(0, freeOver - subtotal) : 0;
  const pct = freeOver ? Math.min(100, (subtotal / freeOver) * 100) : 0;
  const count = lines.reduce((n, l) => n + l.quantity, 0);
  return (
    <Drawer open={open} onClose={onClose} title={count ? `Your bag (${count})` : 'Your bag'}
      foot={lines.length ? (
        <>
          <div className={c.bagTotal}><span>Subtotal</span><strong>{money(subtotal)}</strong></div>
          <p className={c.bagNote}>Delivery and tax are worked out at checkout.</p>
          <button type="button" className={`primary ${c.bigBtn}`} style={accentStyle} onClick={onCheckout} data-autofocus>Checkout</button>
          <button type="button" className={c.linkBtn} onClick={onClose}>Keep shopping</button>
        </>
      ) : undefined}>
      {justAdded && <p className={c.added} role="status"><Icon name="check" size={16} />{justAdded} is in your bag</p>}
      {freeOver ? (
        <div className={c.freeBar}>
          <p>{left > 0 ? <>You are <strong>{money(left)}</strong> away from free delivery</> : <>Your order gets <strong>free delivery</strong></>}</p>
          <span className={c.track}><span style={{ width: `${pct}%` }} /></span>
        </div>
      ) : null}
      {lines.length === 0 ? (
        <div className={c.bagEmpty}>
          <BagIcon size={40} />
          <p>Your bag is empty</p>
          <button type="button" onClick={onClose}>Start shopping</button>
        </div>
      ) : (
        <ul className={c.bagList}>
          {lines.map((l) => (
            <li key={l.id}>
              <Link href={l.href} className={c.bagPic} onClick={onClose} tabIndex={-1} aria-hidden="true">{l.photo ? <img src={l.photo} alt="" referrerPolicy="no-referrer" /> : null}</Link>
              <div className={c.bagInfo}>
                <Link href={l.href} onClick={onClose} className={c.bagName}>{l.name}</Link>
                {l.note && <span className={c.bagMeta}>{l.note}</span>}
                <span className={c.bagMeta}>{money(l.price)} each</span>
                <div className={c.bagRow}>
                  <span className={c.stepper}>
                    <button type="button" onClick={() => onQty(l.id, l.quantity - 1)} aria-label={`One less ${l.name}`}>−</button>
                    <span aria-live="polite">{l.quantity}</span>
                    <button type="button" onClick={() => onQty(l.id, l.quantity + 1)} disabled={l.quantity >= l.max} aria-label={`One more ${l.name}`}>+</button>
                  </span>
                  <button type="button" className={c.linkBtn} onClick={() => onQty(l.id, 0)}>Remove<span className="sr-only"> {l.name}</span></button>
                </div>
              </div>
              <strong className={c.bagPrice}>{money(l.price * l.quantity)}</strong>
            </li>
          ))}
        </ul>
      )}
      {lines.length > 0 && extras.length > 0 && (
        <section className={c.extras} aria-label="Often added">
          <h3>Often added</h3>
          <ul>
            {extras.slice(0, 3).map((p) => (
              <li key={p.id}>
                <span className={c.bagPic}>{p.photo ? <img src={p.photo} alt="" referrerPolicy="no-referrer" /> : null}</span>
                <span className={c.extraName}>{p.name}<small>{money(p.price)}</small></span>
                <button type="button" onClick={() => onAdd(p.id)} aria-label={`Add ${p.name}`}>Add</button>
              </li>
            ))}
          </ul>
        </section>
      )}
    </Drawer>
  );
}

// ------------------------------------------------------------------ filter and sort

export type Facet = { key: string; label: string; on: boolean; count?: number };
export const SORTS: [string, string][] = [['featured', 'Featured'], ['price_asc', 'Price, low to high'], ['price_desc', 'Price, high to low'], ['name', 'Name, A to Z'], ['rating', 'Best rated']];

export function FilterBar({ count, sort, onSort, groups, onToggle, onClear, ratings }: {
  count: number; sort: string; onSort: (s: string) => void; groups: { title: string; facets: Facet[] }[];
  onToggle: (key: string) => void; onClear: () => void; ratings: boolean;
}) {
  const [sheet, setSheet] = useState(false);
  const active = groups.flatMap((g) => g.facets).filter((f) => f.on);
  const sorts = SORTS.filter(([k]) => ratings || k !== 'rating');
  const sortSelect = (
    <label className={c.sort}><span>Sort</span>
      <select value={sort} onChange={(e) => onSort(e.target.value)}>{sorts.map(([k, l]) => <option key={k} value={k}>{l}</option>)}</select>
    </label>
  );
  return (
    <>
      <div className={c.filters}>
        <p className={c.resultCount} role="status" aria-live="polite">{count} {count === 1 ? 'product' : 'products'}</p>
        <div className={`${c.facetRow} ${c.deskOnly}`}>
          {groups.flatMap((g) => g.facets).map((f) => (
            <button key={f.key} type="button" className={`${c.facet} ${f.on ? c.facetOn : ''}`} aria-pressed={f.on} onClick={() => onToggle(f.key)}>
              {f.on && <Icon name="check" size={14} />}{f.label}
            </button>
          ))}
          {active.length > 0 && <button type="button" className={c.linkBtn} onClick={onClear}>Clear all</button>}
        </div>
        <div className={c.deskOnly}>{sortSelect}</div>
      </div>
      <div className={`${c.floatBar} ${c.phoneOnly}`}>
        <button type="button" onClick={() => setSheet(true)}>
          <Icon name="settings" size={16} />Filter and sort{active.length ? ` (${active.length})` : ''}
        </button>
      </div>
      <Drawer open={sheet} onClose={() => setSheet(false)} side="bottom" title="Filter and sort"
        foot={<div className={c.sheetFoot}>
          <button type="button" onClick={onClear} disabled={!active.length && sort === 'featured'}>Clear all</button>
          <button type="button" className="primary" onClick={() => setSheet(false)} data-autofocus>See {count} {count === 1 ? 'product' : 'products'}</button>
        </div>}>
        <fieldset className={c.sheetGroup}>
          <legend>Sort by</legend>
          {sorts.map(([k, l]) => (
            <label key={k} className={c.radio}><input type="radio" name="shop-sort" checked={sort === k} onChange={() => onSort(k)} />{l}</label>
          ))}
        </fieldset>
        {groups.filter((g) => g.facets.length).map((g) => (
          <fieldset key={g.title} className={c.sheetGroup}>
            <legend>{g.title}</legend>
            <div className={c.facetRow}>
              {g.facets.map((f) => (
                <button key={f.key} type="button" className={`${c.facet} ${f.on ? c.facetOn : ''}`} aria-pressed={f.on} onClick={() => onToggle(f.key)}>
                  {f.on && <Icon name="check" size={14} />}{f.label}{f.count != null && <small>{f.count}</small>}
                </button>
              ))}
            </div>
          </fieldset>
        ))}
      </Drawer>
    </>
  );
}

// ------------------------------------------------------------------ photos

export function Gallery({ photos, alt, empty }: { photos: string[]; alt: (src: string, n: number) => string; empty: ReactNode }) {
  const [n, setN] = useState(0);
  const [zoom, setZoom] = useState(false);
  const touch = useRef<number | null>(null);
  useEffect(() => { setN(0); }, [photos.join('|')]);
  const go = (d: number) => setN((x) => (x + d + photos.length) % photos.length);
  const many = photos.length > 1;
  return (
    <div className={c.gallery}>
      {many && (
        <div className={c.thumbs} role="group" aria-label="Photos">
          {photos.map((src, i) => (
            <button key={src} type="button" className={`${c.thumb} ${i === n ? c.thumbOn : ''}`} onClick={() => setN(i)} aria-label={`Show photo ${i + 1} of ${photos.length}`} aria-pressed={i === n}>
              <img src={src} alt="" loading="lazy" referrerPolicy="no-referrer" />
            </button>
          ))}
        </div>
      )}
      <div className={c.stage}
        onTouchStart={(e) => { touch.current = e.touches[0].clientX; }}
        onTouchEnd={(e) => { if (touch.current == null || !many) return; const dx = e.changedTouches[0].clientX - touch.current; touch.current = null; if (Math.abs(dx) > 40) go(dx < 0 ? 1 : -1); }}>
        {photos[n] ? (
          <button type="button" className={c.stageBtn} onClick={() => setZoom(true)} aria-label="Open the photo full size">
            <img src={photos[n]} alt={alt(photos[n], n)} referrerPolicy="no-referrer" />
          </button>
        ) : empty}
        {many && (
          <>
            <button type="button" className={`${c.arrow} ${c.arrowL}`} onClick={() => go(-1)} aria-label="Previous photo"><Icon name="chevron-left" size={20} /></button>
            <button type="button" className={`${c.arrow} ${c.arrowR}`} onClick={() => go(1)} aria-label="Next photo"><Icon name="chevron-right" size={20} /></button>
            <span className={c.counter} aria-hidden="true">{n + 1} / {photos.length}</span>
          </>
        )}
        {photos[n] && <span className={c.zoomHint} aria-hidden="true"><Icon name="search" size={14} />Tap to zoom</span>}
      </div>
      {zoom && photos[n] && <Lightbox photos={photos} start={n} alt={alt} onClose={(at) => { setN(at); setZoom(false); }} />}
    </div>
  );
}

function Lightbox({ photos, start, alt, onClose }: { photos: string[]; start: number; alt: (src: string, n: number) => string; onClose: (at: number) => void }) {
  const [n, setN] = useState(start);
  const box = useRef<HTMLDivElement>(null);
  const close = () => onClose(n);
  useDialog(true, close, box);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'ArrowRight') setN((x) => (x + 1) % photos.length);
      if (e.key === 'ArrowLeft') setN((x) => (x - 1 + photos.length) % photos.length);
    };
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, [photos.length]);
  return (
    <div ref={box} className={c.lightbox} role="dialog" aria-modal="true" aria-label="Photo viewer">
      <button type="button" className={`${c.iconBtn} ${c.lbClose}`} onClick={close} aria-label="Close the photo" data-autofocus><Icon name="x" size={24} /></button>
      <img src={photos[n]} alt={alt(photos[n], n)} referrerPolicy="no-referrer" />
      {photos.length > 1 && (
        <>
          <button type="button" className={`${c.arrow} ${c.arrowL}`} onClick={() => setN((x) => (x - 1 + photos.length) % photos.length)} aria-label="Previous photo"><Icon name="chevron-left" size={22} /></button>
          <button type="button" className={`${c.arrow} ${c.arrowR}`} onClick={() => setN((x) => (x + 1) % photos.length)} aria-label="Next photo"><Icon name="chevron-right" size={22} /></button>
          <span className={c.counter}>{n + 1} / {photos.length}</span>
        </>
      )}
    </div>
  );
}

// ------------------------------------------------------------------ reviews on the product page

export type ReviewRow = { id: string; rating: number; title: string | null; body: string | null; author: string; verified: boolean; reply: string | null; created_at: string; helpful?: number };
export type ReviewSummary = { average: number; count: number; stars?: Record<string, number> };

const REVIEW_SORTS = [['new', 'Newest'], ['high', 'Highest rated'], ['low', 'Lowest rated'], ['helpful', 'Most helpful']] as const;
type ReviewSort = typeof REVIEW_SORTS[number][0];
const sortReviews = (list: ReviewRow[], by: ReviewSort) => [...list].sort((a, b) =>
  by === 'high' ? b.rating - a.rating : by === 'low' ? a.rating - b.rating : by === 'helpful' ? (b.helpful || 0) - (a.helpful || 0) : 0);

// One vote per browser: a random id kept in this browser, never tied to the shopper
const VOTER_KEY = 'erpjoy-review-voter';
const voterId = () => {
  try {
    let id = localStorage.getItem(VOTER_KEY);
    if (!id || !/^[A-Za-z0-9-]{16,64}$/.test(id)) { id = crypto.randomUUID(); localStorage.setItem(VOTER_KEY, id); }
    return id;
  } catch { return crypto.randomUUID(); }
};
const VOTED_KEY = 'erpjoy-review-voted';
const votedSet = (): string[] => { try { return JSON.parse(localStorage.getItem(VOTED_KEY) || '[]'); } catch { return []; } };

function HelpfulButton({ review, onHelpful }: { review: ReviewRow; onHelpful: (id: string, voter: string) => Promise<number> }) {
  const [count, setCount] = useState(review.helpful || 0);
  const [voted, setVoted] = useState(false);
  const [busy, setBusy] = useState(false);
  useEffect(() => { setVoted(votedSet().includes(review.id)); }, [review.id]);
  const vote = async () => {
    if (voted || busy) return;
    setBusy(true);
    try {
      setCount(await onHelpful(review.id, voterId()));
      setVoted(true);
      try { localStorage.setItem(VOTED_KEY, JSON.stringify([...votedSet(), review.id].slice(-500))); } catch { /* private mode */ }
    } catch { /* leave the button as it was */ }
    setBusy(false);
  };
  return (
    <button type="button" className={c.helpful} onClick={vote} disabled={voted || busy} aria-pressed={voted}>
      {voted ? 'Thanks for your vote' : 'Helpful'}{count > 0 && ` (${count})`}
    </button>
  );
}

export function ReviewsBlock({ summary, list, onHelpful }: { summary?: ReviewSummary; list: ReviewRow[]; onHelpful?: (id: string, voter: string) => Promise<number> }) {
  const [all, setAll] = useState(false);
  const [stars, setStars] = useState(0);
  const [sort, setSort] = useState<ReviewSort>('new');
  const total = summary?.count || 0;
  // Exact counts across every published review when the shop sends them; else count what is loaded
  const dist = [5, 4, 3, 2, 1].map((k) => ({ k, n: summary?.stars ? Number(summary.stars[String(k)] || 0) : list.filter((r) => Math.round(r.rating) === k).length }));
  const distTotal = dist.reduce((sum, d) => sum + d.n, 0);
  const shown = sortReviews(list.filter((r) => !stars || Math.round(r.rating) === stars), sort);
  return (
    <section className={c.reviews} id="reviews" aria-labelledby="reviews-title">
      <h2 id="reviews-title">Reviews</h2>
      {!total ? (
        <div className={c.noReviews}>
          <Stars value={0} size={20} />
          <p><strong>No reviews yet</strong></p>
          <p>Only people who bought this can review it. We email them a link after their order arrives, so every review here is from a real buyer.</p>
        </div>
      ) : (
        <div className={c.reviewGrid}>
          <div className={c.reviewSum}>
            <p className={c.bigScore}>{Number(summary!.average).toFixed(1)}</p>
            <Stars value={Number(summary!.average)} size={20} />
            <p className={c.reviewCount}>{total} {total === 1 ? 'review' : 'reviews'}, all from buyers</p>
            <ul className={c.dist}>
              {dist.map((d) => (
                <li key={d.k}>
                  <button type="button" onClick={() => setStars(stars === d.k ? 0 : d.k)} aria-pressed={stars === d.k} disabled={!d.n}
                    aria-label={`${d.k} stars: ${d.n} ${d.n === 1 ? 'review' : 'reviews'}${stars === d.k ? '. Showing only these' : ''}`}>
                    <span>{d.k}★</span>
                    <span className={c.track}><span style={{ width: `${distTotal ? (d.n / distTotal) * 100 : 0}%` }} /></span>
                    <span>{d.n}</span>
                  </button>
                </li>
              ))}
            </ul>
          </div>
          <div>
            {list.length > 1 && (
              <label className={c.reviewSort}>Sort by{' '}
                <select value={sort} onChange={(e) => setSort(e.target.value as ReviewSort)}>
                  {REVIEW_SORTS.map(([k, label]) => <option key={k} value={k}>{label}</option>)}
                </select>
              </label>
            )}
            <ul className={c.reviewList}>
              {stars > 0 && !shown.length && <li className="muted">The newest reviews loaded here have no {stars}-star ones.</li>}
              {(all ? shown : shown.slice(0, 4)).map((r) => (
                <li key={r.id}>
                  <div className={c.reviewTop}><Stars value={r.rating} /><time>{new Date(r.created_at).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' })}</time></div>
                  {r.title && <h3>{r.title}</h3>}
                  {r.body && <p>{r.body}</p>}
                  <p className={c.reviewBy}>{r.author}{r.verified && <span className={c.verified}><Icon name="check" size={12} />Verified buyer</span>}</p>
                  {r.reply && <p className={c.reply}><strong>The shop replied:</strong> {r.reply}</p>}
                  {onHelpful && <HelpfulButton review={r} onHelpful={onHelpful} />}
                </li>
              ))}
              {shown.length > 4 && <li className={c.moreRow}><button type="button" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${shown.length} reviews`}</button></li>}
            </ul>
          </div>
        </div>
      )}
    </section>
  );
}

export const RatingLine = ({ summary, href }: { summary?: { average: number; count: number }; href?: string }) => {
  if (!summary?.count) return null;
  const inner = <><Stars value={Number(summary.average)} /><span>{Number(summary.average).toFixed(1)} ({summary.count})</span></>;
  const label = `Rated ${Number(summary.average).toFixed(1)} out of 5 from ${summary.count} ${summary.count === 1 ? 'review' : 'reviews'}`;
  return href ? <a href={href} className={c.rating} aria-label={`${label}. Read the reviews`}>{inner}</a> : <span className={c.rating} aria-label={label}>{inner}</span>;
};

// ------------------------------------------------------------------ related, sticky buy bar, footer

export function Related({ title, items, money }: { title: string; items: Mini[]; money: (n: number) => string }) {
  if (!items.length) return null;
  return (
    <section className={c.related} aria-label={title}>
      <h2>{title}</h2>
      <ul>
        {items.slice(0, 4).map((p) => (
          <li key={p.id}>
            <Link href={p.href}>
              <span className={c.relPic}>{p.photo ? <img src={p.photo} alt="" loading="lazy" referrerPolicy="no-referrer" /> : null}</span>
              <span className={c.relName}>{p.name}</span>
              <span className={c.relPrice}>{money(p.price)}{p.was && p.was > p.price ? <s>{money(p.was)}</s> : null}</span>
            </Link>
          </li>
        ))}
      </ul>
    </section>
  );
}

export function StickyBuy({ watch, name, photo, price, label, disabled, onBuy, accentStyle }: {
  watch: RefObject<HTMLElement>; name: string; photo?: string | null; price: string; label: string; disabled: boolean; onBuy: () => void; accentStyle?: CSSProperties;
}) {
  const [show, setShow] = useState(false);
  useEffect(() => {
    const el = watch.current;
    if (!el || typeof IntersectionObserver === 'undefined') return undefined;
    const io = new IntersectionObserver(([e]) => setShow(!e.isIntersecting && e.boundingClientRect.top < 0), { threshold: 0 });
    io.observe(el);
    return () => io.disconnect();
  }, [watch]);
  return (
    <div className={`${c.sticky} ${show ? c.stickyOn : ''}`} aria-hidden={!show}>
      <span className={c.stickyPic}>{photo ? <img src={photo} alt="" referrerPolicy="no-referrer" /> : null}</span>
      <span className={c.stickyName}>{name}<strong>{price}</strong></span>
      <button type="button" className="primary" style={accentStyle} disabled={disabled} onClick={onBuy} tabIndex={show ? 0 : -1}>{label}</button>
    </div>
  );
}

type SocialLink = { platform: 'twitter' | 'instagram' | 'facebook' | 'linkedin' | 'youtube' | 'tiktok'; url: string };
type FooterColumn = { title: string; links: { text: string; url: string }[] };

const SocialIcon = ({ platform, size = 20 }: { platform: string; size?: number }) => {
  const paths: Record<string, string> = {
    twitter: 'M23 3a10.9 10.9 0 01-3.14 1.53 4.48 4.48 0 00-7.86 3v1A10.66 10.66 0 013 4s-4 9 5 13a11.64 11.64 0 01-7 2s9 5 20 5a9.5 9.5 0 00-9-5c8 4.67 15 1 15 1',
    instagram: 'M22 4s-1 0-2 0H4c-1 0-2 1-2 2v14c0 1 1 2 2 2h16c1 0 2-1 2-2V6c0-1-1-2-2-2zm-7 11c-3.3 0-6-2.7-6-6s2.7-6 6-6 6 2.7 6 6-2.7 6-6 6zm4-11c-.6 0-1-.4-1-1s.4-1 1-1 1 .4 1 1-.4 1-1 1z M12 7c-2.2 0-4 1.8-4 4s1.8 4 4 4 4-1.8 4-4-1.8-4-4-4z',
    facebook: 'M18 2H15C13.3 2 12 3.3 12 5V8H9V12H12V22H16V12H19L20 8H16V5C16 4.4 16.4 4 17 4H20V0Z',
    linkedin: 'M16 8a6 6 0 016 6v7h-4v-7a2 2 0 00-2-2 2 2 0 00-2 2v7h-4v-7a6 6 0 016-6zM2 9h4v12H2z M4 2a2 2 0 110 4 2 2 0 010-4z',
    youtube: 'M23 7l-7 5v-4h-6v4l-7-5zm0 0l-3-2H3l3 2zm0 10l-3 2H3l3-2z M19 11v7c0 1-1 2-2 2H7c-1 0-2-1-2-2v-7m12 2v3H7v-3',
    tiktok: 'M9 2a4 4 0 014 4v5a4 4 0 01-4 4H5a4 4 0 010-8h2V2m6 0v13a3 3 0 11-6 0V9',
  };
  const svgPath = paths[platform] || paths.twitter;
  return (
    <a href="#" className={c.socialIcon} aria-label={platform} title={platform}>
      <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round">
        <path d={svgPath} />
      </svg>
    </a>
  );
};

export function StoreFooter({ name, about, shop, help, email, pays, social, columns, copyright }: {
  name: string;
  about?: string | null;
  shop: NavLink[];
  help: NavLink[];
  email?: string | null;
  pays: string[];
  social?: SocialLink[];
  columns?: FooterColumn[];
  copyright?: string | null;
}) {
  return (
    <footer className={c.foot}>
      <div className={c.footIn}>
        <div className={c.footBrand}>
          <strong>{name}</strong>
          {about && <p>{about.length > 180 ? `${about.slice(0, 177)}...` : about}</p>}
          {email && <a href={`mailto:${email}`}>{email}</a>}
          {social && social.length > 0 && (
            <div className={c.footSocial}>
              {social.map((link) => (
                <a key={link.platform} href={link.url} target="_blank" rel="noopener noreferrer" className={c.socialIcon} title={link.platform}>
                  <SocialIcon platform={link.platform} size={18} />
                </a>
              ))}
            </div>
          )}
        </div>
        <nav aria-label="Shop"><h2>Shop</h2><ul>{shop.map((l) => <li key={l.href}><Link href={l.href}>{l.label}</Link></li>)}</ul></nav>
        <nav aria-label="Help"><h2>Help</h2><ul>{help.map((l) => <li key={l.href}><Link href={l.href}>{l.label}</Link></li>)}</ul></nav>
        {columns && columns.length > 0 && columns.map((col) => (
          <nav key={col.title} aria-label={col.title}>
            <h2>{col.title}</h2>
            <ul>
              {col.links.map((link) => (
                <li key={link.url}>
                  <Link href={link.url}>{link.text}</Link>
                </li>
              ))}
            </ul>
          </nav>
        ))}
        {pays.length > 0 && <div><h2>Ways to pay</h2><ul className={c.pays}>{pays.map((p) => <li key={p}>{p}</li>)}</ul></div>}
      </div>
      <p className={c.footBase}>{copyright || `© ${new Date().getFullYear()} ${name}`}</p>
    </footer>
  );
}
