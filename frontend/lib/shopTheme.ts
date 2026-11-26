import type { CSSProperties } from 'react';

// The online shop's look (commerce.settings.theme, migration 1503). One place turns it into CSS variables,
// so the live shop and the Theme page preview draw exactly the same thing.

export type ShopTheme = {
  brand_color: string;
  background: string;
  text: string;
  font: 'system' | 'serif' | 'rounded' | 'mono';
  corners: 'square' | 'soft' | 'round';
  hero?: 'plain' | 'banner' | 'bold' | 'center';
  density?: 'compact' | 'roomy' | 'spacious';
  cards?: 'framed' | 'flat' | 'elevated';
  photo?: 'square' | 'landscape' | 'portrait';
  // Store layout (1530): how the header, grid, cards, product page, type and buttons are arranged
  header?: 'left' | 'centre' | 'minimal' | 'drawer';
  grid?: '2' | '3' | '4' | '5';
  card?: 'under' | 'overlay' | 'list';
  pdp?: 'split' | 'stacked' | 'wide';
  type?: 'grotesk' | 'editorial' | 'soft' | 'technical';
  btn?: 'pill' | 'square' | 'soft';
  announcement?: string | null;
  logo_url?: string | null;
  preset?: string;
};

export const FONTS: Record<ShopTheme['font'], { label: string; stack: string }> = {
  system: { label: 'Clean sans', stack: "var(--font-sans, ui-sans-serif), system-ui, -apple-system, 'Segoe UI', Roboto, Arial, sans-serif" },
  serif: { label: 'Classic serif', stack: "Georgia, 'Iowan Old Style', 'Times New Roman', serif" },
  rounded: { label: 'Friendly rounded', stack: "ui-rounded, 'SF Pro Rounded', 'Nunito', 'Segoe UI', system-ui, sans-serif" },
  mono: { label: 'Typewriter', stack: "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace" }
};

const RADII: Record<ShopTheme['corners'], [number, number, number, number]> = {
  square: [0, 2, 2, 3],
  soft: [4, 6, 8, 12],
  round: [8, 12, 18, 24]
};

export const PRESETS: { key: string; name: string; theme: Omit<ShopTheme, 'announcement' | 'logo_url' | 'preset'> }[] = [
  { key: 'clean', name: 'Clean', theme: { brand_color: '#1f6feb', background: '#ffffff', text: '#16181d', font: 'system', corners: 'soft' } },
  { key: 'paper', name: 'Paper', theme: { brand_color: '#7a3e1d', background: '#f7f3ea', text: '#2a2118', font: 'serif', corners: 'soft' } },
  { key: 'bold', name: 'Bold', theme: { brand_color: '#e5484d', background: '#ffffff', text: '#0b0b0f', font: 'system', corners: 'square' } },
  { key: 'fresh', name: 'Fresh', theme: { brand_color: '#13805b', background: '#f3faf6', text: '#10241b', font: 'rounded', corners: 'round' } },
  { key: 'night', name: 'Night', theme: { brand_color: '#f5b400', background: '#111216', text: '#f2f2f4', font: 'system', corners: 'soft' } },
  { key: 'studio', name: 'Studio', theme: { brand_color: '#6e56cf', background: '#fbfaff', text: '#1d1630', font: 'mono', corners: 'square' } }
];

const HEX = /^#[0-9a-f]{6}$/i;
export const isHex = (value: string) => HEX.test(value || '');

// WCAG relative luminance and contrast ratio
const lum = (hex: string) => {
  const n = parseInt(hex.slice(1), 16);
  const ch = [(n >> 16) & 255, (n >> 8) & 255, n & 255].map((c) => {
    const v = c / 255;
    return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2];
};
export const contrast = (a: string, b: string) => {
  if (!isHex(a) || !isHex(b)) return 21;
  const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p);
  return (x + 0.05) / (y + 0.05);
};
// WCAG 2.2 AA: 4.5:1 for body text, 3:1 for buttons and other large shapes
export const TEXT_MIN = 4.5;
export const BUTTON_MIN = 3;

const toHex = (rgb: number[]) => `#${rgb.map((c) => Math.max(0, Math.min(255, Math.round(c))).toString(16).padStart(2, '0')).join('')}`;

// Nudge a colour toward black or white, a little at a time, until it reaches the ratio against bg.
// It moves the way that already reads better (dark text on a light page gets darker), keeping the hue.
export function fixContrast(fg: string, bg: string, need: number): string {
  if (!isHex(fg) || !isHex(bg) || contrast(fg, bg) >= need) return fg;
  const n = parseInt(fg.slice(1), 16);
  const base = [(n >> 16) & 255, (n >> 8) & 255, n & 255];
  const tryWay = (target: number) => {
    for (let step = 1; step <= 50; step++) {
      const t = step / 50;
      const next = toHex(base.map((c) => c + (target - c) * t));
      if (contrast(next, bg) >= need) return next;
    }
    return null;
  };
  const darkFirst = lum(bg) > 0.18;
  return (darkFirst ? tryWay(0) || tryWay(255) : tryWay(255) || tryWay(0)) || (darkFirst ? '#000000' : '#ffffff');
}

