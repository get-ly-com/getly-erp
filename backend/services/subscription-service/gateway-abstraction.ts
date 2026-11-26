/**
 * Gateway Abstraction Layer
 * Unified interface for all 100+ payment gateways
 * Routes charges, refunds, and payment lookups to the correct gateway
 */

export interface GatewayConfig {
  code: string; // 'stripe', 'adyen', 'razorpay', etc.
  mode: 'test' | 'live';
  apiKey: string; // Encrypted in DB
  apiSecret?: string; // Some gateways need both
  customConfig?: Record<string, string | number | boolean>; // Country, merchant_id, etc.
}

export interface ChargeRequest {
  tenantId: string;
  subscriptionId: string;
  customerId: string; // Customer in the gateway (Stripe customer_id, etc.)
  amount: number; // In cents (or gateway's smallest unit)
  currency: string; // ISO 4217 (USD, AED, etc.)
  description: string; // Invoice description
  metadata?: Record<string, string>;
  savedCardId?: string; // For saved/tokenized cards
  idempotencyKey?: string; // Prevent duplicate charges
}

export interface ChargeResponse {
  success: boolean;
  transactionId: string; // Unique ID from gateway
  amount: number;
  currency: string;
  status: 'succeeded' | 'failed' | 'pending';
  errorMessage?: string;
  errorCode?: string;
  raw?: Record<string, any>; // Raw gateway response (for debugging)
}

export interface RefundRequest {
  transactionId: string; // Original charge ID from gateway
  amount?: number; // Partial refund; omit for full
  reason?: string;
}

export interface RefundResponse {
  success: boolean;
  refundId: string;
  amount: number;
  status: 'succeeded' | 'failed' | 'pending';
  errorMessage?: string;
}

export interface PaymentLookupResponse {
  transactionId: string;
  status: 'succeeded' | 'failed' | 'pending';
  amount: number;
  currency: string;
  createdAt: Date;
  raw?: Record<string, any>;
}

/**
 * Base Gateway Adapter
 * All gateway implementations extend this
 */
export abstract class GatewayAdapter {
  protected config: GatewayConfig;
  protected gatewayCode: string;

  constructor(config: GatewayConfig) {
    this.config = config;
    this.gatewayCode = config.code;
  }

  /**
   * Charge a customer
   */
  abstract charge(request: ChargeRequest): Promise<ChargeResponse>;

  /**
   * Refund a charge
   */
  abstract refund(request: RefundRequest): Promise<RefundResponse>;

  /**
   * Look up charge status
   */
  abstract lookup(transactionId: string): Promise<PaymentLookupResponse>;

  /**
   * Validate gateway credentials
   */
  abstract validateCredentials(): Promise<boolean>;

  /**
   * Convert amount to gateway's format (some gateways use different decimal places)
   * @param amount Amount in cents (100 = $1.00)
   * @param currency ISO 4217
   * @returns Amount in gateway's smallest unit
   */
  protected abstract toGatewayAmount(amount: number, currency: string): number;

  /**
   * Convert from gateway amount back to cents
   */
  protected abstract fromGatewayAmount(amount: number, currency: string): number;

  /**
   * Common currency conversions
   */
  protected readonly ZERO_DECIMAL = new Set([
    'BIF', 'CLP', 'DJF', 'GNF', 'JPY', 'KMF', 'KRW', 'MGA', 'PYG', 'RWF', 'VND', 'VUV', 'XAF', 'XOF', 'XPF'
  ]);
  protected readonly THREE_DECIMAL = new Set(['BHD', 'JOD', 'KWD', 'OMR', 'TND']);

  protected getDecimalPlaces(currency: string): number {
    if (this.ZERO_DECIMAL.has(currency)) return 0;
    if (this.THREE_DECIMAL.has(currency)) return 3;
    return 2;
  }
}

/**
 * Gateway Factory
 * Routes to the correct adapter based on gateway code
 */
export class GatewayFactory {
  private adapters = new Map<string, new (config: GatewayConfig) => GatewayAdapter>();

