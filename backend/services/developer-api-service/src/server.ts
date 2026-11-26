import express, { Request, Response, NextFunction } from 'express';
import cors from 'cors';
import helmet from 'helmet';
import rateLimit from 'express-rate-limit';
import dotenv from 'dotenv';
import { logger } from './lib/logger';
import { errorHandler } from './lib/errors';
import { apiKeyAuth } from './middleware/auth';
import { requestIdMiddleware } from './middleware/request-id';
import saasGeneratorRoutes from './routes/saas-generator';
import credentialsRoutes from './routes/credentials';
import revenueShareRoutes from './routes/revenue-share';
import webhooksRoutes from './routes/webhooks';

dotenv.config();

const app = express();
const PORT = process.env.PORT || 3002;
const NODE_ENV = process.env.NODE_ENV || 'development';

// Middleware
app.use(requestIdMiddleware);
app.use(helmet());
app.use(cors({
  origin: process.env.CORS_ORIGINS?.split(',') || ['http://localhost:3000', 'http://localhost:3001'],
  credentials: true,
  methods: ['GET', 'POST', 'PUT', 'DELETE', 'PATCH'],
  allowedHeaders: ['Content-Type', 'Authorization', 'X-API-Key'],
}));

app.use(express.json({ limit: '10mb' }));
app.use(express.urlencoded({ limit: '10mb', extended: true }));

// Rate limiting
const limiter = rateLimit({
  windowMs: 15 * 60 * 1000, // 15 minutes
  max: 100, // 100 requests per windowMs
  message: 'Too many requests from this IP, please try again later.',
  standardHeaders: true,
  legacyHeaders: false,
});

const authLimiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: 50,
  skipSuccessfulRequests: true,
});

app.use(limiter);

// Request logging middleware
app.use((req: Request, res: Response, next: NextFunction) => {
  const startTime = Date.now();

  res.on('finish', () => {
    const duration = Date.now() - startTime;
    logger.info({
      method: req.method,
      path: req.path,
      status: res.statusCode,
      duration: `${duration}ms`,
      ip: req.ip,
    });
  });

  next();
});

// Health check
app.get('/health', (req: Request, res: Response) => {
  res.status(200).json({
    status: 'ok',
    service: 'developer-api-service',
    timestamp: new Date().toISOString(),
  });
});

// API documentation
app.get('/docs', (req: Request, res: Response) => {
  res.json({
    service: 'developer-api-service',
    version: '1.0.0',
    endpoints: {
      'GET /health': 'Service health check',
      'POST /api/v1/saas-generator/create': 'Create new SaaS instance',
      'POST /api/v1/saas-generator/list': 'List developer SaaS instances',
      'GET /api/v1/saas-generator/status/:saasId': 'Get SaaS instance status',
      'DELETE /api/v1/saas-generator/:saasId': 'Delete SaaS instance',
      'POST /api/v1/credentials/api-keys': 'Generate new API key',
      'GET /api/v1/credentials/api-keys': 'List API keys',
      'DELETE /api/v1/credentials/api-keys/:keyId': 'Revoke API key',
      'GET /api/v1/revenue-share/dashboard': 'Revenue share dashboard',
      'GET /api/v1/revenue-share/monthly/:month': 'Monthly revenue data',
      'GET /api/v1/revenue-share/payout-history': 'Payout history',
      'POST /webhooks/provisioning': 'Receive provisioning webhooks',
    },
  });
});

// Routes - unauthenticated
app.use('/webhooks', webhooksRoutes);

// Middleware - Protected routes with auth
app.use('/api/v1', authLimiter, apiKeyAuth);

// Routes - authenticated
app.use('/api/v1/saas-generator', saasGeneratorRoutes);
app.use('/api/v1/credentials', credentialsRoutes);
app.use('/api/v1/revenue-share', revenueShareRoutes);

// 404 handler
app.use((req: Request, res: Response) => {
  res.status(404).json({
    error: 'Not Found',
    message: `Route ${req.method} ${req.path} not found`,
    timestamp: new Date().toISOString(),
  });
});

// Error handler (must be last)
app.use(errorHandler);

// Server startup
const server = app.listen(PORT, () => {
  logger.info(`Developer API Service running on port ${PORT} in ${NODE_ENV} mode`);
  console.log(`Server started at http://localhost:${PORT}`);
});

// Graceful shutdown
process.on('SIGTERM', () => {
  logger.info('SIGTERM received, shutting down gracefully');
  server.close(() => {
    logger.info('Server closed');
    process.exit(0);
  });
});

process.on('SIGINT', () => {
  logger.info('SIGINT received, shutting down gracefully');
  server.close(() => {
    logger.info('Server closed');
    process.exit(0);
  });
});

// Unhandled rejection handler
process.on('unhandledRejection', (reason: any) => {
  logger.error(`Unhandled Rejection: ${reason}`, { error: reason });
  process.exit(1);
});

export default app;
