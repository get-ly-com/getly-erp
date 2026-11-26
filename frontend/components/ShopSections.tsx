import Link from 'next/link';
import { ReactNode, useState } from 'react';
import s from '@/styles/shopSections.module.css';

// Storefront home page sections (commerce.settings.theme.sections, migration 1506). The live shop and the
// Theme editor preview both draw them with this one component, so what the owner sees is what shoppers get.

export type SectionType = 'hero' | 'trust' | 'featured' | 'collections' | 'products' | 'text' | 'image_text' | 'faq' | 'features' | 'steps' | 'cta' | 'newsletter';
export type ShopSection = {
  id: string;
  type: SectionType;
  title?: string;
  text?: string;
  button?: string;
  image_url?: string;
  align?: 'left' | 'center';
  items?: string[];
  product_ids?: string[];
  faqs?: { q: string; a: string }[];
  cards?: { title: string; text: string }[];
  description?: string;
  placeholder?: string;
  button_text?: string;
  success_text?: string;
};

export const SECTION_TYPES: { type: SectionType; label: string; line: string }[] = [
  { type: 'hero', label: 'Big welcome', line: 'A large photo or colour block with your headline and a button' },
  { type: 'trust', label: 'Reasons to buy', line: 'Up to four short promises: delivery, returns, secure payment' },
  { type: 'featured', label: 'Featured products', line: 'A row of products you pick, or your best ones' },
  { type: 'collections', label: 'Collections', line: 'Picture cards for each collection' },
  { type: 'products', label: 'All products', line: 'Search, collection filters and every product (always on)' },
  { type: 'image_text', label: 'Photo with text', line: 'Tell your story next to a photo' },
  { type: 'text', label: 'Text', line: 'A heading and a paragraph' },
  { type: 'faq', label: 'Questions and answers', line: 'Answer what shoppers ask before they buy' },
  { type: 'features', label: 'Why choose us', line: 'Up to six short points with a title and a line each' },
  { type: 'steps', label: 'How it works', line: 'Numbered steps from order to delivery' },
  { type: 'cta', label: 'Call to action', line: 'A closing headline with one button' },
  { type: 'newsletter', label: 'Newsletter signup', line: 'Collect emails from shoppers to build your mailing list' }
];

let n = 0;
export const newSectionId = () => `s${Date.now().toString(36)}${(n++).toString(36)}`;

export const defaultSection = (type: SectionType, shopName = 'our shop'): ShopSection => {
  const id = newSectionId();
  switch (type) {
    case 'hero': return { id, type, title: shopName, text: 'Fresh picks, fair prices and fast delivery.', button: 'Shop now', align: 'left' };
    case 'trust': return { id, type, items: ['Fast delivery', 'Easy returns', 'Secure payment', 'Friendly support'] };
    case 'featured': return { id, type, title: 'Best sellers', product_ids: [] };
    case 'collections': return { id, type, title: 'Shop by collection' };
    case 'products': return { id, type, title: 'All products' };
    case 'image_text': return { id, type, title: 'Our story', text: 'Tell shoppers who you are, how you make things and why it matters.', button: 'See the products' };
    case 'text': return { id, type, title: 'Why shop with us', text: 'Write a short paragraph that answers the question shoppers have in mind.' };
    case 'faq': return { id, type, title: 'Questions', faqs: [{ q: 'How long does delivery take?', a: 'Most orders arrive in 2 to 4 working days.' }, { q: 'Can I return something?', a: 'Yes, within 30 days if it is unused.' }] };
    case 'features': return { id, type, title: 'Why shop with us', cards: [{ title: 'Quality you can see', text: 'Every product checked before it leaves.' }, { title: 'Fast delivery', text: 'Sent quickly and tracked to your door.' }, { title: 'Real support', text: 'Talk to people who know the products.' }] };
    case 'steps': return { id, type, title: 'How it works', cards: [{ title: 'Choose', text: 'Pick what you need.' }, { title: 'Pay securely', text: 'Card, bank transfer or on delivery.' }, { title: 'Receive', text: 'Delivered or ready to collect.' }] };
    case 'cta': return { id, type, title: 'Ready when you are', text: 'Everything you need, delivered.', button: 'Shop now' };
    case 'newsletter': return { id, type, title: 'Join our list', description: 'Get news about new products and exclusive offers', button_text: 'Sign up', placeholder: 'Enter your email', success_text: 'Thanks! Check your inbox.' };
  }
};

// What a shop gets before it adds its own: a welcome and every product, like before sections existed
export const defaultSections = (shopName: string, about?: string | null): ShopSection[] => [
  { id: 'hero', type: 'hero', title: shopName, text: about || '', align: 'left' },
  { id: 'products', type: 'products', title: 'All products' }
];

export type SectionProduct = { id: string; name: string; price: number; photo?: string | null; photo2?: string | null; href: string; was?: number | null; available?: number };
export type SectionCollection = { id: string; name: string; href: string; photo?: string | null; count: number };

