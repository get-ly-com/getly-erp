// The courier connector interface. Every provider (the built-in test courier, Shippo, and any added later)
// implements these four operations. Pure types plus one error class, so the tests can load it directly.

export type TrackStatus = 'pre_transit' | 'in_transit' | 'out_for_delivery' | 'delivered' | 'returned' | 'failure' | 'unknown';
export type LabelFormat = 'PDF' | 'PDF_4x6' | 'ZPLII';

export type Address = {
  name: string; company?: string; street1: string; street2?: string; city: string; state?: string;
  zip: string; country: string; phone?: string; email?: string;
};

export type Parcel = { weight_kg: number; length_cm?: number | null; width_cm?: number | null; height_cm?: number | null };

export type Rate = {
  id: string;                    // the provider's rate id, sent back to buy the label
  carrier: string;
  service: string;
  amount: number | null;
  currency: string | null;
  est_days: number | null;
  carrier_token?: string | null; // the provider's carrier code, used for tracking
  shipment_id?: string | null;
};

export type LabelResult = {
  carrier: string; service: string | null; amount: number | null; currency: string | null; est_days: number | null;
  tracking_number: string; tracking_url: string | null; label_url: string; label_format: LabelFormat;
  provider_label_id: string | null; provider_rate_id: string | null; provider_shipment_id: string | null; carrier_token: string | null;
};

export type TrackEvent = { status: TrackStatus; detail?: string | null; location?: string | null; occurred_at?: string | null };
export type TrackResult = TrackEvent & { events: TrackEvent[] };

// What the database hands back about a label for cancel and track
export type LabelRef = {
  id: string; tracking_number: string; carrier: string; carrier_token?: string | null;
  provider_label_id?: string | null; created_at: string;
};

export type CarrierContext = {
  secret: string | null;         // the company's provider key, read from Vault by the database
  mode: 'test' | 'live';
  origin: string;                // this app's address, for the test courier's label links
  labelFormat: LabelFormat;
  now?: Date;                    // tests pin the clock
};

export type RateRequest = { from: Address; to: Address; parcels: Parcel[]; currency?: string | null };
export type LabelRequest = RateRequest & { rateId: string };

export interface CarrierProvider {
  code: 'test_courier' | 'shippo';
  name: string;
  needsSecret: boolean;
  rates(ctx: CarrierContext, req: RateRequest): Promise<Rate[]>;
  createLabel(ctx: CarrierContext, req: LabelRequest): Promise<LabelResult>;
  cancelLabel(ctx: CarrierContext, label: LabelRef): Promise<{ detail: string }>;
  track(ctx: CarrierContext, label: LabelRef): Promise<TrackResult>;
}

export class CarrierError extends Error {
  status: number;
  constructor(message: string, status = 502) { super(message); this.status = status; }
}