// What stops a theme from going live, in plain words; empty means it passes
export function themeProblems(t: { text: string; background: string; brand_color: string }): string[] {
  const out: string[] = [];
  if (contrast(t.text, t.background) < TEXT_MIN) out.push(`Text on background is ${contrast(t.text, t.background).toFixed(1)}:1. It needs ${TEXT_MIN}:1 so everyone can read it.`);
  if (contrast(t.brand_color, t.background) < BUTTON_MIN) out.push(`Buttons on background are ${contrast(t.brand_color, t.background).toFixed(1)}:1. They need ${BUTTON_MIN}:1 so shoppers can see them.`);
  return out;
}

// White or near-black, whichever reads better on the colour
export const onColor = (hex: string) => (isHex(hex) && contrast(hex, '#ffffff') >= contrast(hex, '#111111') ? '#ffffff' : '#111111');

export function themeStyle(t?: Partial<ShopTheme> | null, brand?: string | null): CSSProperties | undefined {
  const accent = isHex(brand || '') ? brand : isHex(t?.brand_color || '') ? t.brand_color : null;
  if (!t || !isHex(t.background || '') || !isHex(t.text || '')) {
    return accent ? ({ '--accent': accent, '--accent-hover': accent, '--accent-text': onColor(accent) } as CSSProperties) : undefined;
  }
  const bg = t.background as string;
  const text = t.text as string;
  const dark = lum(bg) < 0.2;
  const r = RADII[t.corners as ShopTheme['corners']] || RADII.soft;
  const mix = (pct: number) => `color-mix(in srgb, ${text} ${pct}%, ${bg})`;
  return {
    '--bg': bg,
    '--surface': dark ? mix(6) : `color-mix(in srgb, #ffffff 70%, ${bg})`,
    '--surface-2': mix(3),
    '--sunken': mix(dark ? 10 : 5),
    '--hover': mix(dark ? 12 : 6),
    '--border': mix(dark ? 18 : 12),
    '--border-strong': mix(dark ? 28 : 20),
    '--text': text,
    '--text-2': mix(80),
    '--muted': mix(62),
    '--faint': mix(42),
    '--link': accent || text,
    ...(accent ? { '--accent': accent, '--accent-hover': accent, '--accent-press': accent, '--accent-text': onColor(accent), '--accent-soft': `color-mix(in srgb, ${accent} 14%, ${bg})` } : {}),
    '--r-xs': `${r[0]}px`, '--r-sm': `${r[1]}px`, '--r-md': `${r[2]}px`, '--r-lg': `${r[3]}px`, '--radius': `${r[2]}px`,
    '--font-ui': FONTS[t.font as ShopTheme['font']]?.stack || FONTS.system.stack,
    background: bg,
    color: text,
    fontFamily: FONTS[t.font as ShopTheme['font']]?.stack || FONTS.system.stack,
    colorScheme: dark ? 'dark' : 'light'
  } as CSSProperties;
}

// Layout choices go on the shop's root as data attributes; shop.module.css draws them
export function themeAttrs(t?: Partial<ShopTheme> | null): Record<string, string> {
  if (!t) return {};
  const pick = (v: unknown, ok: string[], d: string) => (typeof v === 'string' && ok.includes(v) ? v : d);
  return {
    'data-hero': pick(t.hero, ['plain', 'banner', 'bold', 'center'], 'plain'),
    'data-density': pick(t.density, ['compact', 'roomy', 'spacious'], 'roomy'),
    'data-cards': pick(t.cards, ['framed', 'flat', 'elevated'], 'framed'),
    'data-photo': pick(t.photo, ['square', 'landscape', 'portrait'], 'landscape'),
    'data-header': pick(t.header, ['left', 'centre', 'minimal', 'drawer'], 'left'),
    'data-grid': pick(t.grid, ['2', '3', '4', '5'], '4'),
    'data-card': pick(t.card, ['under', 'overlay', 'list'], 'under'),
    'data-pdp': pick(t.pdp, ['split', 'stacked', 'wide'], 'split'),
    'data-type': pick(t.type, ['grotesk', 'editorial', 'soft', 'technical'], 'grotesk'),
    'data-btn': pick(t.btn, ['pill', 'square', 'soft'], 'pill')
  };
}
