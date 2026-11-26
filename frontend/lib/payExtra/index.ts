import type { ExtraAdapter } from '@/lib/payExtra/types';
import { ADAPTERS as americas } from '@/lib/payExtra/americas';
import { ADAPTERS as asia } from '@/lib/payExtra/asia';
import { ADAPTERS as europe1 } from '@/lib/payExtra/europe1';
import { ADAPTERS as extra3 } from '@/lib/payExtra/extra3';
import { ADAPTERS as europe2 } from '@/lib/payExtra/europe2';
import { ADAPTERS as mea } from '@/lib/payExtra/mea';

// Registry of the extra gateway adapters (server only), one file per region. The settings form for each one is
// in lib/gatewaySpecs; the database list is commerce.gateway_specs (scripts/gateway-specs-sql.mjs).
export const EXTRA_ADAPTERS: Record<string, ExtraAdapter> = { ...europe1, ...europe2, ...mea, ...asia, ...americas, ...extra3 };
