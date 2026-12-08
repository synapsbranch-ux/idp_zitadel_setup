#!/usr/bin/env bash
# Restore drill: restores the newest backup into a throwaway Postgres on this machine, starts
# ZITADEL on it with the deployment's master key, and checks that the instance works: OIDC
# discovery, signing keys, admin API and token issuance (which needs the master key to decrypt
# the private signing keys). Read-only for the source deployment.
#
# Required environment:
#   BACKUP_S3_ENDPOINT BACKUP_S3_BUCKET BACKUP_S3_ACCESS_KEY_ID BACKUP_S3_SECRET_ACCESS_KEY
#     (or RCLONE_CONFIG_BACKUP_TYPE=local with BACKUP_S3_BUCKET=<absolute dir>)
#   BACKUP_AGE_IDENTITY_FILE   the offline age identity (several identities in one file are fine)
#   ZITADEL_MASTERKEY          master key of the deployment that made the backup
#   ZITADEL_EXTERNALDOMAIN     its public domain (the instance is looked up by it)
# Optional: ZITADEL_EXTERNALSECURE (true), ZITADEL_EXTERNALPORT (443), BACKUP_PREFIX (zitadel),
#   TEST_ADMIN_PUBLIC_KEY + TEST_ADMIN_PRIVATE_KEY to run the admin API and token checks.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/lib.sh

: "${BACKUP_AGE_IDENTITY_FILE:?}" "${ZITADEL_MASTERKEY:?}" "${ZITADEL_EXTERNALDOMAIN:?}" "${BACKUP_S3_BUCKET:?}"
secure="${ZITADEL_EXTERNALSECURE:-true}"
port="${ZITADEL_EXTERNALPORT:-443}"
scheme=$([[ "$secure" == true ]] && echo https || echo http)
issuer="$scheme://$ZITADEL_EXTERNALDOMAIN$([[ "$port" == 443 || "$port" == 80 ]] || echo ":$port")"
id="drill-$$"
pgpw=$(random_hex 16)
zpw=$(random_hex 16)
started=$(date +%s)
cleanup() { docker rm -f "$id-pg" "$id-zitadel" >/dev/null 2>&1 || true; docker network rm "$id" >/dev/null 2>&1 || true; }
trap cleanup EXIT

info "building images"
backup_img=$(docker build -q services/backup)
zitadel_img=$(docker build -q services/zitadel)
docker network create "$id" >/dev/null

info "fresh Postgres 18 with an empty zitadel database"
docker run -d --name "$id-pg" --network "$id" -e POSTGRES_PASSWORD="$pgpw" \
	postgres:18.7-alpine3.25@sha256:28d7b78a525431923d3d0131e6c35b0daea76c6f05d764fecfadc72f6203e607 >/dev/null
until docker exec "$id-pg" pg_isready -U postgres -q 2>/dev/null; do sleep 1; done
sleep 2
docker exec "$id-pg" psql -q -U postgres -c "CREATE ROLE zitadel LOGIN PASSWORD '$zpw';" -c "CREATE DATABASE zitadel OWNER zitadel;"

info "restore (download, checksum, decrypt, pg_restore)"
docker run --rm --network "$id" --user "$(id -u):$(id -g)" \
	-e BACKUP_S3_ENDPOINT -e BACKUP_S3_BUCKET -e BACKUP_S3_ACCESS_KEY_ID -e BACKUP_S3_SECRET_ACCESS_KEY \
	-e BACKUP_S3_REGION -e BACKUP_PREFIX -e RCLONE_CONFIG_BACKUP_TYPE \
	-e PGHOST="$id-pg" -e PGUSER=zitadel -e PGPASSWORD="$zpw" -e PGSSLMODE=disable -e RESTORE_CONFIRM=zitadel \
	-e BACKUP_AGE_IDENTITY_FILE=/run/identity.txt -v "$(realpath "$BACKUP_AGE_IDENTITY_FILE"):/run/identity.txt:ro,Z" \
	${RCLONE_CONFIG_BACKUP_TYPE:+-v "$BACKUP_S3_BUCKET:$BACKUP_S3_BUCKET:ro,Z"} \
	"$backup_img" restore.sh latest

info "start ZITADEL on the restored database"
users='{}'
if [[ -n "${TEST_ADMIN_PUBLIC_KEY:-}" ]]; then
	users="{\"idp-tests\":{\"KeyData\":\"$TEST_ADMIN_PUBLIC_KEY\",\"Memberships\":[{\"MemberType\":\"System\",\"Roles\":[\"IAM_OWNER\"]}]}}"
