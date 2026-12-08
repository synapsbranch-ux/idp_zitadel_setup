#!/usr/bin/env bash
# Creates and activates ZITADEL's email provider through the Admin API. It does the same as
# Console > Default settings > Email providers, which you can use instead.
#
# Needs IDP_URL (public URL) and IDP_ADMIN_TOKEN (token of an Instance Owner, e.g. the PAT of the
# break-glass service account, see docs/SECURITY.md). The token is read from the environment only.
#
#   scripts/configure-email.sh smtp   # outbound SMTP allowed (Railway Pro, or Resend's ports 2465/2587)
#       EMAIL_FROM_ADDRESS  sender address on a domain verified at your provider
#       EMAIL_FROM_NAME     sender name (default "Identity")
#       SMTP_PASSWORD       Resend API key (or your SMTP password)
#       SMTP_HOST           default smtp.resend.com:2465 (implicit TLS)
#       SMTP_USER           default resend
#
#   scripts/configure-email.sh http   # no outbound SMTP: ZITADEL -> gateway -> notify worker -> Resend API
#       NOTIFY_ENDPOINT     default $IDP_URL/notify/email
#     Prints the signing key: store it as ZITADEL_SIGNING_KEY on the notify service (seal it).
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh

mode="${1:-}"
: "${IDP_URL:?IDP_URL is required}" "${IDP_ADMIN_TOKEN:?IDP_ADMIN_TOKEN is required}"
IDP_URL="${IDP_URL%/}"
command -v jq >/dev/null || die "jq is required"

api() { # api METHOD PATH [JSON]
	printf 'header = "Authorization: Bearer %s"\n' "$IDP_ADMIN_TOKEN" |
		curl -sS --fail-with-body --config - -X "$1" -H 'Content-Type: application/json' \
			"$IDP_URL/admin/v1$2" ${3:+--data "$3"}
}

case "$mode" in
smtp)
	: "${EMAIL_FROM_ADDRESS:?EMAIL_FROM_ADDRESS is required}" "${SMTP_PASSWORD:?SMTP_PASSWORD is required}"
	body=$(jq -n --arg from "$EMAIL_FROM_ADDRESS" --arg name "${EMAIL_FROM_NAME:-Identity}" \
		--arg host "${SMTP_HOST:-smtp.resend.com:2465}" --arg user "${SMTP_USER:-resend}" --arg pw "$SMTP_PASSWORD" \
		--arg reply "${EMAIL_REPLY_TO:-}" \
		'{senderAddress:$from, senderName:$name, tls:true, host:$host, user:$user, plain:{password:$pw}, replyToAddress:$reply, description:"SMTP (configure-email.sh)"}')
	id=$(api POST /email/smtp "$body" | jq -r .id)
	;;
http)
	endpoint="${NOTIFY_ENDPOINT:-$IDP_URL/notify/email}"
	resp=$(api POST /email/http "$(jq -n --arg e "$endpoint" '{endpoint:$e, description:"HTTPS email via notify worker"}')")
	id=$(jq -r .id <<<"$resp")
	signing_key=$(jq -r .signingKey <<<"$resp")
	;;
*) die "usage: $0 smtp|http" ;;
esac

[[ -n "$id" && "$id" != null ]] || die "provider was not created"
api POST "/email/$id/_activate" >/dev/null
info "email provider $id ($mode) created and activated; the previous provider was deactivated"
if [[ "$mode" == http ]]; then
	printf 'ZITADEL_SIGNING_KEY=%s\n' "$signing_key"
	warn "set ZITADEL_SIGNING_KEY, RESEND_API_KEY and EMAIL_FROM on the notify service, then redeploy it"
fi
