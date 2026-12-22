// Row rules for the item list on the Import screen: category, supplier, warehouse, opening stock, cost, tags and photos.
// Opening stock is booked in the accounts as it is saved, so a number that could be read two ways is refused, never guessed.
import { type Built, type Get, importAmount } from './importLists';

export type ItemCategory = { id: string; name: string; path: string; parent_id: string | null };
export type ItemPlace = { id: string; name: string; active: boolean; is_main?: boolean };
export type ItemLists = {
  categories: ItemCategory[];
  suppliers: { id: string; name: string }[];
  places: ItemPlace[];
  // Barcode to the SKU (lower case) that has it
  barcodes: Map<string, string>;
};
export type OpeningStock = { quantity: number; unit_cost: number | null; location_id: string | null; place: string };
export type ItemBody = {
  item: { sku: string; name: string; price: number | null; barcode: string; unit: string; vendor_id: string; reorder_level: number; reorder_to: number };
  // Main category, then sub-category
  category: string[];
  // One for each warehouse the item is in
  stock: OpeningStock[];
  tags: string[];
  photos: string[];
  cost: number | null;
};

export const ITEM_FIELDS = [
  { key: 'name', label: 'Item name' },
  { key: 'sku', label: 'SKU' },
  { key: 'barcode', label: 'Barcode' },
  { key: 'category', label: 'Category', hint: 'Added if it is new. Write a sub-category as Clothing / Shirts' },
  { key: 'supplier', label: 'Usual supplier', hint: 'The name of a supplier you already have' },
  { key: 'price', label: 'Selling price' },
  { key: 'unit_cost', label: 'Cost of each', hint: 'Used to value the opening stock' },
  { key: 'stock', label: 'Opening stock', hint: 'Whole numbers' },
  { key: 'warehouse', label: 'Warehouse', hint: 'Where the opening stock is kept. Your main warehouse when empty.' },
  { key: 'unit', label: 'Unit' },
  { key: 'reorder_level', label: 'Reorder level' },
  { key: 'reorder_to', label: 'Order up to' },
  { key: 'tags', label: 'Tags', hint: 'Separate tags with a comma' },
  { key: 'photo', label: 'Photo link', hint: 'A web link starting with https://' }
];

export const ITEM_COLUMN_NAMES: Record<string, string[]> = {
  unit_cost: ['cost of each', 'unit cost', 'cost price', 'purchase price', 'purchase cost', 'purchase rate', 'purchasesunitprice', 'purchases unit price', 'cost', 'average cost', 'buying price'],
  stock: ['opening stock', 'opening quantity', 'stock on hand', 'quantity on hand', 'qty on hand', 'on hand', 'quantity', 'qty', 'stock', 'initial number', 'inventory'],
  warehouse: ['warehouse', 'warehouse name', 'location', 'place', 'warehouse code'],
  supplier: ['usual supplier', 'supplier', 'supplier name', 'vendor', 'vendor name', 'preferred vendor'],
  reorder_level: ['reorder level', 'reorder point', 'minimum stock', 'min stock', 'inventory minimum'],
  reorder_to: ['order up to', 'reorder to', 'maximum stock', 'max stock', 'inventory maximum'],
  tags: ['tags', 'tag', 'labels'],
  photo: ['photo link', 'photo', 'photo url', 'image', 'image url', 'image link', 'image src', 'picture']
};

export const ITEM_EXAMPLE = [
  ITEM_FIELDS.map(({ label }) => label),
  ['Blue shirt', 'SHIRT-BLUE', '5012345678900', 'Clothing / Shirts', '', '25.00', '11.50', '40', '', 'pcs', '10', '50', 'summer, cotton', ''],
  ['Desk lamp', 'LAMP-01', '', 'Lighting', '', '39.00', '', '', '', 'pcs', '', '', '', '']
];

const lower = (value: unknown) => String(value ?? '').trim().toLowerCase();

// importAmount refuses "0.125" and "1.2345", which can only be decimals
const amount = (text: string) => importAmount(text) ?? (/^(0?\.\d+|\d+\.\d{4,})$/.test(text) || /^0\.\d+$/.test(text) ? Number(text) : null);

const readAmount = (text: string, what: string): { value: number | null; problem?: string } => {
  if (!text) return { value: null };
  const value = amount(text);
  if (value === null) return { value, problem: `The ${what} "${text}" can't be read. Write it with two decimals, like 12.50` };
  if (value < 0) return { value: null, problem: `The ${what} "${text}" is below zero` };
  return { value };
};

const readWhole = (text: string, what: string): { value: number; problem?: string } => {
  if (!text) return { value: 0 };
  const value = amount(text);
  if (value === null || !Number.isInteger(value)) return { value: 0, problem: `The ${what} "${text}" isn't a whole number` };
  if (value < 0) return { value: 0, problem: `The ${what} "${text}" is below zero` };
  return { value };
};

