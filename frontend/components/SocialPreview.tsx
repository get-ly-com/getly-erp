import { useEffect, useMemo } from 'react';
import { PlatformMark } from '@/components/SocialForms';
import { PLATFORM_LIMITS, contentNote, finalText, textProblem } from '@/lib/socialText';
import ss from '@/styles/social.module.css';

// What each account will put out, with the link and picture in place. A plain preview of the content,
// not a copy of each network's look, which changes too often to be honest about.
export type PreviewItem = { id: string; platform: string; handle: string; body: string };

const hostOf = (link: string) => { try { return new URL(link).hostname.replace(/^www\./, ''); } catch { return ''; } };
const SHOWS_CARD = ['facebook', 'linkedin', 'bluesky'];

export default function SocialPreview({ items, link, file, imageUrl }: { items: PreviewItem[]; link: string; file: File | null; imageUrl: string | null }) {
  const local = useMemo(() => (file ? URL.createObjectURL(file) : null), [file]);
  useEffect(() => () => { if (local) URL.revokeObjectURL(local); }, [local]);
  const picture = local || imageUrl;
  if (!items.length) return null;
  return (
    <>
      <h3 className="social-heading">Preview</h3>
      <div className={ss.previews}>
        {items.map((item) => {
          const content = { body: item.body, link, image: Boolean(picture) };
          const problem = textProblem(item.platform, content);
          const note = contentNote(item.platform, content);
          const sendsPicture = picture && item.platform !== 'x' && item.platform !== 'linkedin';
          const card = link && !sendsPicture && SHOWS_CARD.includes(item.platform) ? hostOf(link) : '';
          return (
            <article key={item.id} className={ss.preview} aria-label={`Preview for ${PLATFORM_LIMITS[item.platform]?.name} ${item.handle}`}>
              <header><PlatformMark platform={item.platform} /><strong>{item.handle}</strong></header>
              <p>{finalText(item.platform, content) || <span className="muted">No text yet</span>}</p>
              {sendsPicture && <img src={picture} alt="" />}
              {card && <div className={ss.linkCard}>{card}</div>}
              {problem && <small className="error">{problem}</small>}
              {note && <small className="muted">{note}</small>}
            </article>
          );
        })}
      </div>
    </>
  );
}