  constructor() {
    this.registerAdapter('stripe', StripeAdapter);
    this.registerAdapter('adyen', AdyenAdapter);
    this.registerAdapter('razorpay', RazorpayAdapter);
    this.registerAdapter('tap', TapAdapter);
    this.registerAdapter('paypal', PayPalAdapter);
    // ... register all 100 gateways (auto-generated from migration 1553)
  }

  registerAdapter(code: string, AdapterClass: new (config: GatewayConfig) => GatewayAdapter): void {
    this.adapters.set(code.toLowerCase(), AdapterClass);
  }

  createAdapter(config: GatewayConfig): GatewayAdapter {
    const AdapterClass = this.adapters.get(config.code.toLowerCase());
    if (!AdapterClass) {
      throw new Error(`No adapter found for gateway: ${config.code}`);
    }
    return new AdapterClass(config);
  }

  getAvailableGateways(): string[] {
    return Array.from(this.adapters.keys());
  }
}

/**
 * Stripe Adapter Implementation
 */
class StripeAdapter extends GatewayAdapter {
  private readonly API = 'https://api.stripe.com/v1';

  async charge(request: ChargeRequest): Promise<ChargeResponse> {
    try {
      const amount = this.toGatewayAmount(request.amount, request.currency);

      const response = await fetch(`${this.API}/charges`, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${this.config.apiKey}`,
          'Content-Type': 'application/x-www-form-urlencoded',
          'Idempotency-Key': request.idempotencyKey || request.subscriptionId
        },
        body: new URLSearchParams({
          amount: String(amount),
          currency: request.currency.toLowerCase(),
          customer: request.customerId,
          description: request.description,
          metadata: JSON.stringify({
            tenant_id: request.tenantId,
            subscription_id: request.subscriptionId,
            ...request.metadata
          })
        } as any)
      });

      const data = await response.json();

      if (!response.ok) {
        return {
          success: false,
          transactionId: '',
          amount: request.amount,
          currency: request.currency,
          status: 'failed',
          errorMessage: data.error?.message || 'Charge failed',
          errorCode: data.error?.code
        };
      }

      return {
        success: data.status === 'succeeded',
        transactionId: data.id,
        amount: this.fromGatewayAmount(data.amount, request.currency),
        currency: data.currency.toUpperCase(),
        status: data.status === 'succeeded' ? 'succeeded' : 'failed',
        raw: data
      };
    } catch (error) {
      return {
        success: false,
        transactionId: '',
        amount: request.amount,
        currency: request.currency,
        status: 'failed',
        errorMessage: error instanceof Error ? error.message : 'Unknown error'
      };
    }
  }

  async refund(request: RefundRequest): Promise<RefundResponse> {
    try {
      const response = await fetch(`${this.API}/refunds`, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${this.config.apiKey}`,
          'Content-Type': 'application/x-www-form-urlencoded'
        },
        body: new URLSearchParams({
          charge: request.transactionId,
          reason: request.reason || 'requested_by_customer',
          ...(request.amount && { amount: String(request.amount) })
        } as any)
      });

      const data = await response.json();

      if (!response.ok) {
        return {
          success: false,
          refundId: '',
          amount: request.amount || 0,
          errorMessage: data.error?.message || 'Refund failed'
        };
      }