// Excel turns long codes into 5.01235E+12 and drops the last digits for good
const SHORTENED = /^\d(\.\d+)?e\+\d+$/i;
const shortened = (what: string, code: string) =>
  `The spreadsheet shortened the ${what} to "${code}". Set that column to Text, put the full code back and save the file again`;

// "Clothing / Shirts", "Clothing > Shirts" or "Clothing:Shirts". We go one level deep, so of a longer path the last two are kept.
export const categoryPath = (text: string) => text.split(/\s+\/\s+|\s*[>:]\s*/).map((part) => part.trim()).filter(Boolean).slice(-2);

const joined = (path: string[]) => path.join(' / ');

// A category name can be used once in a company, so a name always means one place in the list
const categoryBook = (categories: ItemCategory[]) => {
  const mains = new Map(categories.filter((row) => !row.parent_id).map((row) => [row.id, row.name]));
  const book = new Map(categories.map((row) => [lower(row.name), row.parent_id ? [mains.get(row.parent_id) || '', row.name] : [row.name]]));
  const taken = (name: string, at: string[]) =>
    `The category name "${name}" is already used by "${joined(at)}". Each name can be used once, so give this one another name`;
  return (path: string[]): { path: string[]; problem?: string } => {
    if (!path.length) return { path };
    const [main, sub] = path;
    const mainAt = book.get(lower(main));
    if (!sub) {
      if (!mainAt) book.set(lower(main), [main]);
      return { path: mainAt || [main] };
    }
    if (mainAt && mainAt.length > 1) return { path, problem: taken(main, mainAt) };
    const subAt = book.get(lower(sub));
    if (subAt && lower(joined(subAt)) !== lower(joined(path))) return { path, problem: taken(sub, subAt) };
    if (lower(main) === lower(sub)) return { path, problem: `The category "${joined(path)}" has the same name twice` };
    if (!mainAt) book.set(lower(main), [main]);
    if (!subAt) book.set(lower(sub), [(mainAt || [main])[0], sub]);
    return { path: book.get(lower(sub))! };
  };
};

const findPlace = (places: ItemPlace[], name: string): { place?: ItemPlace; problem?: string } => {
  const named = places.filter((row) => lower(row.name) === lower(name));
  const place = named.find((row) => row.active);
  if (place) return named.filter((row) => row.active).length > 1 ? { problem: `You have more than one warehouse called "${name}"` } : { place };
  return { problem: named.length ? `The warehouse "${name}" is archived` : `"${name}" isn't one of your warehouses. Add it under Warehouses first` };
};

const readStock = (get: Get, places: ItemPlace[]): { stock?: OpeningStock[]; cost?: number | null; problem?: string } => {
  const quantity = readWhole(get('stock'), 'opening stock');
  const cost = readAmount(get('unit_cost'), 'cost');
  const problem = quantity.problem || cost.problem;
  if (problem) return { problem };
  if (!quantity.value) return { stock: [], cost: cost.value };
  const name = get('warehouse');
  const found = name ? findPlace(places, name) : { place: places.find((row) => row.is_main) };
  if (found.problem) return { problem: found.problem };
  return { stock: [{ quantity: quantity.value, unit_cost: cost.value, location_id: found.place?.id || null, place: found.place?.name || 'your main warehouse' }], cost: cost.value };
};

