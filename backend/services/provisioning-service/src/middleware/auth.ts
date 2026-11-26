import { Request, Response, NextFunction } from 'express';
import { logger } from '../lib/logger';

const PROVISIONING_API_KEY = process.env.PROVISIONING_API_KEY;
const RATE_LIMIT_REQUESTS = parseInt(process.env.RATE_LIMIT_REQUESTS || '100', 10);
const RATE_LIMIT_WINDOW_MS = parseInt(process.env.RATE_LIMIT_WINDOW_MS || '60000', 10);

interface RateLimitStore {
  [key: string]: { count: number; resetTime: number };
}

const rateLimitStore: RateLimitStore = {};

export interface AuthenticatedRequest extends Request {
  apiKey?: string;
  requestId: string;
}

export const authMiddleware = (
  req: any,
  res: Response,
  next: NextFunction
): void => {
  const authHeader = req.headers.authorization;
  const requestId = req.get('x-request-id') || `${Date.now()}-${Math.random()}`;

  req.requestId = requestId;

  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    res.status(401).json({
      error: 'Unauthorized',
      message: 'Missing or invalid Authorization header',
      requestId,
    });
    return;
  }

  const token = authHeader.substring(7);

  if (!PROVISIONING_API_KEY) {
    logger.error({ requestId }, 'PROVISIONING_API_KEY environment variable not set');
    res.status(500).json({
      error: 'Server Error',
      message: 'API key not configured',
      requestId,
    });
    return;
  }

  if (token !== PROVISIONING_API_KEY) {
    logger.warn({ requestId, token: token.substring(0, 10) + '...' }, 'Invalid API key');
    res.status(403).json({
      error: 'Forbidden',
      message: 'Invalid API key',
      requestId,
    });
    return;
  }

  req.apiKey = token;
  next();
};

export const rateLimitMiddleware = (
  req: any,
  res: Response,
  next: NextFunction
): void => {
  const clientId = req.apiKey || req.ip || 'unknown';
  const now = Date.now();

  if (!rateLimitStore[clientId]) {
    rateLimitStore[clientId] = {
      count: 1,
      resetTime: now + RATE_LIMIT_WINDOW_MS,
    };
    next();
    return;
  }

  const record = rateLimitStore[clientId];

  if (now > record.resetTime) {
    record.count = 1;
    record.resetTime = now + RATE_LIMIT_WINDOW_MS;
    next();
    return;
  }

  record.count++;

  if (record.count > RATE_LIMIT_REQUESTS) {
    logger.warn(
      { requestId: req.requestId, clientId, count: record.count },
      'Rate limit exceeded'
    );
    res.status(429).json({
      error: 'Too Many Requests',
      message: `Rate limit exceeded. Max ${RATE_LIMIT_REQUESTS} requests per ${RATE_LIMIT_WINDOW_MS}ms`,
      requestId: req.requestId,
    });
    return;
  }

  next();
};

export const errorHandler = (
  err: Error,
  req: any,
  res: Response,
  next: NextFunction
): void => {
  logger.error(
    { requestId: req.requestId, error: err.message, stack: err.stack },
    'Unhandled error'
  );

  res.status(500).json({
    error: 'Internal Server Error',
    message: process.env.NODE_ENV === 'production' ? 'An error occurred' : err.message,
    requestId: req.requestId,
  });
};
