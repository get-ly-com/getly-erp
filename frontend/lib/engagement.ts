import type { NextApiResponse } from 'next';

// The Phase 5 landing-page and form APIs (pages/api/engagement/*) need migrations 420 and 421,
// which are not applied yet: their tables (forms, form_fields, form_submissions, tracking_events,
// copy_variants) don't exist. Until they are, every route answers 503 instead of failing against
// missing tables. Flip this once the migrations are applied and each route is checked.
export const ENGAGEMENT_API_LIVE = false;

export const engagementNotReady = (res: NextApiResponse) =>
  res.status(503).json({ error: 'Landing pages and forms are not switched on yet' });