export default function ShopSections({ sections, products, collections, money, productsBlock, onShop, onAdd, pageTitle }: {
  sections: ShopSection[];
  // The live shop passes its name: the first welcome headline becomes the page's one h1 (or a hidden h1 if there is
  // none). Without it (the Theme preview inside the app) every welcome headline is an h2.
  pageTitle?: string;
  products: SectionProduct[];
  collections: SectionCollection[];
  money: (n: number) => string;
  productsBlock: ReactNode; // the shop's own search, filters and product grid
  onShop?: () => void;
  onAdd?: (id: string) => void;
}) {
  const firstHero = pageTitle ? sections.find((x) => x.type === 'hero' && x.title)?.id : undefined;
  return (
    <>
      {pageTitle && !firstHero && <h1 className="sr-only">{pageTitle}</h1>}
      {sections.map((sec) => {
        switch (sec.type) {
          case 'hero': return <Hero key={sec.id} sec={sec} onShop={onShop} main={sec.id === firstHero} />;
          case 'trust': return <Trust key={sec.id} sec={sec} />;
          case 'featured': return <Featured key={sec.id} sec={sec} products={products} money={money} onAdd={onAdd} />;
          case 'collections': return collections.length ? <Collections key={sec.id} sec={sec} collections={collections} /> : null;
          case 'products': return <section key={sec.id} id="all-products" className={s.block} aria-label={sec.title || 'All products'}>{sec.title && <h2 className={s.h2}>{sec.title}</h2>}{productsBlock}</section>;
          case 'image_text': return <ImageText key={sec.id} sec={sec} onShop={onShop} />;
          case 'text': return <section key={sec.id} className={`${s.block} ${s.text}`}>{sec.title && <h2 className={s.h2}>{sec.title}</h2>}{sec.text && <p>{sec.text}</p>}</section>;
          case 'faq': return <Faq key={sec.id} sec={sec} />;
          case 'features': return <Cards key={sec.id} sec={sec} numbered={false} />;
          case 'steps': return <Cards key={sec.id} sec={sec} numbered />;
          case 'cta': return (
            <section key={sec.id} className={`${s.block} ${s.cta}`}>
              {sec.title && <h2 className={s.h2}>{sec.title}</h2>}
              {sec.text && <p>{sec.text}</p>}
              {sec.button && <button type="button" className="primary" onClick={onShop}>{sec.button}</button>}
            </section>
          );
          case 'newsletter': return <Newsletter key={sec.id} sec={sec} />;
          default: return null;
        }
      })}
    </>
  );
}

// A photo behind the headline gets a dark layer of at least 56% so white text stays above 4.5:1 on any photo,
// a little darker still where the text sits
function Hero({ sec, onShop, main }: { sec: ShopSection; onShop?: () => void; main?: boolean }) {
  const img = sec.image_url && /^https:\/\//.test(sec.image_url) ? sec.image_url : '';
  const Title = main ? 'h1' : 'h2';
  const shade = sec.align === 'center' ? 'linear-gradient(rgba(0,0,0,.6), rgba(0,0,0,.6))' : 'linear-gradient(90deg, rgba(0,0,0,.72), rgba(0,0,0,.56))';
  return (
    <section className={`${s.hero} ${img ? s.heroImage : ''} ${sec.align === 'center' ? s.center : ''}`} style={img ? { backgroundImage: `${shade}, url("${img.replace(/"/g, '')}")` } : undefined}>
      <div className={s.heroIn}>
        {sec.title && <Title className={s.heroTitle}>{sec.title}</Title>}
        {sec.text && <p>{sec.text}</p>}
        {sec.button && <button type="button" className="primary" onClick={onShop}>{sec.button}</button>}
      </div>
    </section>
  );
}

function Trust({ sec }: { sec: ShopSection }) {
  const items = (sec.items || []).filter(Boolean).slice(0, 4);
  if (!items.length) return null;
  return (
    <ul className={s.trust} aria-label="Why shop here">
      {items.map((t, i) => <li key={`${i}-${t}`}><span aria-hidden="true">{['✓', '↺', '🔒', '★'][i] || '✓'}</span>{t}</li>)}
    </ul>
  );
}

function Featured({ sec, products, money, onAdd }: { sec: ShopSection; products: SectionProduct[]; money: (n: number) => string; onAdd?: (id: string) => void }) {
  const picked = (sec.product_ids || []).map((id) => products.find((p) => p.id === id)).filter(Boolean) as SectionProduct[];
  const list = (picked.length ? picked : products.filter((p) => (p.available ?? 1) > 0)).slice(0, 8);
  if (!list.length) return null;
  return (
    <section className={s.block} aria-label={sec.title || 'Featured'}>
      {sec.title && <h2 className={s.h2}>{sec.title}</h2>}
      <div className={s.rail}>
        {list.map((p) => (
          <article key={p.id} className={s.railCard}>
            <Link href={p.href} className={s.railPhoto} aria-hidden="true" tabIndex={-1}>
              {p.photo ? <img src={p.photo} alt="" loading="lazy" referrerPolicy="no-referrer" /> : <span aria-hidden="true">{p.name.charAt(0)}</span>}
              {p.photo2 && <img src={p.photo2} alt="" loading="lazy" referrerPolicy="no-referrer" className={s.second} />}
              {p.was && p.was > p.price && <span className={s.sale}>Sale</span>}
            </Link>
            <Link href={p.href} className={s.railName}>{p.name}</Link>
            <div className={s.railFoot}>
              <span className={s.price}>{p.was && p.was > p.price && <s><span className="sr-only">Was </span>{money(p.was)}</s>} {money(p.price)}</span>
              {onAdd && (p.available ?? 1) > 0 && <button type="button" className="primary small" onClick={() => onAdd(p.id)} aria-label={`Add ${p.name} to cart`}>Add</button>}
            </div>
          </article>
        ))}
      </div>
    </section>
  );
}

