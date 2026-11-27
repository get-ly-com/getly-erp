FROM node:20-alpine

WORKDIR /app

# Copy monorepo structure
COPY package*.json ./
COPY backend/package.json ./backend/
COPY backend/server.js ./backend/
COPY backend/start.sh ./backend/

# Install root dependencies
RUN npm ci --only=production

# Install backend dependencies  
WORKDIR /app/backend
RUN npm ci --only=production

WORKDIR /app

EXPOSE 3000

CMD ["npm", "run", "start", "--prefix", "backend"]
