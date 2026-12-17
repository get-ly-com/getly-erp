// Dock scheduling: allocate booking requests to doors without overlap.
// Bookings are placed in start-time order. Each takes its preferred door when that door is
// compatible with the trailer and free, otherwise the first compatible free door in the order given.
// Times are half-open: a booking ending at 09:00 does not clash with one starting at 09:00.
// Requests that cannot be placed are reported with the nearest conflicting booking.
// Pure function: never mutates its inputs and never touches the database.

const requireDoor = (door) => {
  if (!door || typeof door !== 'object') throw new TypeError('Door must be an object');
  if (typeof door.id !== 'string' || door.id.length === 0) throw new TypeError('Door needs an id');
  if (!Array.isArray(door.types)) throw new TypeError(`Door ${door.id} needs a list of trailer types`);
};

const toInterval = (booking) => {
  const startMs = Date.parse(booking?.start);
  const endMs = Date.parse(booking?.end);
  if (typeof booking?.id !== 'string' || booking.id.length === 0) throw new TypeError('Booking needs an id');
  if (Number.isNaN(startMs) || Number.isNaN(endMs)) throw new TypeError(`Booking ${booking.id} needs readable start and end times`);
  if (endMs <= startMs) throw new TypeError(`Booking ${booking.id} must end after it starts`);
  return { ...booking, startMs, endMs };
};

const overlaps = (a, b) => a.startMs < b.endMs && b.startMs < a.endMs;

const toConflictSummary = (placement) => ({
  booking_id: placement.booking_id,
  door_id: placement.door_id,
  start: placement.start,
  end: placement.end
});

// Closest in start time to the request, so the report names the clash most worth moving
const nearestConflict = (request, candidates) => candidates
  .filter((placement) => overlaps(request, placement))
  .sort((a, b) => Math.abs(a.startMs - request.startMs) - Math.abs(b.startMs - request.startMs))[0];

const scheduleDocks = (doors, bookings) => {
  doors.forEach(requireDoor);
  const requests = bookings
    .map(toInterval)
    .sort((a, b) => a.startMs - b.startMs || a.endMs - b.endMs || a.id.localeCompare(b.id));

  const placed = [];
  const unplaced = [];

  requests.forEach((request) => {
    const compatible = doors.filter((door) => door.types.includes(request.trailer_type));
    if (compatible.length === 0) {
      unplaced.push({ booking_id: request.id, reason: 'no_compatible_door', nearest_conflict: null });
      return;
    }

    const isFree = (door) => !placed.some((p) => p.door_id === door.id && overlaps(request, p));
    const free = compatible.filter(isFree);
    const preferred = free.find((door) => door.id === request.door_preference);
    const chosen = preferred ?? free[0];

    if (chosen) {
      placed.push({
        booking_id: request.id,
        door_id: chosen.id,
        start: request.start,
        end: request.end,
        startMs: request.startMs,
        endMs: request.endMs
      });
      return;
    }

    const compatibleIds = new Set(compatible.map((door) => door.id));
    const conflict = nearestConflict(request, placed.filter((p) => compatibleIds.has(p.door_id)));
    unplaced.push({
      booking_id: request.id,
      reason: 'all_doors_busy',
      nearest_conflict: conflict ? toConflictSummary(conflict) : null
    });
  });

  const placements = placed.map(({ booking_id, door_id, start, end }) => ({ booking_id, door_id, start, end }));
  return { placements, unplaced };
};

module.exports = { scheduleDocks };
