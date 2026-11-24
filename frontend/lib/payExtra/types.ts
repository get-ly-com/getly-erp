import type { Checked, Ctx, StartInput, Started } from '@/lib/payAdapters';

// One extra gateway adapter (server only). start() opens a hosted checkout / payment link with the company's OWN
// keys and returns the link; check() asks the gateway for the payment's status. Never trust a browser redirect.
export type ExtraAdapter = {
  start: (ctx: Ctx, input: StartInput) => Promise<Started>;
  check: (ctx: Ctx, ref: string) => Promise<Checked>;
};