const MAX_PHOTOS = 9;
const readPhotos = (text: string): { photos: string[]; problem?: string } => {
  const photos = text.split(/\s+|[|;]|,(?=\s*https?:)/).filter(Boolean);
  const bad = photos.find((link) => !/^https:\/\/[^\s<>"']+$/.test(link) || link.length > 500);
  if (bad) return { photos, problem: `The photo link "${bad.slice(0, 80)}" must start with https:// and be under 500 characters` };
  return photos.length > MAX_PHOTOS ? { photos, problem: `An item can have up to ${MAX_PHOTOS} photos` } : { photos };
};

const readCodes = (sku: string, barcode: string, lists: ItemLists) => {
  if (SHORTENED.test(sku)) return shortened('SKU', sku);
  if (SHORTENED.test(barcode)) return shortened('barcode', barcode);
  const owner = barcode ? lists.barcodes.get(barcode) : undefined;
  return owner && owner !== lower(sku) ? `The barcode ${barcode} is already on SKU ${owner.toUpperCase()}` : undefined;
};

const readItem = (get: Get, lists: ItemLists): Built => {
  const [sku, name, barcode, unit, supplier] = ['sku', 'name', 'barcode', 'unit', 'supplier'].map(get);
  if (!name) return { problem: 'No item name' };
  if (!sku) return { problem: 'No SKU' };
  const price = readAmount(get('price'), 'price');
  const level = readWhole(get('reorder_level'), 'reorder level');
  const upTo = readWhole(get('reorder_to'), 'order up to');
  const { stock = [], cost = null, problem } = readStock(get, lists.places);
  const { photos, problem: badPhoto } = readPhotos(get('photo'));
  const wrong = readCodes(sku, barcode, lists) || price.problem || level.problem || upTo.problem || problem || badPhoto;
  if (wrong) return { problem: wrong };
  const vendor = supplier ? lists.suppliers.find((row) => lower(row.name) === lower(supplier)) : undefined;
  if (supplier && !vendor) return { problem: `"${supplier}" isn't one of your suppliers. Import your vendors first, or leave the supplier out` };

  const body: ItemBody = {
    item: { sku, name, price: price.value, barcode, unit, vendor_id: vendor?.id || '', reorder_level: level.value, reorder_to: upTo.value },
    category: categoryPath(get('category')),
    stock,
    tags: get('tags').split(/[,;|]/).map((tag) => tag.trim()).filter(Boolean),
    photos,
    cost
  };
  return { body, key: lower(sku) };
};

// The SKU comes back with a problem too, so the other rows of that item can wait for it
export const buildItem = (get: Get, lists: ItemLists): Built => ({ key: lower(get('sku')), ...readItem(get, lists) });

// The same SKU again adds its warehouse to the item. What the first row left empty is taken from the later one.
export const mergeRows = (first: ItemBody, again: ItemBody): ItemBody => {
  const cost = first.cost ?? again.cost;
  const { item: a } = first;
  const { item: b } = again;
  return {
    item: {
      ...a, price: a.price ?? b.price, barcode: a.barcode || b.barcode, unit: a.unit || b.unit, vendor_id: a.vendor_id || b.vendor_id,
      reorder_level: a.reorder_level || b.reorder_level, reorder_to: a.reorder_to || b.reorder_to
    },
    category: first.category.length ? first.category : again.category,
    // Stock without a cost is worth what the item's other rows say, whichever row comes first
    stock: [...first.stock, ...again.stock].map((row) => ({ ...row, unit_cost: row.unit_cost ?? cost })),
    tags: [...new Set([...first.tags, ...again.tags])],
    photos: [...new Set([...first.photos, ...again.photos])].slice(0, MAX_PHOTOS),
    cost
  };
};

export const itemPlanTotals = (bodies: ItemBody[], categories: ItemCategory[]) => {
  const stock = bodies.flatMap((body) => body.stock);
  const known = new Set(categories.map(({ name }) => lower(name)));
  const added = bodies.map(({ category }) => category).filter((path) => path.length && !known.has(lower(path[path.length - 1])));
  return {
    units: stock.reduce((sum, row) => sum + row.quantity, 0),
    value: stock.reduce((sum, row) => sum + Math.round(row.quantity * (row.unit_cost || 0) * 100) / 100, 0),
    uncosted: bodies.filter((body) => body.stock.some((row) => row.unit_cost === null)).length,
    costUnused: bodies.filter((body) => body.cost && !body.stock.length).length,
    newCategories: [...new Map(added.map((path) => [lower(joined(path)), joined(path)])).values()]
  };
};

// `rows` is every row of the file that makes up the item, so none goes unmentioned when it can't be saved
export type PlannedItem = { index: number; key: string; body: ItemBody; rows: number[] };
type Problem = { index: number; reason: string };

const WAITING = 'Another row with this SKU has a problem. Fix that one and import them together';
const samePlace = (first: ItemBody, again: ItemBody) => again.stock.some((row) => first.stock.some(({ location_id }) => location_id === row.location_id));

// Sorts the file into items to add, ones already here and rows with a problem. When one row of an item has a problem, its other
// rows wait too: adding half of them would make the fixed row look like an item that is already here.
export const planItems = (rows: Get[], lists: ItemLists, existing: Set<string>) => {
  const barcodes = new Map(lists.barcodes);
  const placeCategory = categoryBook(lists.categories);
  const add = new Map<string, PlannedItem>();
  const duplicates: PlannedItem[] = [];
  const failed: Problem[] = [];
  const stuck = new Set<string>();
  rows.forEach((get, index) => {
    const built = buildItem(get, { ...lists, barcodes });
    const { key = '' } = built;
    if (existing.has(key)) return duplicates.push({ index, key, body: built.body, rows: [index] });
    const category = built.problem ? { path: [] } : placeCategory(built.body.category);
    const first = add.get(key);
    const repeat = !built.problem && first && samePlace(first.body, built.body)
      ? `This SKU has stock in ${built.body.stock[0].place} on more than one row. Put the total on one row` : undefined;
    const problem = built.problem || category.problem || repeat;
    if (problem) {
      if (key) stuck.add(key);
      return failed.push({ index, reason: problem });
    }
    const body: ItemBody = { ...built.body, category: category.path };
    if (body.item.barcode) barcodes.set(body.item.barcode, key);
    return add.set(key, first ? { ...first, body: mergeRows(first.body, body), rows: [...first.rows, index] } : { index, key, body, rows: [index] });
  });
  const planned = [...add.values()];
  const waiting = planned.filter(({ key }) => stuck.has(key)).flatMap((item) => item.rows).map((index) => ({ index, reason: WAITING }));
  return {
    add: planned.filter(({ key }) => !stuck.has(key)),
    duplicates,
    failed: [...failed, ...waiting].sort((a, b) => a.index - b.index)
  };
};