function Collections({ sec, collections }: { sec: ShopSection; collections: SectionCollection[] }) {
  return (
    <section className={s.block} aria-label={sec.title || 'Collections'}>
      {sec.title && <h2 className={s.h2}>{sec.title}</h2>}
      <div className={s.colGrid}>
        {collections.slice(0, 8).map((c) => (
          <Link key={c.id} href={c.href} className={s.colCard}>
            {c.photo ? <img src={c.photo} alt="" loading="lazy" referrerPolicy="no-referrer" /> : <span className={s.colBlank} aria-hidden="true" />}
            <span className={s.colLabel}><strong>{c.name}</strong><small>{c.count} {c.count === 1 ? 'product' : 'products'} <span aria-hidden="true">→</span></small></span>
          </Link>
        ))}
      </div>
    </section>
  );
}

function ImageText({ sec, onShop }: { sec: ShopSection; onShop?: () => void }) {
  const img = sec.image_url && /^https:\/\//.test(sec.image_url) ? sec.image_url : '';
  return (
    <section className={`${s.block} ${s.split}`}>
      <div className={s.splitPhoto}>{img ? <img src={img} alt="" loading="lazy" referrerPolicy="no-referrer" /> : <span aria-hidden="true" />}</div>
      <div className={s.splitText}>
        {sec.title && <h2 className={s.h2}>{sec.title}</h2>}
        {sec.text && <p>{sec.text}</p>}
        {sec.button && <button type="button" onClick={onShop}>{sec.button}</button>}
      </div>
    </section>
  );
}

function Faq({ sec }: { sec: ShopSection }) {
  const faqs = (sec.faqs || []).filter((f) => f.q && f.a).slice(0, 12);
  if (!faqs.length) return null;
  return (
    <section className={`${s.block} ${s.faq}`}>
      {sec.title && <h2 className={s.h2}>{sec.title}</h2>}
      {faqs.map((f, i) => (
        <details key={`${i}-${f.q}`}>
          <summary>{f.q}</summary>
          <p>{f.a}</p>
        </details>
      ))}
    </section>
  );
}

function Cards({ sec, numbered }: { sec: ShopSection; numbered: boolean }) {
  const cards = (sec.cards || []).filter((c) => c.title || c.text).slice(0, 6);
  if (!cards.length) return null;
  return (
    <section className={s.block}>
      {sec.title && <h2 className={s.h2}>{sec.title}</h2>}
      <ol className={`${s.cards} ${numbered ? s.numbered : ''}`}>
        {cards.map((c, i) => (
          <li key={`${i}-${c.title}`}>
            {numbered && <span className={s.cardNum} aria-hidden="true">{i + 1}</span>}
            {c.title && <strong>{c.title}</strong>}
            {c.text && <p>{c.text}</p>}
          </li>
        ))}
      </ol>
    </section>
  );
}

function Newsletter({ sec }: { sec: ShopSection }) {
  const [email, setEmail] = useState('');
  const [status, setStatus] = useState<'idle' | 'loading' | 'success'>('idle');

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return;

    setStatus('loading');
    try {
      const response = await fetch('/api/shop/newsletter-signup', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email })
      });
      if (response.ok) {
        setStatus('success');
        setEmail('');
        setTimeout(() => setStatus('idle'), 3000);
      }
    } catch {
      setStatus('idle');
    }
  };

  if (status === 'success') {
    return (
      <section className={`${s.block} ${s.newsletter}`}>
        {sec.title && <h2 className={s.h2}>{sec.title}</h2>}
        {sec.success_text && <p className={s.newsletterSuccess}>{sec.success_text}</p>}
      </section>
    );
  }

  return (
    <section className={`${s.block} ${s.newsletter}`}>
      {sec.title && <h2 className={s.h2}>{sec.title}</h2>}
      {sec.description && <p>{sec.description}</p>}
      <form onSubmit={handleSubmit} className={s.newsletterForm}>
        <input
          type="email"
          placeholder={sec.placeholder || 'Enter your email'}
          value={email}
          onChange={(e) => setEmail(e.target.value)}
          disabled={status === 'loading'}
          required
        />
        <button type="submit" className="primary" disabled={status === 'loading'}>
          {status === 'loading' ? 'Signing up...' : sec.button_text || 'Sign up'}
        </button>
      </form>
    </section>
  );
}

// Blanks a template leaves for the owner, like "[your service area]". The shop can't save while any remain.
export const blanksIn = (value: unknown) => (JSON.stringify(value || '').match(/\[[^\]"\\]{2,80}\]/g) || []);
