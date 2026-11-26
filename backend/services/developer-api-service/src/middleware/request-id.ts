import { Request, Response, NextFunction } from 'express';
import { v4 as uuidv4 } from 'uuid';

declare global {
  namespace Express {
    interface Request {
      id?: string;
    }
  }
}

/**
 * Middleware to attach a unique request ID to each request
 * Uses x-request-id header if provided, otherwise generates a new UUID
 */
export function requestIdMiddleware(req: Request, res: Response, next: NextFunction) {
  const requestId = (req.headers['x-request-id'] as string) || uuidv4();
  req.id = requestId;

  // Add request ID to response headers
  res.setHeader('x-request-id', requestId);

  next();
}

export default requestIdMiddleware;
