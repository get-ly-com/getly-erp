// Reads a money amount the way people type it anywhere in the world:
// 1,250.00 / 1.250,00 / 1 250,00 / 1250 / 1'250.50 / ١٬٢٥٠٫٥٠ / ۱۲۵۰ / (1,250) / -1250 / $1,250 / 1.250 (= 1250)
// Returns null when the text holds no usable number.
export function parseAmount(input: string | number | null | undefined): number | null {
  if (input === null || input === undefined) return null;
  if (typeof input === 'number') return Number.isFinite(input) ? input : null;
  let s = String(input).trim();
  if (!s) return null;
  // Arabic-Indic (U+0660) and Eastern Arabic / Persian (U+06F0) digits, Arabic decimal and thousands marks
  s = s.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/٫/g, '.').replace(/[٬،]/g, ',');
  const negative = /^\(.*\)$/.test(s) || /^[^\d]*[-−]/.test(s) || /[-−]$/.test(s);
  // Keep digits and the two possible separators; spaces (incl. NBSP / thin), apostrophes, currency go
  s = s.replace(/[^\d.,]/g, '');
  if (!/\d/.test(s)) return null;
  const lastDot = s.lastIndexOf('.');
  const lastComma = s.lastIndexOf(',');
  let decimal: '.' | ',' | null = null;
  if (lastDot >= 0 && lastComma >= 0) decimal = lastDot > lastComma ? '.' : ',';
  else {
    const sep = lastDot >= 0 ? '.' : lastComma >= 0 ? ',' : null;
    if (sep) {
      const parts = s.split(sep);
      const tail = parts[parts.length - 1];
      // One separator followed by exactly 3 digits (1.250 / 1,250) is a thousands mark; repeated ones too
      decimal = parts.length === 2 && tail.length !== 3 ? sep : null;
      if (parts.length === 2 && tail.length === 3 && parts[0] === '0') decimal = sep; // 0.250
    }
  }
  const thousands = decimal === '.' ? ',' : decimal === ',' ? '.' : null;
  let clean = s;
  if (thousands) clean = clean.split(thousands).join('');
  if (decimal) {
    const i = clean.lastIndexOf(decimal);
    clean = clean.slice(0, i).replace(/[.,]/g, '') + '.' + clean.slice(i + 1).replace(/[.,]/g, '');
  } else clean = clean.replace(/[.,]/g, '');
  const n = Number(clean);
  if (!Number.isFinite(n)) return null;
  return negative ? -n : n;
}

export default parseAmount;
