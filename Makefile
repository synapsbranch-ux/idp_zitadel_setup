# Local development and checks. Run `make help`.
# Tools run in Docker where possible: Docker, openssl, curl, jq and Node 20+ are enough.
SHELL := /bin/bash
.DEFAULT_GOAL := help

COMPOSE      := docker compose
COMPOSE_HTTP := docker compose -f docker-compose.yml -f docker-compose.http-email.yml
COMPOSE_CACHE:= docker compose -f docker-compose.yml -f docker-compose.cache.yml
PLAYWRIGHT   := mcr.microsoft.com/playwright:v1.65.2-noble
ENV_LOAD     := set -a && . ./.env && set +a
ADMIN_TOKEN  := node -e 'import("./tests/lib/idp.mjs").then(m=>process.stdout.write(m.systemUserToken()))'

help: ## Show this help
	@grep -hE '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*## "}{printf "  \033[36m%-16s\033[0m %s\n",$$1,$$2}'

init: ## Create .env with fresh local secrets (refuses to overwrite)
	scripts/generate-secrets.sh

up: ## Start the local stack (SMTP email to Mailpit) and wait until healthy
	$(COMPOSE) up -d --build --wait
	@echo "Console: http://localhost:$$(grep ^IDP_PORT= .env | cut -d= -f2)/ui/console   Mail: http://localhost:$$(grep ^MAILPIT_PORT= .env | cut -d= -f2)"

up-cache: ## Start the stack with the optional Redis cache
	$(COMPOSE_CACHE) up -d --build --wait

up-http-email: ## Start the stack in HTTPS email mode (notify worker) and activate it
	$(COMPOSE_HTTP) up -d --build --wait
	@$(ENV_LOAD) && key=$$(IDP_URL=http://localhost:$$IDP_PORT IDP_ADMIN_TOKEN=$$($(ADMIN_TOKEN)) \
		NOTIFY_ENDPOINT=http://gateway:8080/notify/email scripts/configure-email.sh http | sed -n 's/^ZITADEL_SIGNING_KEY=//p') && \
		NOTIFY_SIGNING_KEY=$$key $(COMPOSE_HTTP) up -d --wait notify

down: ## Stop the stack (keeps data)
	$(COMPOSE_HTTP) -f docker-compose.cache.yml --profile backup down

logs: ## Follow logs of all services
	$(COMPOSE) logs -f --tail=100

health: ## Check the public endpoints through the gateway
	@$(ENV_LOAD) && scripts/healthcheck.sh "http://localhost:$$IDP_PORT"

test: test-notify test-integration test-e2e ## Run all tests against the running local stack

test-notify: ## Unit tests of the notify worker (Go, in Docker)
	docker run --rm -v "$$PWD/services/notify:/src:Z" -w /src golang:1.27.5-alpine go test -count=1 ./...

test-integration: ## API, OIDC and security tests (node:test)
	@$(ENV_LOAD) && IDP_URL=http://localhost:$$IDP_PORT MAILPIT_URL=http://localhost:$$MAILPIT_PORT node --test --test-concurrency=1 'tests/integration/*.test.mjs'

test-e2e: ## Browser tests (Playwright in Docker)
	@$(ENV_LOAD) && docker run --rm --network host --ipc=host -v "$$PWD/tests:/w:Z" -w /w --user "$$(id -u):$$(id -g)" -e HOME=/tmp \
		-e IDP_URL=http://localhost:$$IDP_PORT -e MAILPIT_URL=http://localhost:$$MAILPIT_PORT -e TEST_ADMIN_PRIVATE_KEY \
		$(PLAYWRIGHT) sh -c 'npm ci --no-audit --no-fund >/dev/null && npx playwright test'

test-recovery: ## Restore drill: newest local backup -> throwaway Postgres + ZITADEL -> checks
	@$(ENV_LOAD) && RCLONE_CONFIG_BACKUP_TYPE=local BACKUP_S3_BUCKET=$$PWD/.local/backups \
		BACKUP_AGE_IDENTITY_FILE=.local/backup-age-identity.txt ZITADEL_EXTERNALDOMAIN=$$IDP_DOMAIN \
		ZITADEL_EXTERNALPORT=$$IDP_PORT ZITADEL_EXTERNALSECURE=false tests/recovery/restore-drill.sh

load: ## k6 load test of the token endpoint (Docker). VUS=10 DURATION=30s
	tests/load/run.sh

backup: ## Run the backup job once (encrypted, to .local/backups)
	$(COMPOSE) --profile backup run --rm backup

restore: ## Restore the newest local backup (asks for confirmation)
	@read -rp "This REPLACES the local zitadel database. Type 'zitadel' to continue: " a && [ "$$a" = zitadel ]
	$(COMPOSE) stop zitadel
	RESTORE_CONFIRM=zitadel $(COMPOSE) --profile backup run --rm backup restore.sh latest
	$(COMPOSE) start zitadel

validate: ## Lint configs, Dockerfiles and shell scripts (Docker)
	scripts/validate-config.sh

security: ## Secret scan (gitleaks) and vulnerability scan of all images (Trivy), in Docker
	scripts/security-scan.sh

keys: ## Print the per-deployment keys for a Railway deployment
	scripts/generate-keys.sh

clean: ## Delete the local stack AND its data (asks for confirmation)
	@read -rp "This deletes the local database and backups. Type 'delete' to continue: " a && [ "$$a" = delete ]
	$(COMPOSE_HTTP) -f docker-compose.cache.yml --profile backup down -v
	rm -rf .local/backups/*

.PHONY: help init up up-cache up-http-email down logs health test test-notify test-integration test-e2e test-recovery load backup restore validate security keys clean
