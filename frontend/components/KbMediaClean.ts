// kb-media (8482): the only data attributes picture figures, file cards and videos may keep, each checked against a
// fixed shape. Used by cleanHtml in DocsUi. No imports, so DocsUi can use it without an import cycle.

export const KB_FILE_EXT = 'pdf|docx?|xlsx?|pptx?|od[tsp]|rtf|csv|txt|md|json|zip|png|jpe?g|gif|webp|mp4|webm';
export const KB_FILE_PATH = new RegExp(`^[0-9a-f-]{36}/[0-9a-f-]{36}\\.(${KB_FILE_EXT})$`);
// youtube:<11 chars> | vimeo:<digits> | loom:<32 hex> — ids only; the player address is built when shown
export const KB_VIDEO = /^(youtube:[A-Za-z0-9_-]{11}|vimeo:\d{6,12}|loom:[0-9a-f]{32})$/;
const KB_WIDTH = /^((100|[1-9]\d?)%|([5-9]\d|[1-9]\d{2}|1\d{3}|2000)px)$/;
const KB_ALIGN = ['left', 'center', 'right'];

const safeName = (value: string) => value.replace(/[\u0000-\u001f<>"]/g, '').trim().slice(0, 200);

export function kbMediaAttrs(el: Element): Record<string, string> {
  const out: Record<string, string> = {};
  const get = (name: string) => (el.getAttribute(name) || '').trim();
  if (el.tagName === 'FIGURE') {
    if (KB_ALIGN.includes(get('data-kb-align'))) out['data-kb-align'] = get('data-kb-align');
    if (KB_WIDTH.test(get('data-kb-width'))) out['data-kb-width'] = get('data-kb-width');
  }
  if (el.tagName === 'DIV' && KB_FILE_PATH.test(get('data-kb-file'))) {
    out['data-kb-file'] = get('data-kb-file');
    out['data-kb-name'] = safeName(get('data-kb-name')) || 'File';
    if (/^\d{1,9}$/.test(get('data-kb-size'))) out['data-kb-size'] = get('data-kb-size');
  }
  if (el.tagName === 'DIV' && KB_VIDEO.test(get('data-kb-video'))) out['data-kb-video'] = get('data-kb-video');
  return out;
}

// After attributes are set: a card keeps only its plain name as text (whatever was drawn inside it is dropped)
export function kbMediaContent(el: Element, keep: Record<string, string>) {
  if (keep['data-kb-file']) el.textContent = keep['data-kb-name'];
  else if (keep['data-kb-video']) el.textContent = 'Video';
}
