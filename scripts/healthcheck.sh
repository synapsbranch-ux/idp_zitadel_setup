#!/usr/bin/env bash
# Checks a deployment through its public URL: gateway, login, API, OIDC discovery, signing keys,
# and that internal endpoints are not exposed. Exit code 0 only if everything passes.
#
#   scripts/healthcheck.sh https://auth.example.com
set -uo pipefail
url="${1:?usage: $0 <public URL>}"
url="${url%/}"
fail=0

check() { # check NAME EXPECTED ACTUAL
	if [[ "$2" == "$3" ]]; then printf '  ok    %-40s %s\n' "$1" "$3"; else printf '  FAIL  %-40s expected %s, got %s\n' "$1" "$2" "$3"; fail=1; fi
}
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$url$1"; }

echo "Checking $url"
check "gateway /healthz (login + API ready)" 200 "$(code /healthz)"
discovery=$(curl -s --max-time 10 "$url/.well-known/openid-configuration")
check "OIDC issuer" "$url" "$(jq -r .issuer <<<"$discovery" 2>/dev/null)"
check "JWKS has signing keys" true "$(curl -s --max-time 10 "$url/oauth/v2/keys" | jq '(.keys | length) > 0' 2>/dev/null)"
check "Management Console" 200 "$(code /ui/console/)"
check "Login V2" 200 "$(curl -s -o /dev/null -w '%{http_code}' -L --max-time 10 "$url/ui/v2/login")"
check "/debug/* not exposed" 404 "$(code /debug/metrics)"
check "notify worker not open to GET" 404 "$(code /notify/email)"
exit "$fail"