fi
docker run -d --name "$id-zitadel" --network "$id" -p 127.0.0.1::8080 \
	-e ZITADEL_MASTERKEY -e ZITADEL_EXTERNALDOMAIN -e ZITADEL_EXTERNALSECURE="$secure" -e ZITADEL_EXTERNALPORT="$port" \
	-e ZITADEL_DATABASE_POSTGRES_HOST="$id-pg" -e ZITADEL_DATABASE_POSTGRES_USER_PASSWORD="$zpw" \
	-e ZITADEL_DATABASE_POSTGRES_USER_SSL_MODE=disable -e ZITADEL_DATABASE_POSTGRES_ADMIN_SSL_MODE=disable \
	-e ZITADEL_DATABASE_POSTGRES_ADMIN_USERNAME=postgres -e ZITADEL_DATABASE_POSTGRES_ADMIN_PASSWORD="$pgpw" \
	-e ZITADEL_SYSTEMAPIUSERS="$users" "$zitadel_img" >/dev/null
local_port=$(docker port "$id-zitadel" 8080 | head -n 1 | cut -d: -f2)
api="http://127.0.0.1:$local_port"
for _ in $(seq 1 90); do curl -sf -o /dev/null "$api/debug/ready" && break; sleep 2; done
curl -sf -o /dev/null "$api/debug/ready" || { docker logs --tail 30 "$id-zitadel"; die "ZITADEL did not become ready on the restored database"; }

req() { curl -s -H "Host: $ZITADEL_EXTERNALDOMAIN" -H "X-Forwarded-Proto: $scheme" "$@"; }
fail=0
check() { if [[ "$2" == "$3" ]]; then printf '  ok    %-44s %s\n' "$1" "$3"; else printf '  FAIL  %-44s expected %s, got %s\n' "$1" "$2" "$3"; fail=1; fi; }

echo "Checks on the restored instance"
check "OIDC issuer" "$issuer" "$(req "$api/.well-known/openid-configuration" | jq -r .issuer)"
check "JWKS has signing keys" true "$(req "$api/oauth/v2/keys" | jq '(.keys | length) > 0')"
if [[ -n "${TEST_ADMIN_PRIVATE_KEY:-}" ]]; then
	token=$(IDP_URL="$issuer" node -e 'import("./tests/lib/idp.mjs").then(m=>process.stdout.write(m.systemUserToken()))')
	# /debug/ready can answer before the internal gRPC endpoint behind the v2 REST API accepts calls.
	for _ in $(seq 1 15); do
		search=$(req -X POST -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{}' "$api/v2/organizations/_search")
		orgs=$(jq '.result | length' <<<"$search" 2>/dev/null || echo 0)
		[[ "$orgs" -gt 0 ]] && break
		sleep 2
	done
	[[ "$orgs" -gt 0 ]] || echo "        admin API answered: ${search:0:300}"
	check "organizations restored (> 0)" true "$( [[ "$orgs" -gt 0 ]] && echo true || echo false)"
	echo "        organizations in the backup: $orgs"
	# A new service account and a client-credentials token: signing needs the master key.
	org=$(req -X POST -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d '{"name":"restore-drill"}' "$api/v2/organizations" | jq -r .organizationId)
	user=$(req -X POST -H "Authorization: Bearer $token" -H "x-zitadel-orgid: $org" -H 'Content-Type: application/json' \
		-d '{"userName":"drill-svc","name":"drill","accessTokenType":"ACCESS_TOKEN_TYPE_JWT"}' "$api/management/v1/users/machine" | jq -r .userId)
	secret=$(req -X PUT -H "Authorization: Bearer $token" -H "x-zitadel-orgid: $org" -H 'Content-Type: application/json' -d '{}' "$api/management/v1/users/$user/secret")
	access=$(req -X POST -u "$(jq -r .clientId <<<"$secret"):$(jq -r .clientSecret <<<"$secret")" -d 'grant_type=client_credentials&scope=openid' "$api/oauth/v2/token" | jq -r '.access_token // empty')
	check "token signed with restored keys" true "$( [[ -n "$access" ]] && echo true || echo false)"
fi
info "restore drill finished in $(( $(date +%s) - started )) s (download to working instance)"
exit "$fail"
