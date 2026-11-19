// Types for getly.js (Get-ly API client v1.0.0)

export declare const VERSION: string;

export interface Contact { id: string; name: string; email: string | null; phone: string | null; job_title: string | null; company_id: string | null; source: string | null; created_at: string; updated_at: string; }
export interface Lead { id: string; name: string; email: string | null; phone: string | null; company_name: string | null; job_title: string | null; source: string | null; campaign: string | null; status: 'new' | 'working' | 'disqualified' | 'converted'; score: number; converted_contact_id: string | null; converted_at: string | null; created_at: string; updated_at: string; }
export interface Invoice { id: string; invoice_number: string; status: string; customer_id: string | null; customer_name: string | null; invoice_date: string | null; due_date: string | null; currency: string; subtotal: number; tax_amount: number; amount: number; amount_paid: number; amount_credited: number; paid_at: string | null; created_at: string; updated_at: string; }
export interface Deal { id: string; title: string; value: number | null; stage: string | null; status: 'open' | 'won' | 'lost' | null; contact_id: string | null; company_id: string | null; expected_close: string | null; closed_at: string | null; created_at: string; updated_at: string; }
export interface Item { id: string; sku: string | null; name: string; quantity: number; price: number | null; reorder_level: number | null; created_at: string; updated_at: string; }

export interface Page<T> { object: 'list'; resource: string; data: T[]; limit: number; offset: number; has_more: boolean; next_offset: number | null; }
export interface ListParams { limit?: number; offset?: number; }

export interface PersonInput {
  name?: string; first_name?: string; last_name?: string; email?: string; phone?: string;
  company?: string; job_title?: string; message?: string; source?: string; campaign?: string;
  [field: string]: unknown;
}
export interface Created<T> { created: boolean; data: T; /** true when the answer came from an earlier request with the same idempotency key */ readonly replayed?: boolean; }
export interface RequestOptions { idempotencyKey?: string; signal?: AbortSignal; }

export interface ReadResource<T> {
  list(params?: ListParams): Promise<Page<T>>;
  get(id: string): Promise<T>;
  all(params?: ListParams): AsyncGenerator<T, void, unknown>;
}
export interface WriteResource<T> extends ReadResource<T> {
  create(fields: PersonInput, options?: RequestOptions): Promise<Created<T>>;
}

export interface GetlyOptions { baseUrl?: string; maxRetries?: number; timeout?: number; fetch?: typeof fetch; }

export declare class Getly {
  constructor(apiKey: string, options?: GetlyOptions);
  readonly contacts: WriteResource<Contact>;
  readonly leads: WriteResource<Lead>;
  readonly invoices: ReadResource<Invoice>;
  readonly deals: ReadResource<Deal>;
  readonly items: ReadResource<Item>;
  request<T = unknown>(method: 'GET' | 'POST', path: string, options?: RequestOptions & { query?: Record<string, unknown>; body?: unknown }): Promise<T>;
  paginate<T = unknown>(resource: string, params?: ListParams): AsyncGenerator<T, void, unknown>;
}
export default Getly;

export declare class GetlyError extends Error { status: number; body: unknown; headers: Headers | null; }
export declare class AuthenticationError extends GetlyError {}
export declare class PaymentRequiredError extends GetlyError {}
export declare class PermissionError extends GetlyError {}
export declare class NotFoundError extends GetlyError {}
export declare class ValidationError extends GetlyError {}
export declare class RateLimitError extends GetlyError { retryAfter: number | null; }
export declare class ConnectionError extends GetlyError { cause: unknown; }
