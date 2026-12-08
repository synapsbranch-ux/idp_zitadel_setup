#!/usr/bin/env bash
# Secret scan of the git history (gitleaks) and vulnerability scan of every image of the stack
# (Trivy), both in Docker. Fails on findings: HIGH/CRITICAL vulnerabilities that have a fix.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh
fail=0

info "gitleaks: committed history"
docker run --rm -v "$PWD:/repo:Z" ghcr.io/gitleaks/gitleaks:v8.30.1 git /repo --redact --no-banner || fail=1

info "trivy: images"
docker compose -f docker-compose.yml -f docker-compose.http-email.yml --profile backup build -q
images=$(docker compose -f docker-compose.yml -f docker-compose.http-email.yml --profile backup config --images | sort -u)
for image in $images; do
	info "trivy $image"
	docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -v trivy-cache:/root/.cache \
		aquasec/trivy:0.77.0 image --quiet --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 "$image" || fail=1
done
exit "$fail"
