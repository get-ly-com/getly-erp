// Reads one line of a weighbridge indicator's continuous output and returns the weight in kg.
// Indicators from Avery, Mettler Toledo, Rinstrum, Cardinal, Rice Lake, A&D and most others send a
// line per reading over RS-232 or USB serial, in shapes such as:
//   "ST,GS,+0012340 kg"   "US,GS,  12.34 t"   "W:  12340kg S"   "+012340"   "\x02 0 12340 kg\x03"
// We take the last signed number on the line, its unit (kg, t, lb; kg if none), and whether the
// indicator marked it steady (ST / S) or moving (US / M). Lines with no number return null.

export type ScaleReading = { kg: number; steady: boolean | null; raw: string };

const UNIT: Record<string, number> = { kg: 1, t: 1000, lb: 0.45359237, lbs: 0.45359237, g: 0.001 };

export function parseScaleLine(line: string): ScaleReading | null {
  const raw = line.replace(/[\x00-\x08\x0b-\x1f\x7f]/g, ' ').trim();
  if (!raw) return null;
  const matches = Array.from(raw.matchAll(/([+-]?)\s*(\d+(?:[.,]\d+)?)\s*(kg|lbs|lb|t|g)?\b/gi));
  if (!matches.length) return null;
  const m = matches[matches.length - 1];
  const value = Number(m[2].replace(',', '.')) * (m[1] === '-' ? -1 : 1);
  if (!Number.isFinite(value)) return null;
  const kg = value * (UNIT[(m[3] || 'kg').toLowerCase()] || 1);
  const up = raw.toUpperCase();
  const steady = /\bST\b|\bS$|\bSTABLE\b/.test(up) ? true : /\bUS\b|\bM$|\bMOTION\b|\bUNSTABLE\b/.test(up) ? false : null;
  return { kg: Math.round(kg * 100) / 100, steady, raw };
}

// When the indicator doesn't say, call the weight steady once the last few readings agree.
export function steadyFromHistory(history: number[], within = 10, count = 5): boolean {
  if (history.length < count) return false;
  const last = history.slice(-count);
  return Math.max(...last) - Math.min(...last) <= within;
}
