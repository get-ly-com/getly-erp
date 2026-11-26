import pino from 'pino';

const pinoConfig = {
  level: process.env.LOG_LEVEL || 'info',
  transport:
    process.env.NODE_ENV === 'production'
      ? undefined
      : {
          target: 'pino-pretty',
          options: {
            colorize: true,
            translateTime: 'SYS:standard',
            ignore: 'pid,hostname',
          },
        },
};

export const logger = pino(pinoConfig);

export interface LogContext {
  tenantId?: string;
  companyId?: string;
  userId?: string;
  requestId?: string;
  operation?: string;
}

export const createChildLogger = (context: LogContext) => {
  return logger.child(context);
};

export default logger;