      return {
        success: true,
        refundId: data.id,
        amount: data.amount,
        status: 'succeeded'
      };
    } catch (error) {
      return {
        success: false,
        refundId: '',
        amount: request.amount || 0,
        errorMessage: error instanceof Error ? error.message : 'Unknown error'
      };
    }
  }

  async lookup(transactionId: string): Promise<PaymentLookupResponse> {
    try {
      const response = await fetch(`${this.API}/charges/${transactionId}`, {
        headers: { Authorization: `Bearer ${this.config.apiKey}` }
      });

      const data = await response.json();

      return {
        transactionId: data.id,
        status: data.status === 'succeeded' ? 'succeeded' : 'failed',
        amount: data.amount,
        currency: data.currency.toUpperCase(),
        createdAt: new Date(data.created * 1000),
        raw: data
      };
    } catch (error) {
      throw new Error(`Lookup failed: ${error}`);
    }
  }

  async validateCredentials(): Promise<boolean> {
    try {
      const response = await fetch(`${this.API}/account`, {
        headers: { Authorization: `Bearer ${this.config.apiKey}` }
      });
      return response.ok;
    } catch {
      return false;
    }
  }

  protected toGatewayAmount(amount: number, currency: string): number {
    // Stripe uses cents for most currencies
    if (this.ZERO_DECIMAL.has(currency)) return Math.round(amount / 100);
    if (this.THREE_DECIMAL.has(currency)) return Math.round(amount * 10);
    return amount;
  }

  protected fromGatewayAmount(amount: number, currency: string): number {
    if (this.ZERO_DECIMAL.has(currency)) return Math.round(amount * 100);
    if (this.THREE_DECIMAL.has(currency)) return Math.round(amount / 10);
    return amount;
  }
}

/**
 * Adyen Adapter Implementation
 */
class AdyenAdapter extends GatewayAdapter {
  private readonly API = 'https://checkout-test.adyen.com/v70'; // Switch to live endpoint based on mode

  async charge(request: ChargeRequest): Promise<ChargeResponse> {
    try {
      const amount = this.toGatewayAmount(request.amount, request.currency);

      const response = await fetch(`${this.API}/payments`, {
        method: 'POST',
        headers: {
          'X-API-Key': this.config.apiKey,
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          amount: { value: amount, currency: request.currency },
          reference: request.subscriptionId,
          paymentMethod: {
            type: 'scheme',
            storedPaymentMethodId: request.savedCardId
          },
          shopperReference: request.customerId,
          recurringProcessingModel: 'Subscription',
          merchantAccount: this.config.customConfig?.merchant_account
        })
      });

      const data = await response.json();

      if (data.resultCode !== 'Authorised' && data.resultCode !== 'Received') {
        return {
          success: false,
          transactionId: '',
          amount: request.amount,
          currency: request.currency,
          status: 'failed',
          errorMessage: data.refusalReason || 'Charge failed',
          errorCode: data.resultCode
        };
      }

      return {
        success: true,
        transactionId: data.pspReference,
        amount: this.fromGatewayAmount(amount, request.currency),
        currency: request.currency,
        status: data.resultCode === 'Authorised' ? 'succeeded' : 'pending',
        raw: data
      };
    } catch (error) {
      return {
        success: false,
        transactionId: '',
        amount: request.amount,
        currency: request.currency,
        status: 'failed',
        errorMessage: error instanceof Error ? error.message : 'Unknown error'
      };
    }
  }

  async refund(request: RefundRequest): Promise<RefundResponse> {
    try {
      const response = await fetch(`${this.API}/payments/${request.transactionId}/reversals`, {
        method: 'POST',
        headers: {
          'X-API-Key': this.config.apiKey,
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          amount: request.amount ? { value: request.amount, currency: 'AED' } : undefined
        })
      });

      const data = await response.json();

      return {
        success: data.status === 'received',
        refundId: data.pspReference,
        amount: request.amount || 0,
        status: data.status === 'received' ? 'succeeded' : 'failed',
        errorMessage: !data.status ? 'Refund failed' : undefined
      };
    } catch (error) {
      return {
        success: false,
        refundId: '',
        amount: request.amount || 0,
        errorMessage: error instanceof Error ? error.message : 'Unknown error'
      };
    }
  }

  async lookup(transactionId: string): Promise<PaymentLookupResponse> {
    throw new Error('Adyen lookup not yet implemented');
  }

  async validateCredentials(): Promise<boolean> {
    try {
      const response = await fetch(`${this.API}/originKeys`, {
        method: 'POST',
        headers: {
          'X-API-Key': this.config.apiKey,
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({ originDomains: ['localhost'] })
      });
      return response.ok;
    } catch {
      return false;
    }
  }

  protected toGatewayAmount(amount: number, currency: string): number {
    return amount; // Adyen uses same format as Getly (cents)
  }

  protected fromGatewayAmount(amount: number, currency: string): number {
    return amount;
  }
}

