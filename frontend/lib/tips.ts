// Tip buttons on the till and table bills (migration 7100). Pure maths, no screens.

export type TipSettings = { enabled: boolean; presets: number[]; on_pre_tax: boolean; can_edit?: boolean };
export type TipChoice = { percent: number; amount: number };

export const DEFAULT_TIP_SETTINGS: TipSettings = { enabled: false, presets: [10, 15, 20], on_pre_tax: true };

const MAX_PRESETS = 4;
const toCents = (value: number) => Math.round((value + Number.EPSILON) * 100) / 100;

export function tipFromPercent(base: number, percent: number): number {
  if (!(base > 0) || !(percent > 0)) return 0;
  return toCents((base * percent) / 100);
}

export function tipBase(bill: { net: number; total: number }, onPreTax: boolean): number {
  return onPreTax ? bill.net : bill.total;
}

export function tipChoices(base: number, presets: number[]): TipChoice[] {
  return presets.map((percent) => ({ percent, amount: tipFromPercent(base, percent) }));
}

export function parsePresets(text: string): { presets?: number[]; error?: string } {
  const parts = text.split(',').map((p) => p.trim()).filter(Boolean);
  if (parts.length === 0) return { error: 'Give between 1 and 4 tip amounts' };
  const numbers = parts.map(Number);
  if (numbers.some((n) => !Number.isFinite(n) || n <= 0 || n > 100)) return { error: 'Each tip must be more than 0% and at most 100%' };
  const presets = Array.from(new Set(numbers.map(toCents))).sort((a, b) => a - b);
  if (presets.length > MAX_PRESETS) return { error: 'Give between 1 and 4 tip amounts' };
  return { presets };
}

export function normaliseSettings(raw: any): TipSettings {
  if (!raw) return DEFAULT_TIP_SETTINGS;
  const presets = Array.isArray(raw.presets) ? raw.presets.map(Number).filter((n: number) => n > 0) : DEFAULT_TIP_SETTINGS.presets;
  return { enabled: Boolean(raw.enabled), presets: presets.length ? presets : DEFAULT_TIP_SETTINGS.presets, on_pre_tax: raw.on_pre_tax !== false, can_edit: Boolean(raw.can_edit) };
}
