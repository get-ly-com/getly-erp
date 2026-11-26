import express from 'express';
import cors from 'cors';
import dotenv from 'dotenv';
import { createLogger } from './lib/logger';
import { authMiddleware } from './middleware/auth';
import benchmarksRouter from './routes/benchmarks';
import playbooksRouter from './routes/playbooks';
import performanceRouter from './routes/performance';
import { initializeDatabase } from './lib/db';

dotenv.config();

const app = express();
const logger = createLogger('server');

const PORT = process.env.PORT || 3003;
const NODE_ENV = process.env.NODE_ENV || 'development';

// Middleware
app.use(cors());
app.use(express.json({ limit: '50mb' }));
app.use(express.urlencoded({ limit: '50mb', extended: true }));

// Health check
app.get('/health', (req, res) => {
  res.json({ status: 'ok', timestamp: new Date().toISOString() });
});

// Auth middleware for protected routes
app.use('/api/', authMiddleware);

// Routes
app.use('/api/v1/benchmarks', benchmarksRouter);
app.use('/api/v1/playbooks', playbooksRouter);
app.use('/api/v1/performance', performanceRouter);

// Error handling middleware
app.use((err: any, req: express.Request, res: express.Response, next: express.NextFunction) => {
  logger.error(`Error: ${err.message}`, err);
  res.status(err.status || 500).json({
    error: err.message || 'Internal Server Error',
    ...(NODE_ENV === 'development' && { stack: err.stack })
  });
});

// 404 handler
app.use((req: express.Request, res: express.Response) => {
  res.status(404).json({ error: 'Not Found' });
});

async function start() {
  try {
    // Initialize database
    await initializeDatabase();
    logger.info('Database initialized');

    app.listen(PORT, () => {
      logger.info(`Benchmarking service running on port ${PORT} (${NODE_ENV})`);
    });
  } catch (error) {
    logger.error('Failed to start server', error);
    process.exit(1);
  }
}

start();
