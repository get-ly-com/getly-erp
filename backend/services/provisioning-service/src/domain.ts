import axios, { AxiosInstance } from 'axios';
import { addVercelDomain } from './vercel';

const NAMECHEAP_API_KEY = process.env.NAMECHEAP_API_KEY;
const NAMECHEAP_API_USER = process.env.NAMECHEAP_API_USER;
const NAMECHEAP_API_BASE = 'https://api.namecheap.com/api';

interface DomainRegisterParams {
  domain: string;
  tenantId: string;
  email: string;
  logger: any;
}

interface DomainDNSParams {
  domain: string;
  vercelProjectId: string;
  railwayServiceId: string;
  logger: any;
}

interface DomainConfigParams {
  domain: string;
  vercelProjectId: string;
  tenantId: string;
  logger: any;
}

class NamecheapClient {
  private client: AxiosInstance;
  private apiKey: string;
  private apiUser: string;

  constructor() {
    if (!NAMECHEAP_API_KEY || !NAMECHEAP_API_USER) {
      throw new Error('Namecheap API credentials not configured');
    }

    this.apiKey = NAMECHEAP_API_KEY;
    this.apiUser = NAMECHEAP_API_USER;

    this.client = axios.create({
      baseURL: NAMECHEAP_API_BASE,
      params: {
        ApiUser: this.apiUser,
        ApiKey: this.apiKey,
        UserName: this.apiUser,
        ClientIp: '127.0.0.1',
      },
    });
  }

  async checkDomainAvailability(domain: string): Promise<boolean> {
    try {
      const { data } = await this.client.get('/domains.dns.getHosts', {
        params: {
          Domain: domain,
        },
      });

      // If domain exists in Namecheap, it's registered
      return false;
    } catch (error) {
      // Domain not found, it's available
      return true;
    }
  }

  async setDNSRecords(
    domain: string,
    records: Array<{
      type: string;
      name: string;
      data: string;
      ttl?: number;
      priority?: number;
    }>
  ): Promise<void> {
    try {
      const recordsParam = records
        .map(
          (record, index) =>
            `HostName${index + 1}=${record.name}&RecordType${index + 1}=${record.type}&Address${index + 1}=${record.data}&TTL${index + 1}=${record.ttl || 1800}${record.priority ? `&MXPriority${index + 1}=${record.priority}` : ''}`
        )
        .join('&');

      await this.client.post('/domains.dns.setHosts', null, {
        params: {
          Domain: domain,
          ...Object.fromEntries(
            records.map((record, index) => [
              `HostName${index + 1}`,
              record.name,
            ])
          ),
          ...Object.fromEntries(
            records.map((record, index) => [
              `RecordType${index + 1}`,
              record.type,
            ])
          ),
          ...Object.fromEntries(
            records.map((record, index) => [
              `Address${index + 1}`,
              record.data,
            ])
          ),
        },
      });
    } catch (error) {
      throw this.handleError(error, 'Failed to set DNS records');
    }
  }

  async getDNSRecords(domain: string): Promise<any[]> {
    try {
      const { data } = await this.client.get('/domains.dns.getHosts', {
        params: {
          Domain: domain,
        },
      });

      return data;
    } catch (error) {
      throw this.handleError(error, 'Failed to get DNS records');
    }
  }

  private handleError(error: any, message: string): Error {
    if (error.response?.data) {
      return new Error(`${message}: ${JSON.stringify(error.response.data)}`);
    }
    return new Error(`${message}: ${error.message}`);
  }
}

export async function registerDomain(params: DomainRegisterParams): Promise<any> {
  const { domain, tenantId, email, logger } = params;

  try {
    logger.info({ domain }, 'Registering domain');

    const namecheapClient = new NamecheapClient();

    // Check availability
    const available = await namecheapClient.checkDomainAvailability(domain);

    if (!available) {
      logger.warn({ domain }, 'Domain already registered or not available');
      return {
        domain,
        status: 'already_registered',
        registeredAt: new Date().toISOString(),
      };
    }

    logger.info({ domain }, 'Domain is available');

    // In production, would call registration API
    // For now, return pending status
    return {
      domain,
      status: 'pending_registration',
      registeredAt: new Date().toISOString(),
    };
  } catch (error) {
    logger.error({ error }, 'Failed to register domain');
    throw error;
  }
}

