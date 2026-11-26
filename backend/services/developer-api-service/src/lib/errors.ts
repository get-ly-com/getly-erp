import { Request, Response, NextFunction } from 'express';
import { logger } from './logger';

export class ApiError extends Error {
  constructor(
    public statusCode: number,
    public code: string,
    message: string,
    public details?: any
  ) {
    super(message);
    this.name = 'ApiError';
  }
}

export const ErrorCodes = {
  INVALID_API_KEY: 'INVALID_API_KEY',
  EXPIRED_API_KEY: 'EXPIRED_API_KEY',
  INSUFFICIENT_PERMISSIONS: 'INSUFFICIENT_PERMISSIONS',
  NOT_FOUND: 'NOT_FOUND',
  VALIDATION_ERROR: 'VALIDATION_ERROR',
  CONFLICT: 'CONFLICT',
  RATE_LIMITED: 'RATE_LIMITED',
  INTERNAL_ERROR: 'INTERNAL_ERROR',
  UNAUTHORIZED: 'UNAUTHORIZED',
  FORBIDDEN: 'FORBIDDEN',
  BAD_REQUEST: 'BAD_REQUEST',
  SERVICE_UNAVAILABLE: 'SERVICE_UNAVAILABLE',
};

export const ErrorMessages = {
  [ErrorCodes.INVALID_API_KEY]: 'Invalid API key provided',
  [ErrorCodes.EXPIRED_API_KEY]: 'API key has expired',
  [ErrorCodes.INSUFFICIENT_PERMISSIONS]: 'Insufficient permissions to perform this action',
  [ErrorCodes.NOT_FOUND]: 'Resource not found',
  [ErrorCodes.VALIDATION_ERROR]: 'Validation error',
  [ErrorCodes.CONFLICT]: 'Resource already exists',
  [ErrorCodes.RATE_LIMITED]: 'Rate limit exceeded',
  [ErrorCodes.INTERNAL_ERROR]: 'Internal server error',
  [ErrorCodes.UNAUTHORIZED]: 'Unauthorized',
  [ErrorCodes.FORBIDDEN]: 'Forbidden',
  [ErrorCodes.BAD_REQUEST]: 'Bad request',
  [ErrorCodes.SERVICE_UNAVAILABLE]: 'Service unavailable',
};

export const createError = (statusCode: number, code: string, message?: string, details?: any) => {
  return new ApiError(statusCode, code, message || ErrorMessages[code as keyof typeof ErrorMessages] || 'Unknown error', details);
};

export const errorHandler = (err: any, req: Request, res: Response, next: NextFunction) => {
  const timestamp = new Date().toISOString();

  if (err instanceof ApiError) {
    logger.warn({
      error: err.code,
      message: err.message,
      statusCode: err.statusCode,
      path: req.path,
      method: req.method,
    });

    return res.status(err.statusCode).json({
      error: err.code,
      message: err.message,
      details: err.details,
      timestamp,
      requestId: req.id || 'unknown',
    });
  }

  if (err.name === 'ValidationError') {
    logger.warn({
      error: 'VALIDATION_ERROR',
      message: err.message,
      path: req.path,
      details: err.details,
    });

    return res.status(400).json({
      error: 'VALIDATION_ERROR',
      message: err.message,
      details: err.details,
      timestamp,
      requestId: req.id || 'unknown',
    });
  }

  logger.error({
    error: err.name || 'UnknownError',
    message: err.message,
    stack: err.stack,
    path: req.path,
    method: req.method,
  });

  res.status(500).json({
    error: 'INTERNAL_ERROR',
    message: 'An unexpected error occurred',
    timestamp,
    requestId: req.id || 'unknown',
  });
};

export const asyncHandler = (fn: (req: Request, res: Response, next: NextFunction) => Promise<any>) => {
  return (req: Request, res: Response, next: NextFunction) => {
    Promise.resolve(fn(req, res, next)).catch(next);
  };
};
