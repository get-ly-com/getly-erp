import { rpc } from './db';

// Purchase order money and details (migration 9160). The database works out the net price again on save; this is the
// same sum, so the form shows what will be stored.

export type OrderOptions = {
  addresses: { label: string; address: string }[];
  tags: string[];
  payment_terms: string | null;
  terms: string | null;
};
export type OrderLine = {
  description: string;
  account_id: string;
  quantity: string;
  unit_price: string;
  tax_rate_id?: string | null;
  cost_center_id?: string | null;
  discount_pct?: string | number;
  list_price?: string | number;
  kind?: string;
  [key: string]: unknown;
};
export type OrderTotals = { goods: number; discount: number; shipping: number; tax: number; total: number };

export const blankLine = {
  description: '',
  account_id: '',
  quantity: '1',
  unit_price: '',
  tax_rate_id: '',
  cost_center_id: '',
};

const round = (value: number, places: number) => Number(`${Math.round(Number(`${value}e${places}`))}e-${places}`) || 0;
const num = (value: unknown) => Number(value || 0) || 0;

export const isShipping = (line: OrderLine) => line.kind === 'shipping';
const hasDiscount = (line: OrderLine) => !isShipping(line) && num(line.discount_pct) > 0;

// In the form, unit_price is always the price before discount
export const netPrice = (line: OrderLine): number =>
  hasDiscount(line) ? round((num(line.unit_price) * (100 - num(line.discount_pct))) / 100, 6) : num(line.unit_price);

export const lineAmount = (line: OrderLine): number =>
  round((isShipping(line) ? 1 : num(line.quantity)) * netPrice(line), 2);

export function orderTotals(lines: OrderLine[], taxRates: { id: string; rate: number | string }[]): OrderTotals {
  const goodsLines = lines.filter((line) => !isShipping(line));
  const net = goodsLines.reduce((sum, line) => sum + lineAmount(line), 0);
  const goods = goodsLines.reduce((sum, line) => sum + round(num(line.quantity) * num(line.unit_price), 2), 0);
  const shipping = lines.filter(isShipping).reduce((sum, line) => sum + lineAmount(line), 0);
  const tax = lines.reduce(
    (sum, line) =>
      sum + round((lineAmount(line) * num(taxRates.find(({ id }) => id === line.tax_rate_id)?.rate)) / 100, 2),
    0,
  );
  return {
    goods: round(goods, 2),
    discount: round(goods - net, 2),
    shipping: round(shipping, 2),
    tax: round(tax, 2),
    total: round(net + shipping + tax, 2),
  };
}

// Saved line -> form line, and back
export const toFormLine = (line: OrderLine): OrderLine => {
  if (!num(line.discount_pct)) return line;
  const { list_price, ...rest } = line;
  return { ...rest, unit_price: String(list_price ?? line.unit_price) };
};

export const toSavedLine = (line: OrderLine): OrderLine => {
  const { discount_pct, list_price, ...rest } = line;
  return hasDiscount(line)
    ? {
        ...rest,
        discount_pct: String(discount_pct),
        list_price: String(line.unit_price),
        unit_price: String(netPrice(line)),
      }
    : rest;
};

export const parseTags = (text: string): string[] => {
  const seen = new Set<string>();
  return text
    .split(',')
    .map((tag) => tag.trim())
    .filter((tag) => {
      const key = tag.toLowerCase();
      if (!tag || seen.has(key)) return false;
      seen.add(key);
      return true;
    });
};

// True when the database doesn't have this function yet, so the screen can keep to what it had before
export const isMissingFunction = (error: unknown): boolean =>
  /could not find the function/i.test(error instanceof Error ? error.message : String(error));

export const loadOrderOptions = (): Promise<OrderOptions | null> =>
  rpc<OrderOptions>('accounting', 'order_form_options').catch((error) => {
    if (isMissingFunction(error)) return null;
    throw error;
  });