/**
 * Razorpay Adapter Implementation
 */
class RazorpayAdapter extends GatewayAdapter {
  private readonly API = 'https://api.razorpay.com/v1';

  async charge(request: ChargeRequest): Promise<ChargeResponse> {
    try {
      const response = await fetch(`${this.API}/payments`, {
        method: 'POST',
        headers: {
          Authorization: `Basic ${Buffer.from(`${this.config.apiKey}:${this.config.apiSecret}`).toString('base64')}`,
          'Content-Type': 'application/x-www-form-urlencoded'
        },
        body: new URLSearchParams({
          amount: String(request.amount),
          currency: request.currency,
          customer_id: request.customerId,
          token: request.savedCardId || '',
          description: request.description,
          notes: JSON.stringify({
            tenant_id: request.tenantId,
            subscription_id: request.subscriptionId
          })
        } as any)
      });

      const data = await response.json();

      if (data.status !== 'captured') {
        return {
          success: false,
          transactionId: '',
          amount: request.amount,
          currency: request.currency,
          status: 'failed',
          errorMessage: data.error?.description || 'Charge failed'
        };
      }

      return {
        success: true,
        transactionId: data.id,
        amount: data.amount,
        currency: data.currency,
        status: 'succeeded',
        raw: data
      };
    } catch (error) {
      return {
        success: false,
        transactionId: '',
        amount: request.amount,
        currency: request.currency,
        status: 'failed',
        errorMessage: error instanceof Error ? error.message : 'Unknown error'
      };
    }
  }

  async refund(request: RefundRequest): Promise<RefundResponse> {
    try {
      const response = await fetch(`${this.API}/payments/${request.transactionId}/refund`, {
        method: 'POST',
        headers: {
          Authorization: `Basic ${Buffer.from(`${this.config.apiKey}:${this.config.apiSecret}`).toString('base64')}`,
          'Content-Type': 'application/x-www-form-urlencoded'
        },
        body: new URLSearchParams({
          amount: String(request.amount || ''),
          notes: request.reason || ''
        } as any)
      });

      const data = await response.json();

      return {
        success: data.id !== undefined,
        refundId: data.id,
        amount: data.amount || request.amount || 0,
        status: 'succeeded'
      };
    } catch (error) {
      return {
        success: false,
        refundId: '',
        amount: request.amount || 0,
        errorMessage: error instanceof Error ? error.message : 'Unknown error'
      };
    }
  }

  async lookup(transactionId: string): Promise<PaymentLookupResponse> {
    try {
      const response = await fetch(`${this.API}/payments/${transactionId}`, {
        headers: {
          Authorization: `Basic ${Buffer.from(`${this.config.apiKey}:${this.config.apiSecret}`).toString('base64')}`
        }
      });

      const data = await response.json();

      return {
        transactionId: data.id,
        status: data.status === 'captured' ? 'succeeded' : 'failed',
        amount: data.amount,
        currency: data.currency,
        createdAt: new Date(data.created_at * 1000),
        raw: data
      };
    } catch (error) {
      throw new Error(`Lookup failed: ${error}`);
    }
  }

  async validateCredentials(): Promise<boolean> {
    try {
      const response = await fetch(`${this.API}/account`, {
        headers: {
          Authorization: `Basic ${Buffer.from(`${this.config.apiKey}:${this.config.apiSecret}`).toString('base64')}`
        }
      });
      return response.ok;
    } catch {
      return false;
    }
  }

  protected toGatewayAmount(amount: number, currency: string): number {
    return amount; // Razorpay uses cents
  }

  protected fromGatewayAmount(amount: number, currency: string): number {
    return amount;
  }
}

/**
 * Tap Adapter Implementation (Middle East)
 */
class TapAdapter extends GatewayAdapter {
  private readonly API = 'https://api.tap.company/v2';

