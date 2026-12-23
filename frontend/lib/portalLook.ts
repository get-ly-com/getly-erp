import type { CSSProperties } from 'react';
import { type MenuLink, linkUrlOk } from './companyLinks';

// The customer portal's look (Marketing > Portal look, migration 8990). Until a company saves one, brand_color, menu and
// the rest are null and the portal keeps its standard look.

export const PORTAL_TABS = ['Quotes', 'Orders', 'Bookings', 'Invoices', 'Statement', 'Payments', 'Help', 'Questions', 'Feedback'] as const;
export const BASE_FONT = 14;

export type PortalLook = {
  brand_color: string | null; logo_url: string | null; font_px: number | null; big_buttons: boolean | null;
  menu: string[] | null; welcome: string | null; links: MenuLink[];
};

// Overview always comes first; an unknown name is ignored
export const customerTabs = (menu: string[] | null | undefined): string[] =>
  ['Overview', ...(menu ? menu.filter((name) => (PORTAL_TABS as readonly string[]).includes(name)) : PORTAL_TABS)];

const channel = (hex: string, at: number) => {
  const c = parseInt(hex.slice(at, at + 2), 16) / 255;
  return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
};
// Black or white, whichever is easier to read on the company's colour
export const textOn = (hex: string) => {
  const light = 0.2126 * channel(hex, 1) + 0.7152 * channel(hex, 3) + 0.0722 * channel(hex, 5);
  return (light + 0.05) / 0.05 > 1.05 / (light + 0.05) ? '#000000' : '#ffffff';
};

const SIZES = { xs: 12, sm: 13, md: 14, base: 14, lg: 16, xl: 18, '2xl': 22, '3xl': 28 };

export const lookStyle = (look: Pick<PortalLook, 'brand_color' | 'font_px'> | null): CSSProperties => {
  const style: Record<string, string | number> = {};
  const brand = look?.brand_color;
  if (brand && /^#[0-9a-f]{6}$/i.test(brand)) {
    style['--accent'] = brand;
    style['--accent-text'] = textOn(brand);
    style['--accent-hover'] = `color-mix(in srgb, ${brand} 88%, ${textOn(brand) === '#ffffff' ? 'black' : 'white'})`;
    style['--accent-press'] = `color-mix(in srgb, ${brand} 78%, ${textOn(brand) === '#ffffff' ? 'black' : 'white'})`;
    style['--accent-soft'] = `color-mix(in srgb, ${brand} 12%, var(--surface))`;
    style['--accent-soft-strong'] = `color-mix(in srgb, ${brand} 24%, var(--surface))`;
  }
  const size = look?.font_px;
  if (size && size !== BASE_FONT) {
    for (const [name, px] of Object.entries(SIZES)) style[`--text-${name}`] = `${Math.round((px * size / BASE_FONT) * 10) / 10}px`;
    style.fontSize = size;
  }
  return style as CSSProperties;
};

export const portalLinks = (look: PortalLook | null): MenuLink[] => (look?.links || []).filter((link) => linkUrlOk('customer', link.url));

// For the portal report: phone, tablet or desktop, from what the browser says it is
export const deviceOf = (agent: string | undefined): 'phone' | 'tablet' | 'desktop' => {
  if (/iPad|Tablet|Android(?!.*Mobile)/i.test(agent || '')) return 'tablet';
  return /Mobi|iPhone|Android/i.test(agent || '') ? 'phone' : 'desktop';
};
