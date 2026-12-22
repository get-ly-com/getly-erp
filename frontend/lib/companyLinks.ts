import { useEffect, useState } from 'react';
import { rpc } from './db';
import { getSupabase } from './supabase';

// Company links (migration 8990): a company's own links in the staff menu (Setup > Company links) and in the customer
// portal (Marketing > Portal links). The database decides who gets which link.

export type Place = 'staff' | 'customer';
export type MenuLink = { id: string; name: string; url: string; icon: string; new_tab: boolean };
export type CompanyLink = MenuLink & { active: boolean; role_ids: string[]; user_ids: string[]; group_ids: string[] };
export type LinkInput = Omit<CompanyLink, 'id'>;
export type Named = { id: string; name: string };
export type LinkList = { links: CompanyLink[]; roles: Named[]; people: Named[]; groups: Named[] };

export const LINK_ICONS = ['external', 'bank', 'money', 'invoice', 'inventory', 'team', 'scheduler', 'chat', 'docs', 'help', 'info', 'star'] as const;

const WEB = /^https:\/\/([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9](:[0-9]{1,5})?([/?#][^\s"'<>\\`]*)?$/i;
const PAGE = /^\/dashboard(\/[A-Za-z0-9_-]+)*\/?(\?[A-Za-z0-9_=&%.+-]*)?$/;

// Kept in step with core.link_url_ok in the database, which has the last word
export const linkUrlOk = (place: Place, url: string) => WEB.test(url) || (place === 'staff' && PAGE.test(url));
export const isAppPage = (url: string) => url.startsWith('/');

// What someone types or pastes, made into the address we keep: "bank.com" gets https://, and a full address of a page
// in this app becomes just the page
export const tidyUrl = (place: Place, typed: string, origin = '') => {
  const url = typed.trim();
  const page = origin && url.startsWith(`${origin}/`) ? url.slice(origin.length) : '';
  if (place === 'staff' && PAGE.test(page)) return page;
  return /^[a-z0-9-]+(\.[a-z0-9-]+)+([/?#:]|$)/i.test(url) ? `https://${url}` : url;
};

export const linksApi = {
  list: (place: Place) => rpc<LinkList>('public', 'company_links_list', { p_place: place }),
  save: (place: Place, id: string | null, link: LinkInput) => rpc<string>('public', 'company_link_save', { p_place: place, p_id: id, p_link: link }),
  remove: (id: string) => rpc('public', 'company_link_delete', { p_id: id }),
  order: (place: Place, ids: string[]) => rpc('public', 'company_links_order', { p_place: place, p_ids: ids })
};

// The menu is drawn again on every page, so the links are kept between pages, for this person in this company only
// and asked for again after a few minutes, so a link taken away doesn't stay in an open tab all day
const KEEP_FOR = 5 * 60_000;
let kept: { key: string; links: MenuLink[]; at: number } | null = null;
const CHANGED = 'erpjoy:company-links';
export const latestCompanyLinks = (): MenuLink[] => kept?.links || [];
export const companyLinksChanged = () => { kept = null; window.dispatchEvent(new Event(CHANGED)); };

export function useCompanyLinks(tenantId: string, person: string): MenuLink[] {
  const key = `${tenantId}:${person}`;
  const [links, setLinks] = useState<MenuLink[]>(kept?.key === key ? kept.links : []);
  useEffect(() => {
    let live = true;
    const load = () => {
      if (kept?.key === key) {
        setLinks(kept.links);
        if (Date.now() - kept.at < KEEP_FOR) return;
      } else {
        kept = null;
        setLinks([]);
      }
      // Without an answer the menu simply has no links
      getSupabase().schema('public').rpc('company_links_mine', { p_tenant: tenantId }).then(({ data, error }) => {
        if (!live || error || !Array.isArray(data)) return;
        const safe = (data as MenuLink[]).filter((link) => linkUrlOk('staff', link.url));
        kept = { key, links: safe, at: Date.now() };
        setLinks(safe);
      }, () => undefined);
    };
    load();
    window.addEventListener(CHANGED, load);
    return () => { live = false; window.removeEventListener(CHANGED, load); };
  }, [key, tenantId]);
  return links;
}
