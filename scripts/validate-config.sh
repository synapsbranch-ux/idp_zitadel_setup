#!/usr/bin/env bash
# Static checks, all in Docker: compose files, Caddyfile, Dockerfiles, shell scripts, Go code.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh

info "compose files"
[[ -f .env ]] || cp .env.example .env.validate && trap 'rm -f .env.validate' EXIT
env_file=$([[ -f .env ]] && echo .env || echo .env.validate)
for extra in "" docker-compose.cache.yml docker-compose.http-email.yml; do
	docker compose --env-file "$env_file" -f docker-compose.yml ${extra:+-f "$extra"} --profile backup config -q
done

info "Caddyfile (fmt + validate)"
docker run --rm -v "$PWD/services/gateway/Caddyfile:/c/Caddyfile:ro,Z" -e ZITADEL_UPSTREAM=z:8080 -e LOGIN_UPSTREAM=l:3000 \
	caddy:2.11.9-alpine sh -c 'caddy fmt /c/Caddyfile >/dev/null && caddy fmt --diff /c/Caddyfile >/dev/null && caddy validate --config /c/Caddyfile --adapter caddyfile 2>&1 | tail -1'

info "Dockerfiles (hadolint)"
for f in services/*/Dockerfile; do docker run --rm -i hadolint/hadolint:v2.16.1 hadolint - <"$f" || die "$f"; done

info "shell scripts (shellcheck)"
docker run --rm -v "$PWD:/mnt:Z" koalaman/shellcheck:v0.12.0 -x scripts/*.sh services/backup/*.sh tests/recovery/*.sh tests/load/*.sh

info "notify worker (go vet + tests)"
docker run --rm -v "$PWD/services/notify:/src:Z" -w /src golang:1.27.5-alpine sh -c 'gofmt -l . | (! grep .) && go vet ./... && go test -count=1 ./...'
info "all checks passed"
