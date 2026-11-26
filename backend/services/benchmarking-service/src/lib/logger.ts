import pino from 'pino';

const pinoLogger = pino({
  level: process.env.LOG_LEVEL || 'info',
  transport: {
    target: 'pino-pretty',
    options: {
      colorize: true,
      translateTime: 'SYS:standard',
      ignore: 'pid,hostname'
    }
  }
});

export interface Logger {
  info(message: string, meta?: any): void;
  error(message: string, error?: any): void;
  debug(message: string, meta?: any): void;
  warn(message: string, meta?: any): void;
}

export function createLogger(context: string): Logger {
  const contextLogger = pinoLogger.child({ context });

  return {
    info: (message: string, meta?: any) => {
      contextLogger.info(meta || {}, message);
    },
    error: (message: string, error?: any) => {
      contextLogger.error(error || {}, message);
    },
    debug: (message: string, meta?: any) => {
      contextLogger.debug(meta || {}, message);
    },
    warn: (message: string, meta?: any) => {
      contextLogger.warn(meta || {}, message);
    }
  };
}
