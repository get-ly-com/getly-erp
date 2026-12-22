// The choices offered for a Pushover alert, on Push alerts and in Workflows (checked again in migration 8930)
export const LOUDNESS: [number, string][] = [[-1, 'Silent'], [0, 'Normal'], [1, 'Loud, even in quiet hours']];
export const SEND_WHEN: [string, string][] = [['always', 'Any time'], ['work_hours', 'Only in working hours'], ['outside_hours', 'Only outside working hours']];
