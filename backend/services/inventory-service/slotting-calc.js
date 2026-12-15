// Slotting plan: put fast movers in the closest pick slots that can hold them.
// Each slot holds one SKU. SKUs are placed in velocity order (fastest first); each takes the
// closest free slot whose capacity fits its size. SKUs that cannot be placed are reported.
// Pure function: never mutates its inputs and never touches the database.

const isNonNegativeNumber = (value) => typeof value === 'number' && Number.isFinite(value) && value >= 0;
const isPositiveNumber = (value) => isNonNegativeNumber(value) && value > 0;

const requireSku = (sku) => {
  if (!sku || typeof sku !== 'object') throw new TypeError('SKU must be an object');
  if (typeof sku.sku !== 'string' || sku.sku.length === 0) throw new TypeError('SKU needs a code');
  if (!isNonNegativeNumber(sku.velocity)) throw new TypeError(`SKU ${sku.sku} needs a velocity of zero or more`);
  if (!isPositiveNumber(sku.size)) throw new TypeError(`SKU ${sku.sku} needs a positive size`);
};

const requireSlot = (slot) => {
  if (!slot || typeof slot !== 'object') throw new TypeError('Slot must be an object');
  if (typeof slot.id !== 'string' || slot.id.length === 0) throw new TypeError('Slot needs an id');
  if (!isPositiveNumber(slot.capacity)) throw new TypeError(`Slot ${slot.id} needs a positive capacity`);
  if (!isNonNegativeNumber(slot.distance)) throw new TypeError(`Slot ${slot.id} needs a distance of zero or more`);
};

const byVelocityThenCode = (a, b) => (b.velocity - a.velocity) || a.sku.localeCompare(b.sku);
const byDistanceThenId = (a, b) => (a.distance - b.distance) || a.id.localeCompare(b.id);

const planSlotting = (skus, slots) => {
  skus.forEach(requireSku);
  slots.forEach(requireSlot);

  // Copies, so the caller's arrays are never reordered
  const fastestFirst = [...skus].sort(byVelocityThenCode);
  const closestFirst = [...slots].sort(byDistanceThenId);
  const taken = new Set();
  const assignments = [];
  const unplaced = [];

  fastestFirst.forEach((item) => {
    const fitting = closestFirst.filter((slot) => slot.capacity >= item.size);
    if (fitting.length === 0) {
      unplaced.push({ sku: item.sku, reason: 'too_large' });
      return;
    }
    const slot = fitting.find((candidate) => !taken.has(candidate.id));
    if (!slot) {
      unplaced.push({ sku: item.sku, reason: 'no_free_slot' });
      return;
    }
    taken.add(slot.id);
    assignments.push({ sku: item.sku, slot_id: slot.id, velocity: item.velocity, distance: slot.distance });
  });

  return { assignments, unplaced };
};

module.exports = { planSlotting };