  async charge(request: ChargeRequest): Promise<ChargeResponse> {
    try {
      const response = await fetch(`${this.API}/charges`, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${this.config.apiKey}`,
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          amount: request.amount,
          currency: request.currency,
          customer: { id: request.customerId },
          source: {
            id: request.savedCardId
          },
          description: request.description,
          reference: { order: request.subscriptionId }
        })
      });

      const data = await response.json();

      return {
        success: data.status === 'CAPTURED',
        transactionId: data.id,
        amount: data.amount,
        currency: data.currency,
        status: data.status === 'CAPTURED' ? 'succeeded' : 'failed',
        errorMessage: data.status === 'FAILED' ? data.reason?.description : undefined,
        raw: data
      };
    } catch (error) {
      return {
        success: false,
        transactionId: '',
        amount: request.amount,
        currency: request.currency,
        status: 'failed',
        errorMessage: error instanceof Error ? error.message : 'Unknown error'
      };
    }
  }

  async refund(request: RefundRequest): Promise<RefundResponse> {
    try {
      const response = await fetch(`${this.API}/charges/${request.transactionId}/refund`, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${this.config.apiKey}`,
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          amount: request.amount
        })
      });

      const data = await response.json();

      return {
        success: data.status === 'REFUNDED',
        refundId: data.id,
        amount: data.amount,
        status: 'succeeded'
      };
    } catch (error) {
      return {
        success: false,
        refundId: '',
        amount: request.amount || 0,
        errorMessage: error instanceof Error ? error.message : 'Unknown error'
      };
    }
  }

  async lookup(transactionId: string): Promise<PaymentLookupResponse> {
    try {
      const response = await fetch(`${this.API}/charges/${transactionId}`, {
        headers: { Authorization: `Bearer ${this.config.apiKey}` }
      });

      const data = await response.json();

      return {
        transactionId: data.id,
        status: data.status === 'CAPTURED' ? 'succeeded' : 'failed',
        amount: data.amount,
        currency: data.currency,
        createdAt: new Date(data.created),
        raw: data
      };
    } catch (error) {
      throw new Error(`Lookup failed: ${error}`);
    }
  }

  async validateCredentials(): Promise<boolean> {
    try {
      const response = await fetch(`${this.API}/merchants/me`, {
        headers: { Authorization: `Bearer ${this.config.apiKey}` }
      });
      return response.ok;
    } catch {
      return false;
    }
  }

  protected toGatewayAmount(amount: number, currency: string): number {
    return amount;
  }

  protected fromGatewayAmount(amount: number, currency: string): number {
    return amount;
  }
}

/**
 * PayPal Adapter Implementation
 */
class PayPalAdapter extends GatewayAdapter {
  private readonly API = 'https://api.sandbox.paypal.com/v2'; // Switch to live

  private async getAccessToken(): Promise<string> {
    const auth = Buffer.from(`${this.config.apiKey}:${this.config.apiSecret}`).toString('base64');
    const response = await fetch(`${this.API}/oauth2/token`, {
      method: 'POST',
      headers: {
        Authorization: `Basic ${auth}`,
        'Content-Type': 'application/x-www-form-urlencoded'
      },
      body: 'grant_type=client_credentials'
    });

    const data = await response.json();
    return data.access_token;
  }

  async charge(request: ChargeRequest): Promise<ChargeResponse> {
    // PayPal typically uses reference transactions or subscriptions
    // This is a simplified implementation
    throw new Error('PayPal charge not yet fully implemented');
  }

  async refund(request: RefundRequest): Promise<RefundResponse> {
    throw new Error('PayPal refund not yet fully implemented');
  }

  async lookup(transactionId: string): Promise<PaymentLookupResponse> {
    throw new Error('PayPal lookup not yet fully implemented');
  }

  async validateCredentials(): Promise<boolean> {
    try {
      const token = await this.getAccessToken();
      return !!token;
    } catch {
      return false;
    }
  }

  protected toGatewayAmount(amount: number, currency: string): number {
    return amount / 100; // PayPal uses decimal (1.00 not 100)
  }

  protected fromGatewayAmount(amount: number, currency: string): number {
    return Math.round(amount * 100);
  }
}

export { StripeAdapter, AdyenAdapter, RazorpayAdapter, TapAdapter, PayPalAdapter };
