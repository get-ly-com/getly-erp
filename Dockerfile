FROM node:20-alpine

WORKDIR /app

# Nothing is written outside /app at run time, so the app does not run as root (see USER below)
RUN chown node:node /app

COPY --chown=node:node package*.json ./

RUN npm ci --only=production

COPY --chown=node:node . .

EXPOSE 3000

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD node -e "require('http').get('http://localhost:' + (process.env.PORT || 3000) + '/health', (r) => {if (r.statusCode !== 200) throw new Error(r.statusCode)})" || exit 1

USER node

CMD ["npm", "start"]
