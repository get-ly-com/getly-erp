import type { GatewaySpec } from '@/lib/gatewaySpecs/types';
import { SPECS as americas } from '@/lib/gatewaySpecs/americas';
import { SPECS as asia } from '@/lib/gatewaySpecs/asia';
import { SPECS as europe1 } from '@/lib/gatewaySpecs/europe1';
import { SPECS as extra3 } from '@/lib/gatewaySpecs/extra3';
import { SPECS as europe2 } from '@/lib/gatewaySpecs/europe2';
import { SPECS as mea } from '@/lib/gatewaySpecs/mea';

// Settings-form specs for the extra gateways (client safe), matching lib/payExtra one to one.
export const EXTRA_SPECS: GatewaySpec[] = [...europe1, ...europe2, ...mea, ...asia, ...americas, ...extra3];
export const EXTRA_SPEC: Record<string, GatewaySpec> = Object.fromEntries(EXTRA_SPECS.map((s) => [s.code, s]));
