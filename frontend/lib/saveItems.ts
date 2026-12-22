// Saves the items an import file holds. Each item goes in with its stock, tags and photos in one step, or not at all.
import { api } from './api';
import { rpc } from './db';
import type { ItemBody, ItemCategory, ItemLists } from './importItems';

type SavedItem = { sku: string; barcode?: string | null };

export const loadItemLists = async (saved: SavedItem[], suppliers: ItemLists['suppliers']): Promise<ItemLists> => {
  const [categories, places] = await Promise.all([rpc<ItemCategory[]>('inventory', 'categories_overview'), api.get('/api/inventory/locations')]);
  const barcodes = new Map(saved.filter((row) => row.barcode).map((row) => [String(row.barcode), row.sku.trim().toLowerCase()]));
  return { categories, suppliers, places, barcodes };
};

// Rows are saved side by side, so a new category is asked for once and shared. A name is only used once in a company.
const categorySaver = (known: ItemCategory[]) => {
  const ids = new Map<string, Promise<string>>(known.map((row) => [row.name.trim().toLowerCase(), Promise.resolve(row.id)]));
  const idOf = (path: string[]): Promise<string> => {
    const name = path[path.length - 1];
    const key = name.toLowerCase();
    const found = ids.get(key);
    if (found) return found;
    const saving = (path.length > 1 ? idOf([path[0]]) : Promise.resolve(null))
      .then((parent) => rpc<string>('inventory', 'save_category', { p_id: null, p_name: name, p_parent: parent }));
    ids.set(key, saving);
    // A failed one can be tried again by a later row
    saving.catch(() => ids.delete(key));
    return saving;
  };
  return idOf;
};

export const itemSaver = (lists: ItemLists) => {
  const categoryId = categorySaver(lists.categories);
  return async ({ item, category, stock, tags, photos }: ItemBody) => rpc<string>('inventory', 'import_item', {
    p_data: {
      ...item,
      category_id: category.length ? await categoryId(category) : null,
      stock: stock.map(({ quantity, unit_cost, location_id }) => ({ quantity, unit_cost, location_id })),
      tags,
      photos
    }
  });
};
