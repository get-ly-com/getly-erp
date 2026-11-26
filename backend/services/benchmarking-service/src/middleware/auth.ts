import { Request, Response, NextFunction } from 'express';
import { createLogger } from '../lib/logger';

const logger = createLogger('auth');

export interface AuthRequest extends Request {
  apiKey?: string;
  tenantId?: string;
  saasId?: string;
}

export async function authMiddleware(
  req: AuthRequest,
  res: Response,
  next: NextFunction
): Promise<void> {
  try {
    // Allow /health without auth
    if (req.path === '/health') {
      return next();
    }

    // Get API key from header or query
    const apiKey = req.headers['x-api-key'] as string || req.query.apiKey as string;

    if (!apiKey) {
      res.status(401).json({ error: 'Missing API key' });
      return;
    }

    // Validate API key format (simple validation)
    if (apiKey.length < 32) {
      res.status(401).json({ error: 'Invalid API key' });
      return;
    }

    // In production, verify API key against API key table
    // For now, extract info from key structure: {tenantId}:{saasId}:{random}
    const parts = apiKey.split(':');

    if (parts.length < 3) {
      res.status(401).json({ error: 'Invalid API key format' });
      return;
    }

    req.apiKey = apiKey;
    req.tenantId = parts[0];
    req.saasId = parts[1];

    logger.debug('API key validated', { tenantId: req.tenantId, saasId: req.saasId });
    next();
  } catch (error) {
    logger.error('Auth middleware error', error);
    res.status(500).json({ error: 'Internal server error' });
  }
}
