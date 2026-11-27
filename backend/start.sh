#!/bin/sh
set -e

echo "Installing dependencies..."
npm install --production

echo "Starting server..."
node server.js
