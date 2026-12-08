# Security policy

## Reporting a vulnerability

Report privately through **GitHub security advisories** of this repository
(*Security → Report a vulnerability*). Do not open public issues for vulnerabilities.
Vulnerabilities in ZITADEL itself go to the [ZITADEL project](https://github.com/zitadel/zitadel/security).

## Controls

**Instance defaults** (`services/zitadel/Dockerfile`, applied when the instance is created):

- self-registration off; MFA required; unknown usernames not disclosed;
- passwords 12+ characters; lockout after 10 failed password or OTP attempts;
- first administrator must change the generated password;
- organization domains verified by DNS;
- access and ID tokens valid 1 h;
- usage telemetry (service ping) off; JSON logs.

**Gateway** (`services/gateway/Caddyfile`):

- only public service; Railway's edge (`100.64.0.0/10`) is the only trusted proxy;
- Railway's edge passes client `Forwarded` and `X-Zitadel-Instance-Host` through untouched
  (verified), so the gateway removes `Forwarded`, `X-Zitadel-Instance-Host`,
  `X-Zitadel-Public-Host`, `X-Forwarded-Port`, `X-Forwarded-Prefix`, `X-Original-Url`,
  `X-Rewrite-Url`;
- `/debug/*` returns 404; only `POST /notify/email` reaches `notify`;
- access logs redact `code`, `token`, `id_token_hint`, `login_hint`, `authRequest`, `samlRequest`,
  `requestId`, `userId` in query strings and drop the `Referer` header;
- HSTS, `nosniff`, `Referrer-Policy`; `Server` and `X-Powered-By` removed; 10 MB body limit.

**Platform**:

- private networking (`*.railway.internal`, WireGuard); no TCP proxy on Postgres or Redis;
- Postgres `sslmode=require` (Railway's self-signed certificate: encrypted, server not verified);
- all images pinned by digest; Dependabot, gitleaks, Trivy, hadolint and ShellCheck in CI;
- non-root containers where the image allows: gateway and backup run as `65534`, notify on
  distroless `nonroot`; zitadel and login run as their official images define;
- email worker verifies ZITADEL's HMAC signature and logs no codes, links or addresses.

## Secrets management

| Secret | Source | Storage | Rotation |
|---|---|---|---|
| `ZITADEL_MASTERKEY` | `${{secret(32)}}` | Railway + password manager | **cannot be rotated** |
| DB password (zitadel user) | `${{secret(40)}}` | Railway | change in Postgres and the variable together |
| `IDP_ADMIN_INITIAL_PASSWORD` | generator | Railway | change is forced at first sign-in; read only at first start |
| `ZITADEL_SESSION_COOKIE_SECRET` | `${{secret(64)}}` | Railway | comma-separated list: add the new value, later remove the old |
| `SYSTEM_USER_PRIVATE_KEY` | `generate-keys.sh` | Railway, **sealed** | see below |
| backup age identity | `generate-keys.sh` | **offline only** | add a second recipient, re-encrypt nothing, retire the old identity when its backups expire |
| `RESEND_API_KEY`, `ZITADEL_SIGNING_KEY` | operator | Railway, sealed | regenerate at Resend / re-run `configure-email.sh` |

Sealed variables cannot be read back in the dashboard or CLI. Template inputs and generators mean no
real secret is part of the template.

**Login key pair rotation**: generate a new pair, add a second system user with the new public key
to `ZITADEL_SYSTEMAPIUSERS`, redeploy `zitadel`, switch `login` to the new private key (and its
`SYSTEM_USER_ID`), then remove the old system user. Not verified end to end on Railway.

**Service accounts** (verified by integration tests): rotating a client secret does **not** revoke
tokens already issued (they stay valid until expiry, at most 1 h with the defaults); deactivating the
service account revokes them immediately.

## Administrator access

Follow ZITADEL's [administrator hardening guide](https://zitadel.com/docs/guides/manage/console/administrator-hardening):
keep few instance administrators, all with MFA, and one **break-glass** service account with the
`IAM_OWNER` role whose personal access token is stored offline. Use separate organizations for
customers; `Administration` is for instance administrators only.

## Known limitations

- `IAM_LOGIN_CLIENT` (the login credential's role) can grant instance roles, including `IAM_OWNER`:
  `SYSTEM_USER_PRIVATE_KEY` is effectively an administrator credential
  ([threat model](docs/THREAT_MODEL.md)).
- Postgres TLS does not verify the server certificate.
- The master key cannot be rotated.
- Railway native volume backups and PITR require the Pro plan.

## Incident response

1. **Contain**: deactivate affected users or service accounts; remove compromised keys from
   `ZITADEL_SYSTEMAPIUSERS`; rotate exposed secrets (table above).
2. **Preserve evidence**: export Railway logs and ZITADEL events (Console → audit/events) before
   redeploying.
3. **Assess**: review instance members, organization owners, new applications and redirect URIs,
   service accounts and PATs created in the window.
4. **Recover**: if data was altered, restore a backup from before the incident
   ([BACKUP_RESTORE.md](docs/BACKUP_RESTORE.md)) with the same master key.
5. **Notify** affected users and customers as required, and record lessons learned.
