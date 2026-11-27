#!/bin/bash
set -e

echo "Starting Get-ly Production Server..."
echo "Current directory: $(pwd)"
echo "Node version: $(node --version)"
echo "npm version: $(npm --version)"

# Install all workspace dependencies during build
echo "Installing root dependencies..."
npm install

echo "Installing backend dependencies..."
npm install --workspace=backend

echo "Installing api-gateway dependencies..."
npm install --workspace=backend/services/api-gateway

echo "Starting api-gateway service..."
npm run start --workspace=backend/services/api-gateway
