// Turning a moment into what a clock on the wall shows in a time zone, and back. For date and time boxes, which have no zone of their own.
export const wallTime = (value: string | number, zone: string): string => {
  const parts = new Intl.DateTimeFormat('en-CA', { timeZone: zone, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' })
    .formatToParts(new Date(value));
  const get = (type: string) => parts.find((p) => p.type === type)?.value || '';
  return `${get('year')}-${get('month')}-${get('day')}T${get('hour')}:${get('minute')}`;
};

// The second look corrects times next to a clock change
export const fromWallTime = (local: string, zone: string): string => {
  const wanted = Date.parse(`${local}Z`);
  const offsetAt = (moment: number) => Date.parse(`${wallTime(moment, zone)}Z`) - Math.floor(moment / 60000) * 60000;
  const first = wanted - offsetAt(wanted);
  return new Date(wanted - offsetAt(first)).toISOString();
};
