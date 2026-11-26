#!/bin/bash

set -e

echo "Setting up Benchmarking Service..."

# Install dependencies
echo "Installing dependencies..."
npm install

# Create .env if not exists
if [ ! -f .env ]; then
  echo "Creating .env file..."
  cp .env.example .env
  echo "Updated .env with defaults. Please configure DATABASE_URL."
fi

# Create dist directory
mkdir -p dist

# Build TypeScript
echo "Building TypeScript..."
npm run build

echo "Setup complete!"
echo ""
echo "Next steps:"
echo "1. Configure DATABASE_URL in .env"
echo "2. Run: npm run dev"
echo ""
echo "Or use Docker Compose:"
echo "  docker-compose up --build"
