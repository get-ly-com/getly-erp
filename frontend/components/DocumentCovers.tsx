import { CSSProperties } from 'react';
import s from '@/styles/document.module.css';

// The page before and the page after a quote or contract (migration 9220), set up at /dashboard/setup/documents.
// They print with the document; on screen only the setup preview shows them.

export type CoverOptions = {
  cover?: boolean; cover_title?: string; cover_text?: string;
  closing?: boolean; closing_title?: string; closing_text?: string;
};

type Props = {
  part: 'cover' | 'closing';
  options: CoverOptions;
  company: string;
  logo?: string;
  contact?: string;
  accent: string;
  paper?: string;
  // What the cover falls back to when no heading is set: the document's own title
  title: string;
  preparedFor?: string | null;
  details?: string;
  onScreen?: boolean;
};

export default function DocumentCoverPage({ part, options, company, logo, contact, accent, paper, title, preparedFor, details, onScreen }: Props) {
  const isCover = part === 'cover';
  if (!(isCover ? options.cover : options.closing)) return null;
  const heading = isCover ? options.cover_title || title : options.closing_title || 'Thank you';
  const text = isCover ? options.cover_text : options.closing_text;
  return (
    <section
      className={`card ${s.doc} ${s.coverPage} ${isCover ? s.coverFirst : s.coverLast} ${paper === 'Letter' ? s.coverLetter : ''} ${onScreen ? '' : s.printOnly}`}
      style={{ '--doc-accent': accent } as CSSProperties} aria-label={isCover ? 'Cover page' : 'Closing page'}>
      <div className={s.coverBrand}>
        {logo && <img className={s.logo} src={logo} alt={`${company} logo`} />}
        <div className={s.sellerName}>{company}</div>
      </div>
      <div className={s.coverMain}>
        <div className={s.coverTitle}>{heading}</div>
        {isCover && preparedFor && <div className={s.coverFor}>Prepared for {preparedFor}</div>}
        {isCover && details && <div className="muted">{details}</div>}
        {text && <p className={s.coverText}>{text}</p>}
      </div>
      {contact && <div className={s.coverContact}>{contact}</div>}
    </section>
  );
}