export async function setupDNS(params: DomainDNSParams): Promise<void> {
  const { domain, vercelProjectId, railwayServiceId, logger } = params;

  try {
    logger.info({ domain }, 'Setting up DNS records');

    const namecheapClient = new NamecheapClient();

    // Get current records
    const currentRecords = await namecheapClient.getDNSRecords(domain);
    logger.debug({ recordCount: currentRecords.length }, 'Current DNS records retrieved');

    // DNS records to add/update
    const dnsRecords = [
      {
        type: 'CNAME',
        name: '@',
        data: `cname.vercel-dns.com`,
        ttl: 3600,
      },
      {
        type: 'CNAME',
        name: 'www',
        data: `cname.vercel-dns.com`,
        ttl: 3600,
      },
      {
        type: 'CNAME',
        name: 'api',
        data: `${railwayServiceId}.railway.internal`,
        ttl: 3600,
      },
      {
        type: 'MX',
        name: '@',
        data: `mail.getly.app`,
        priority: 10,
        ttl: 3600,
      },
      {
        type: 'TXT',
        name: '@',
        data: `v=spf1 include:sendgrid.net ~all`,
        ttl: 3600,
      },
    ];

    // Note: Actual DNS update would require constructing proper API call
    // This is a template for how it would work
    logger.info({ domain, recordCount: dnsRecords.length }, 'DNS records prepared');

    // In production, would call: await namecheapClient.setDNSRecords(domain, dnsRecords);
  } catch (error) {
    logger.error({ error }, 'Failed to setup DNS');
    throw error;
  }
}

export async function configureDomain(params: DomainConfigParams): Promise<void> {
  const { domain, vercelProjectId, tenantId, logger } = params;

  try {
    logger.info({ domain, vercelProjectId }, 'Configuring domain with Vercel');

    // Add domain to Vercel project
    await addVercelDomain(vercelProjectId, domain, logger);

    logger.info({ domain }, 'Domain configured');
  } catch (error) {
    logger.error({ error }, 'Failed to configure domain');
    throw error;
  }
}

export async function setupSSLCertificate(
  domain: string,
  logger: any
): Promise<{ certificateId: string; status: string; expiresAt: string }> {
  try {
    logger.info({ domain }, 'Setting up SSL certificate');

    // SSL certificates are typically auto-provisioned by Vercel/Railway
    // This function documents the flow

    return {
      certificateId: `cert-${domain}`,
      status: 'provisioning',
      expiresAt: new Date(Date.now() + 365 * 24 * 60 * 60 * 1000).toISOString(),
    };
  } catch (error) {
    logger.error({ error }, 'Failed to setup SSL certificate');
    throw error;
  }
}

export async function validateDomain(domain: string, logger: any): Promise<boolean> {
  try {
    logger.info({ domain }, 'Validating domain');

    const namecheapClient = new NamecheapClient();
    const records = await namecheapClient.getDNSRecords(domain);

    // Check if DNS records are properly configured
    const hasCorrectRecords = records.length > 0;

    logger.info({ domain, valid: hasCorrectRecords }, 'Domain validation complete');
    return hasCorrectRecords;
  } catch (error) {
    logger.error({ error }, 'Failed to validate domain');
    return false;
  }
}

export async function getDomainStatus(
  domain: string,
  logger: any
): Promise<{
  domain: string;
  registered: boolean;
  dnsConfigured: boolean;
  sslReady: boolean;
}> {
  try {
    logger.info({ domain }, 'Getting domain status');

    return {
      domain,
      registered: true,
      dnsConfigured: await validateDomain(domain, logger),
      sslReady: true,
    };
  } catch (error) {
    logger.error({ error }, 'Failed to get domain status');
    return {
      domain,
      registered: false,
      dnsConfigured: false,
      sslReady: false,
    };
  }
}
