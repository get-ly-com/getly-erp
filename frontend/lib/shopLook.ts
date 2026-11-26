import { CSSProperties, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import { themeAttrs, themeStyle } from '@/lib/shopTheme';

// The shop's look (theme, colour, logo) for pages a shopper reaches outside the catalog: order tracking,
// click and collect, reviews, returns, card payment for an online order and the subscription manage page.
// Every one of them wears the same theme as the shop, so the whole journey looks like one store.
export type ShopLook = { name?: string | null; slug?: string | null; logo_url: string | null; brand_color: string | null; theme?: any };

type Source = { slug?: string | null } | { kind: 'track' | 'pay' | 'billing'; token: string };

export function useShopLook(src: Source): ShopLook | null {
  const [look, setLook] = useState<ShopLook | null>(null);
  const key = 'kind' in src ? `${src.kind}:${src.token}` : `slug:${src.slug || ''}`;
  useEffect(() => {
    let live = true;
    const db = getSupabase().schema('commerce');
    if ('kind' in src) {
      if (!src.token) return undefined;
      db.rpc('shop_look_token', { p_kind: src.kind, p_token: src.token }).then(({ data }) => { if (live && data) setLook(data as ShopLook); });
    } else if (src.slug) {
      db.rpc('shop_brand', { p_slug: src.slug }).then(({ data }) => { if (live && data) setLook(data as ShopLook); });
    }
    return () => { live = false; };
  }, [key]);
  return look;
}

// Props for a page root: the theme's colours, type and corners as CSS variables, and its layout as data attributes
export function lookProps(look: ShopLook | null | undefined): { style?: CSSProperties } & Record<string, any> {
  if (!look) return {};
  return { style: themeStyle(look.theme, look.brand_color), ...themeAttrs(look.theme) };
}
