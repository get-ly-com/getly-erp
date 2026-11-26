.PHONY: help install dev build start test type-check lint docker-build docker-run clean

help:
	@echo "Getly Provisioning Service - Commands"
	@echo "======================================"
	@echo "make install      - Install dependencies"
	@echo "make dev          - Start development server with hot reload"
	@echo "make build        - Build TypeScript to JavaScript"
	@echo "make start        - Start production server"
	@echo "make test         - Run tests"
	@echo "make type-check   - Type check without building"
	@echo "make docker-build - Build Docker image"
	@echo "make docker-run   - Run Docker container"
	@echo "make clean        - Clean build artifacts"
	@echo "make logs         - Show service logs"

install:
	npm install

dev:
	npm run dev

build:
	npm run build

start:
	npm start

test:
	npm test

type-check:
	npm run type-check

docker-build:
	docker build -t getly/provisioning-service:latest .

docker-run:
	docker-compose up -d

docker-stop:
	docker-compose down

docker-logs:
	docker-compose logs -f provisioning-service

clean:
	rm -rf dist/
	rm -rf node_modules/
	rm -rf coverage/
	npm cache clean --force

logs:
	npm run dev 2>&1 | grep -v "node_modules"

.DEFAULT_GOAL := help
