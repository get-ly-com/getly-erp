// kb-database (8479): the placeholder a normal page keeps for an embedded database view.
// <div data-kb-database="<page uuid>" data-view="<view uuid>" contenteditable="false">Database</div>
// Kept dependency-free so DocsUi.cleanHtml can import it without a cycle.
import { isUuid } from '@/lib/api';

export const DB_PLACEHOLDER = 'Database (shown when the page is read)';

export function databaseHtml(pageId: string, viewId?: string): string {
  if (!isUuid(pageId)) return '';
  const view = viewId && isUuid(viewId) ? ` data-view="${viewId}"` : '';
  return `<div data-kb-database="${pageId}"${view} contenteditable="false">${DB_PLACEHOLDER}</div><p><br></p>`;
}

// Used by cleanHtml: keeps a well-formed database placeholder (uuid-checked attributes, fixed label) and says so.
export function cleanDbNode(el: Element): boolean {
  if (el.tagName !== 'DIV' || !el.hasAttribute('data-kb-database')) return false;
  const page = (el.getAttribute('data-kb-database') || '').trim();
  const view = (el.getAttribute('data-view') || '').trim();
  if (!isUuid(page)) { el.remove(); return true; }
  Array.from(el.attributes).forEach((attr) => el.removeAttribute(attr.name));
  el.setAttribute('data-kb-database', page);
  if (isUuid(view)) el.setAttribute('data-view', view);
  el.setAttribute('contenteditable', 'false');
  el.textContent = DB_PLACEHOLDER;
  return true;
}
