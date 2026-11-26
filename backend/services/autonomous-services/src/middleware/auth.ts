import { Request, Response, NextFunction } from 'express';
import { getDatabase } from '../lib/database';
import { logger } from '../lib/logger';

export interface AuthenticatedRequest extends Request {
  tenantId?: string;
  apiKey?: string;
}

export async function validateApiKey(req: AuthenticatedRequest, res: Response, next: NextFunction) {
  try {
    const apiKey = req.headers['x-api-key'] as string;
    const tenantId = req.headers['x-tenant-id'] as string;

    if (!apiKey || !tenantId) {
      return res.status(401).json({
        error: 'Missing API key or tenant ID',
      });
    }

    // Verify API key
    const db = getDatabase();
    const { data: apiKeyRecord, error } = await db
      .from('api_keys')
      .select('*')
      .eq('key', apiKey)
      .eq('tenant_id', tenantId)
      .single();

    if (error || !apiKeyRecord || apiKeyRecord.status !== 'active') {
      logger.warn('Invalid API key', { apiKey: apiKey.substring(0, 10), tenantId });
      return res.status(401).json({
        error: 'Invalid or inactive API key',
      });
    }

    // Check expiration
    if (apiKeyRecord.expires_at && new Date(apiKeyRecord.expires_at) < new Date()) {
      logger.warn('Expired API key', { tenantId });
      return res.status(401).json({
        error: 'API key expired',
      });
    }

    req.tenantId = tenantId;
    req.apiKey = apiKey;

    // Log access
    await db.from('api_access_logs').insert([
      {
        tenant_id: tenantId,
        endpoint: req.path,
        method: req.method,
        status: 200,
        accessed_at: new Date().toISOString(),
      },
    ]).catch(err => logger.warn('Failed to log API access', err));

    next();
  } catch (error) {
    logger.error('API key validation failed', error);
    res.status(500).json({ error: 'Authentication failed' });
  }
}

export function requireAuth(req: AuthenticatedRequest, res: Response, next: NextFunction) {
  if (!req.tenantId) {
    return res.status(401).json({
      error: 'Not authenticated',
    });
  }
  next();
}
